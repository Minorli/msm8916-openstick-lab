package agent

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const Option121ConfPath = "/etc/NetworkManager/dnsmasq-shared.d/mysticks-home-routes.conf"

// CommandRunner abstracts shell execution for deterministic unit testing.
type CommandRunner interface {
	Run(ctx context.Context, name string, args ...string) (string, error)
}

type OSRunner struct{}

func (OSRunner) Run(ctx context.Context, name string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.WaitDelay = time.Second
	cmd.Env = append(os.Environ(), "LC_ALL=C.UTF-8", "LANG=C.UTF-8")
	out, err := cmd.CombinedOutput()
	return strings.ReplaceAll(string(out), "\r", ""), err
}

type Collector struct {
	Runner          CommandRunner
	Config          *ConfigStore
	SMS             *SMSStore
	Traffic         *TrafficTracker
	sigMu           sync.Mutex
	signalSetupDone bool

	sshAt   time.Time
	sshWarn bool

	tierMu sync.Mutex
	slow   slowFacts
	stale  atomic.Bool

	smsMu    sync.Mutex
	smsOwner string                 // modem object path + SIM; message IDs restart with ModemManager
	smsCache map[string]LiveSMSItem // final-state messages only
}

// maxModemSMS bounds one listing. Modem and SIM storage hold far fewer.
const maxModemSMS = 255

func NewCollector(r CommandRunner) *Collector {
	if r == nil {
		r = OSRunner{}
	}
	return &Collector{Runner: r}
}

// Tiers of the status snapshot. Facts that change only with a user command or a
// reboot are read every slowTier, or right after any command (see invalidate).
// The fast tier keeps what the watchdogs and the radio views need.
const slowTier = 30 * time.Second

type slowFacts struct {
	at                 time.Time
	kernel, osName     string
	memTotal, memUsed  int
	disk               string
	wifiSSID           string
	wifiChannel        int
	apn                string
	roaming            bool
	clients            []ConnectedClient
	wgInstalled, lpac  bool
	mss                bool
	tailscale          string
	voiceEmergencyOnly bool
	soundCard          bool
	apProfiles         map[string]bool
	simPath            string
	iccid, imsi, simOp string
}

// invalidate makes the next Collect re-read every slow fact.
func (c *Collector) invalidate() { c.stale.Store(true) }

func (c *Collector) refreshSlow(ctx context.Context, f *slowFacts) {
	*f = slowFacts{at: time.Now(), kernel: "Linux", osName: "Debian Linux", disk: "—", wifiSSID: "4G-WIFI", wifiChannel: 4,
		apn: "未配置", roaming: true, voiceEmergencyOnly: true, apProfiles: map[string]bool{}, clients: []ConnectedClient{}}
	if out, err := c.Runner.Run(ctx, "uname", "-srm"); err == nil {
		if line := firstNonEmptyLine(out); line != "" {
			f.kernel = line
		}
	}
	if data, err := os.ReadFile("/etc/os-release"); err == nil {
		for _, line := range strings.Split(string(data), "\n") {
			if strings.HasPrefix(line, "PRETTY_NAME=") {
				if val := strings.Trim(strings.TrimPrefix(line, "PRETTY_NAME="), "\"' \r"); val != "" {
					f.osName = val
				}
				break
			}
		}
	}
	if out, err := c.Runner.Run(ctx, "free", "-m"); err == nil {
		for _, line := range strings.Split(out, "\n") {
			if fields := strings.Fields(line); strings.HasPrefix(line, "Mem:") && len(fields) >= 3 {
				f.memTotal, _ = strconv.Atoi(fields[1])
				f.memUsed, _ = strconv.Atoi(fields[2])
			}
		}
	}
	if out, err := c.Runner.Run(ctx, "df", "-h", "/"); err == nil {
		if lines := nonEmptyLines(out); len(lines) >= 2 {
			if fields := strings.Fields(lines[1]); len(fields) >= 5 {
				f.disk = fields[2] + " / " + fields[1] + " (" + fields[4] + ")"
			}
		}
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "802-11-wireless.ssid,802-11-wireless.channel", "con", "show", "WIFI"); err == nil {
		for _, line := range nonEmptyLines(out) {
			parts := SplitNMCLITerse(line, 2)
			if len(parts) != 2 {
				continue
			}
			if parts[0] == "802-11-wireless.ssid" && parts[1] != "" {
				f.wifiSSID = parts[1]
			}
			if ch, err := strconv.Atoi(parts[1]); parts[0] == "802-11-wireless.channel" && err == nil && ch > 0 {
				f.wifiChannel = ch
			}
		}
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "gsm.apn,gsm.home-only", "con", "show", "modem"); err == nil {
		for _, line := range nonEmptyLines(out) {
			parts := SplitNMCLITerse(line, 2)
			if len(parts) != 2 {
				continue
			}
			switch parts[0] {
			case "gsm.apn":
				if v := strings.TrimSpace(parts[1]); v != "" {
					f.apn = v
				}
			case "gsm.home-only":
				f.roaming = strings.TrimSpace(strings.ToLower(parts[1])) != "yes"
			}
		}
	}
	f.clients = c.collectWiFiClients(ctx)
	_, err := c.Runner.Run(ctx, "which", "wg")
	f.wgInstalled = err == nil
	f.lpac = FindLPAC() != ""
	f.mss = (&Controller{Runner: c.Runner}).IsMSSClampingActive(ctx)
	if out, err := c.Runner.Run(ctx, "tailscale", "status", "--peers=false"); err == nil {
		f.tailscale = firstNonEmptyLine(out)
	}
	if out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-status", "-K"); err == nil {
		for _, line := range nonEmptyLines(out) {
			if strings.HasPrefix(line, "modem.voice.emergency-only") {
				f.voiceEmergencyOnly = strings.Contains(line, "yes")
			}
		}
	}
	if data, err := os.ReadFile("/proc/asound/cards"); err == nil {
		text := strings.TrimSpace(string(data))
		f.soundCard = text != "" && !strings.Contains(text, "no soundcards")
	}
}

func (c *Collector) Collect(ctx context.Context, socksRunning bool, socksPort int) StatusSnapshot {
	snap := StatusSnapshot{DeviceID: boardID(),
		CollectedAt:         time.Now().UTC(),
		AgentVersion:        AgentVersion,
		AgentSHA256:         BinarySHA256,
		Capabilities:        DefaultCapabilities(),
		Hostname:            "openstick",
		ActiveUSBFunctions:  []string{},
		DetectedUSBProtocol: "RNDIS",
		USBIP:               "—",
		WiFiIP:              "—",
		WWANIP:              "—",
		WiFiRole:            "off",
		ActiveSIMSlot:       1,
		HomeSubnets:         []string{},
		HomeRoutingMode:     "full",
		VPNStatusSummary:    "未安装 WireGuard",
		ModemState:          "unknown",
		ModemRevision:       "—",
		SupportedBands:      []string{},
		CurrentBands:        []string{},
		SMSItems:            []LiveSMSItem{},
		ActiveCalls:         []LiveCallItem{},
		SOCKS5Running:       socksRunning,
		SOCKS5Port:          socksPort,
		SystemTimeUnix:      time.Now().Unix(),
		HomeDNSSuffixes:     []string{},
		WGEgressMode:        "off",
		DailyTraffic:        []DailyTrafficEntry{},
	}
	if h, err := os.Hostname(); err == nil && strings.TrimSpace(h) != "" {
		snap.Hostname = strings.TrimSpace(h)
	}
	snap.Label = ExtractLabel(snap.Hostname)

	c.tierMu.Lock()
	defer c.tierMu.Unlock()
	slow := &c.slow
	if c.stale.Swap(false) || time.Since(slow.at) > slowTier {
		simPath := slow.simPath
		iccid, imsi, simOp := slow.iccid, slow.imsi, slow.simOp
		c.refreshSlow(ctx, slow)
		slow.simPath, slow.iccid, slow.imsi, slow.simOp = simPath, iccid, imsi, simOp
	}
	snap.Kernel, snap.OSName = slow.kernel, slow.osName
	snap.MemTotalMB, snap.MemUsedMB, snap.DiskSummary = slow.memTotal, slow.memUsed, slow.disk
	snap.WiFiSSID, snap.WiFiChannel = slow.wifiSSID, slow.wifiChannel
	snap.APN, snap.DataRoaming = slow.apn, slow.roaming
	snap.WiFiClients = slow.clients
	snap.WGInstalled, snap.LPACInstalled, snap.MSSClampingActive = slow.wgInstalled, slow.lpac, slow.mss
	snap.VoiceEmergencyOnly, snap.HasSoundCard = slow.voiceEmergencyOnly, slow.soundCard

	if data, err := os.ReadFile("/proc/uptime"); err == nil {
		if fields := strings.Fields(string(data)); len(fields) > 0 {
			if f, err := strconv.ParseFloat(fields[0], 64); err == nil {
				snap.UptimeSeconds = int(f)
			}
		}
	}
	if data, err := os.ReadFile("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"); err == nil {
		if khz, err := strconv.Atoi(strings.TrimSpace(string(data))); err == nil {
			snap.CPUMHz = khz / 1000
		}
	}
	snap.Temperature = readSensor("/sys/class/thermal/thermal_zone*/temp", 1000, -40, 150)
	snap.Voltage = readSensor("/sys/class/power_supply/*/voltage_now", 1e6, 0, 30)
	snap.Current = readSensor("/sys/class/power_supply/*/current_now", 1e6, -20, 20)

	// USB Gadget functions & UDC power-source state
	snap.UDCState = ReadUDCState()
	snap.PowerSource = ClassifyPowerSource(snap.UDCState)
	if matches, err := filepath.Glob("/sys/kernel/config/usb_gadget/*/configs/*/*"); err == nil {
		for _, m := range matches {
			if target, err := os.Readlink(m); err == nil {
				snap.ActiveUSBFunctions = append(snap.ActiveUSBFunctions, filepath.Base(target))
			}
		}
		sort.Strings(snap.ActiveUSBFunctions)
		snap.DetectedUSBProtocol = DetectUSBProtocol(snap.ActiveUSBFunctions)
	}

	if out, err := c.Runner.Run(ctx, "ip", "-br", "addr"); err == nil {
		for _, line := range nonEmptyLines(out) {
			f := strings.Fields(line)
			if len(f) < 3 {
				continue
			}
			ipv4 := "—"
			for _, tok := range f[2:] {
				if strings.Contains(tok, ".") {
					ipv4 = strings.SplitN(tok, "/", 2)[0]
					break
				}
			}
			switch f[0] {
			case "usb0":
				snap.USBIP = ipv4
			case "wlan0":
				snap.WiFiIP = ipv4
			case "wwan0":
				snap.WWANIP = ipv4
				for _, addr := range f[2:] {
					if strings.Contains(addr, ":") && !strings.HasPrefix(addr, "fe80:") {
						snap.IPv6 = strings.Split(addr, "/")[0]
						break
					}
				}
			}
		}
	}
	// MSM8916 bam_dmux wwan0 sysfs counters stay at 0, so read QMI WDS first.
	cellRx, cellTx, okQMI := c.collectCellularBytes(ctx)
	if okQMI {
		snap.TrafficSource = "qmi"
		snap.RxBytesTotal, snap.TxBytesTotal = cellRx, cellTx
	} else {
		snap.TrafficSource = "estimate"
		// Host-facing interfaces: their tx is the clients' download.
		snap.RxBytesTotal = readUint64File("/sys/class/net/usb0/statistics/tx_bytes") + readUint64File("/sys/class/net/wlan0/statistics/tx_bytes")
		snap.TxBytesTotal = readUint64File("/sys/class/net/usb0/statistics/rx_bytes") + readUint64File("/sys/class/net/wlan0/statistics/rx_bytes")
	}
	snap.SessionRxBytes, snap.SessionTxBytes = snap.RxBytesTotal, snap.TxBytesTotal

	// A station can also be named WIFI. Verify the active UUID and profile mode.
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION,CON-UUID", "dev", "status"); err == nil {
		for _, line := range nonEmptyLines(out) {
			parts := SplitNMCLITerse(line, 4)
			if len(parts) != 4 || parts[0] != "wlan0" || parts[1] != "connected" {
				continue
			}
			if parts[2] == "WIFI" {
				ap, known := slow.apProfiles[parts[3]]
				if !known {
					var err error
					if ap, err = sharedHotspot(ctx, c.Runner, parts[3]); err == nil {
						slow.apProfiles[parts[3]] = ap
					}
				}
				if ap {
					snap.WiFiEnabled = true
					snap.WiFiRole = "ap"
					continue
				}
			}
			snap.WiFiRole = "sta"
			snap.ConnectedSTASSID = parts[2]
		}
	}

	// SIM MUX GPIOs
	sel, errSel := os.ReadFile("/sys/class/leds/sim:sel/brightness")
	sel2, errSel2 := os.ReadFile("/sys/class/leds/sim:sel2/brightness")
	if errSel == nil && errSel2 == nil {
		snap.SupportsSIMSwitch = true
		snap.ActiveSIMSlot = ParseSIMGPIOState(strings.TrimSpace(string(sel)), strings.TrimSpace(string(sel2)))
	}

	// Home split-routing Option 121 + Split-DNS
	if data, err := os.ReadFile(Option121ConfPath); err == nil {
		snap.HomeSubnets, snap.HomeRoutingMode = ParseOption121Config(string(data))
		snap.HomeDNSServer, snap.HomeDNSSuffixes = ParseSplitDNSConfig(string(data))
	}

	snap.FlashGuardEnabled = IsFlashGuardEnabled()
	if time.Since(c.sshAt) > 10*time.Minute {
		c.sshWarn = CheckWeakRootPassword() || SSHRootPasswordLogin(ctx, c.Runner)
		c.sshAt = time.Now()
	}
	snap.SSHWeakPasswordWarn = c.sshWarn
	_, err := os.Stat(WireGuardConfPath)
	snap.WGConfigured = err == nil
	wgInterfaces := ""
	if slow.wgInstalled {
		if out, err := c.Runner.Run(ctx, "wg", "show", "interfaces"); err == nil {
			wgInterfaces = out
			for _, iface := range strings.Fields(out) {
				snap.WGActive = snap.WGActive || iface == "home"
			}
		}
	}
	snap.WGEgressMode = ReadWireGuardEgressMode(snap.WGActive)
	switch {
	case slow.tailscale != "":
		snap.VPNStatusSummary = "Tailscale: " + slow.tailscale
	case slow.wgInstalled:
		if line := firstNonEmptyLine(wgInterfaces); line == "" {
			snap.VPNStatusSummary = "WireGuard 未启用"
		} else if snap.WGEgressMode == "global" {
			snap.VPNStatusSummary = "WireGuard · 全局 (" + line + ")"
		} else {
			snap.VPNStatusSummary = "WireGuard · 仅内网 (" + line + ")"
		}
	}
	if c.Config != nil {
		cfg := c.Config.Get()
		snap.Airplane = cfg.AirplaneMode
		snap.DataAllowed = !cfg.UserDisabledData
		snap.Standalone = cfg.Standalone
		snap.WebPINConfigured = cfg.WebPIN != ""
		snap.WebhookConfigured = strings.TrimSpace(cfg.WebhookURL) != ""
	}
	snap.LEDsMuted = ReadLEDsMuted()
	if c.SMS != nil {
		snap.ArchiveRevision, snap.SMSArchiveCount = c.SMS.stats()
	}

	// ModemManager status, SIM identity and RF/cell telemetry
	simPath := ""
	if out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "-K"); err == nil {
		simPath = parseModemKV(out, &snap)
	}
	snap.DataEnabled = snap.ModemState == "connected" && snap.WWANIP != "" && snap.WWANIP != "—"
	if simPath != "" && simPath != "--" {
		// The SIM object path changes with the card and with ModemManager restarts.
		if simPath != slow.simPath || slow.iccid == "" {
			slow.simPath, slow.iccid, slow.imsi, slow.simOp = simPath, "", "", ""
			if simOut, err := c.Runner.Run(ctx, "mmcli", "-i", simPath, "-K"); err == nil {
				var sim StatusSnapshot
				ParseMMCLISIMKV(simOut, &sim)
				slow.iccid, slow.imsi, slow.simOp = sim.ICCID, sim.IMSI, sim.SIMOperatorName
			}
		}
		snap.ICCID, snap.IMSI, snap.SIMOperatorName = slow.iccid, slow.imsi, slow.simOp
	} else {
		slow.simPath, slow.iccid, slow.imsi, slow.simOp = "", "", "", ""
	}
	if snap.ModemState != "failed" && snap.ModemState != "unknown" {
		c.sigMu.Lock()
		needSetup := !c.signalSetupDone
		c.sigMu.Unlock()
		if needSetup {
			if _, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--signal-setup=5"); err == nil {
				c.sigMu.Lock()
				c.signalSetupDone = true
				c.sigMu.Unlock()
			}
		}
		if sigOut, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--signal-get", "-K"); err == nil {
			ParseMMCLISignalKV(sigOut, &snap)
		}
		if cellOut, err := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--nas-get-cell-location-info"); err == nil {
			band, earfcn, pci, cid, tac, rsrp, rsrq, rssi := ParseQMICellInfo(cellOut)
			if band != "" {
				snap.ActiveBand = band
			}
			if earfcn > 0 {
				snap.EARFCN = earfcn
			}
			if pci != "" {
				snap.PCI = pci
			}
			if cid != "" {
				snap.CellID = cid
			}
			if tac != "" {
				snap.TAC = tac
			}
			if snap.RSRP == 0 && rsrp != 0 {
				snap.RSRP = rsrp
			}
			if snap.RSRQ == 0 && rsrq != 0 {
				snap.RSRQ = rsrq
			}
			if snap.RSSI == 0 && rssi != 0 {
				snap.RSSI = rssi
			}
		}
		// SMS is read by the archive worker, independent of viewer count.
		snap.ActiveCalls = c.collectCalls(ctx)
	}

	if c.Traffic != nil {
		rec := c.Traffic.read()
		if snap.ICCID != "" {
			snap.SIMKey = digest("sim", snap.ICCID)[:20]
		}
		if okQMI && snap.SIMKey != "" && ctx.Err() == nil {
			var err error
			rec, err = c.Traffic.sample(snap.SIMKey, cellRx, cellTx, false)
			if err != nil {
				snap.TrafficWarning = "流量账本等待对时或存储恢复"
			}
		} else {
			snap.TrafficWarning = "等待 SIM 或基带计数，估算不入账"
		}
		if rec.SIM != "" && rec.SIM != snap.SIMKey {
			rec = TrafficRecord{Daily: []DailyTrafficEntry{}}
		}

		snap.MonthlyRxBytes = rec.RxBytes
		snap.MonthlyTxBytes = rec.TxBytes
		for _, d := range rec.Daily {
			if d.Date == time.Now().Format("2006-01-02") {
				snap.TodayRxBytes = d.RxBytes
				snap.TodayTxBytes = d.TxBytes
			}
		}
		snap.DailyTraffic = rec.Daily
	}
	return snap
}

func (c *Collector) collectWiFiClients(ctx context.Context) []ConnectedClient {
	clients := []ConnectedClient{}
	seen := map[string]bool{}
	if data, err := os.ReadFile("/var/lib/NetworkManager/dnsmasq-wlan0.leases"); err == nil {
		for _, line := range nonEmptyLines(string(data)) {
			f := strings.Fields(line)
			if len(f) >= 4 && !seen[f[2]] {
				seen[f[2]] = true
				name := f[3]
				if name == "*" {
					name = f[1]
				}
				clients = append(clients, ConnectedClient{Name: name, IPAddress: f[2], SignalRSSI: 0})
			}
		}
	}
	if out, err := c.Runner.Run(ctx, "ip", "neigh", "show", "dev", "wlan0"); err == nil {
		for _, line := range nonEmptyLines(out) {
			if strings.Contains(line, "FAILED") {
				continue
			}
			f := strings.Fields(line)
			if len(f) >= 4 && strings.Contains(f[0], ".") && !seen[f[0]] {
				seen[f[0]] = true
				name := f[0]
				for i := 0; i < len(f)-1; i++ {
					if f[i] == "lladdr" {
						name = f[i+1]
						break
					}
				}
				clients = append(clients, ConnectedClient{Name: name, IPAddress: f[0], SignalRSSI: 0})
			}
		}
	}
	return clients
}

var (
	smsIDRegex  = regexp.MustCompile(`/SMS/(\d+)`)
	callIDRegex = regexp.MustCompile(`/Call/(\d+)`)
)

// ParseMMCLISMSJSON parses `mmcli --sms=<id> -J` cleanly (preserving multi-line UTF-8 text and ISO-8601 timestamps).
func ParseMMCLISMSJSON(id, raw string) (LiveSMSItem, bool) {
	var wrapper struct {
		SMS struct {
			Content struct {
				Number string `json:"number"`
				Text   string `json:"text"`
			} `json:"content"`
			Properties struct {
				State     string `json:"state"`
				Timestamp string `json:"timestamp"`
				PDUType   string `json:"pdu-type"`
			} `json:"properties"`
		} `json:"sms"`
	}
	if err := json.Unmarshal([]byte(raw), &wrapper); err != nil {
		return LiveSMSItem{}, false
	}
	text := strings.TrimSpace(wrapper.SMS.Content.Text)
	if text == "" || text == "--" {
		return LiveSMSItem{}, false
	}
	num := strings.TrimSpace(wrapper.SMS.Content.Number)
	if num == "" || num == "--" {
		num = "未知"
	}
	state := strings.TrimSpace(wrapper.SMS.Properties.State)
	if state == "" || state == "--" {
		if strings.EqualFold(wrapper.SMS.Properties.PDUType, "submit") {
			state = "sent"
		} else {
			state = "received"
		}
	}
	ts := strings.TrimSpace(wrapper.SMS.Properties.Timestamp)
	if ts == "--" {
		ts = ""
	}
	return LiveSMSItem{
		ID:        id,
		Number:    num,
		Text:      text,
		Timestamp: ts,
		State:     state,
	}, true
}

// ParseMMCLICallJSON parses `mmcli -o <id> -J` into a structured LiveCallItem.
func ParseMMCLICallJSON(id, raw string) (LiveCallItem, bool) {
	var wrapper struct {
		Call struct {
			Properties struct {
				Number      string `json:"number"`
				Direction   string `json:"direction"`
				State       string `json:"state"`
				StateReason string `json:"state-reason"`
				AudioPort   string `json:"audio-port"`
			} `json:"properties"`
		} `json:"call"`
	}
	if err := json.Unmarshal([]byte(raw), &wrapper); err != nil {
		return LiveCallItem{}, false
	}
	clean := func(s string) string {
		s = strings.TrimSpace(s)
		if s == "--" {
			return ""
		}
		return s
	}
	item := LiveCallItem{
		ID:          id,
		Number:      clean(wrapper.Call.Properties.Number),
		Direction:   clean(wrapper.Call.Properties.Direction),
		State:       clean(wrapper.Call.Properties.State),
		StateReason: clean(wrapper.Call.Properties.StateReason),
		AudioPort:   clean(wrapper.Call.Properties.AudioPort),
	}
	if item.State == "" && item.Number == "" {
		return LiveCallItem{}, false
	}
	if item.Number == "" {
		item.Number = "未知号码"
	}
	return item, true
}

// collectSMS lists every message on the modem. Messages in a final state are
// cached per modem session, so an unchanged inbox costs one command per tick.
func (c *Collector) collectSMS(ctx context.Context, owner string) []LiveSMSItem {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-list-sms", "-J")
	if err != nil {
		out, err = c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-list-sms")
		if err != nil {
			return []LiveSMSItem{}
		}
	}
	c.smsMu.Lock()
	if owner == "" || owner != c.smsOwner {
		c.smsCache = map[string]LiveSMSItem{}
		c.smsOwner = owner
	}
	cache := c.smsCache
	c.smsMu.Unlock()

	matches := smsIDRegex.FindAllStringSubmatch(out, maxModemSMS)
	seen := map[string]bool{}
	items := make([]LiveSMSItem, 0, len(matches))
	for _, m := range matches {
		id := m[1]
		if seen[id] {
			continue
		}
		seen[id] = true
		if item, ok := cache[id]; ok && owner != "" {
			items = append(items, item)
			continue
		}
		item, ok := c.readSMS(ctx, id)
		if !ok {
			continue
		}
		items = append(items, item)
		if owner != "" && (item.State == "received" || item.State == "sent") {
			c.smsMu.Lock()
			if c.smsOwner == owner {
				c.smsCache[id] = item
			}
			c.smsMu.Unlock()
		}
	}
	c.smsMu.Lock()
	if c.smsOwner == owner {
		for id := range c.smsCache {
			if !seen[id] {
				delete(c.smsCache, id)
			}
		}
	}
	c.smsMu.Unlock()
	return items
}

func (c *Collector) readSMS(ctx context.Context, id string) (LiveSMSItem, bool) {
	if rawJSON, err := c.Runner.Run(ctx, "mmcli", "--sms="+id, "-J"); err == nil {
		if item, ok := ParseMMCLISMSJSON(id, rawJSON); ok {
			return item, true
		}
	}
	detail, err := c.Runner.Run(ctx, "mmcli", "--sms="+id, "-K")
	if err != nil {
		return LiveSMSItem{}, false
	}
	item := LiveSMSItem{ID: id, Number: "未知", State: "received"}
	for _, line := range nonEmptyLines(detail) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		switch k {
		case "sms.content.number":
			item.Number = v
		case "sms.content.text":
			item.Text = v
		case "sms.properties.timestamp":
			item.Timestamp = v
		case "sms.properties.state":
			item.State = v
		}
	}
	return item, item.Text != ""
}

func (c *Collector) collectCalls(ctx context.Context) []LiveCallItem {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-list-calls", "-J")
	if err != nil {
		return []LiveCallItem{}
	}
	matches := callIDRegex.FindAllStringSubmatch(out, 20)
	seen := map[string]bool{}
	items := make([]LiveCallItem, 0, len(matches))
	for _, m := range matches {
		id := m[1]
		if seen[id] {
			continue
		}
		seen[id] = true
		if rawJSON, err := c.Runner.Run(ctx, "mmcli", "-o", id, "-J"); err == nil {
			if item, ok := ParseMMCLICallJSON(id, rawJSON); ok {
				items = append(items, item)
			}
		}
	}
	return items
}

// Pure, unit-tested helper functions

func ExtractLabel(hostname string) string {
	if strings.Contains(hostname, "1917") {
		return "1917"
	}
	if strings.Contains(hostname, "1679") || hostname == "4G-wifi" {
		return "1679"
	}
	h := strings.TrimSpace(hostname)
	if h == "" {
		return "openstick"
	}
	return h
}

func DetectUSBProtocol(funcs []string) string {
	for _, f := range funcs {
		if strings.Contains(f, "ncm") {
			return "CDC NCM"
		}
	}
	for _, f := range funcs {
		if strings.Contains(f, "ecm") {
			return "CDC ECM"
		}
	}
	for _, f := range funcs {
		if strings.Contains(f, "rndis") {
			return "RNDIS"
		}
	}
	return "仅 ADB 调试"
}

func ParseSIMGPIOState(sel, sel2 string) int {
	if sel2 == "1" {
		return 2
	}
	return 1
}

// SplitNMCLITerse splits `nmcli -c no -t` lines while unescaping `\:` and `\\`.
func SplitNMCLITerse(line string, expectedFields int) []string {
	var fields []string
	var cur strings.Builder
	escaping := false
	for _, r := range line {
		if escaping {
			cur.WriteRune(r)
			escaping = false
		} else if r == '\\' {
			escaping = true
		} else if r == ':' && len(fields) < expectedFields-1 {
			fields = append(fields, cur.String())
			cur.Reset()
		} else {
			cur.WriteRune(r)
		}
	}
	if escaping {
		cur.WriteRune('\\')
	}
	fields = append(fields, cur.String())
	return fields
}

func ParseOption121Config(conf string) ([]string, string) {
	subnets := []string{}
	mode := "full"
	for _, raw := range nonEmptyLines(conf) {
		if strings.HasPrefix(raw, "# standby=") {
			mode = "reserve"
			for _, n := range strings.Split(strings.TrimPrefix(raw, "# standby="), ",") {
				if n != "" {
					subnets = append(subnets, n)
				}
			}
			continue
		}
		if strings.HasPrefix(raw, "#") {
			continue
		}
		if raw == "dhcp-option=usb0,3" && mode != "reserve" {
			mode = "split"
		}
		if strings.HasPrefix(raw, "dhcp-option=") && strings.Contains(raw, ",121,") {
			idx := strings.Index(raw, ",121,")
			tokens := strings.Split(raw[idx+5:], ",")
			for i := 0; i+1 < len(tokens); i += 2 {
				cidr := strings.TrimSpace(tokens[i])
				if cidr != "" && cidr != "0.0.0.0/0" && strings.Contains(cidr, "/") {
					subnets = append(subnets, cidr)
				}
			}
		}
	}
	return subnets, mode
}

func BuildOption121Config(subnets []string, mode string) string {
	return BuildOption121AndDNSConfigWithGateway(subnets, mode, "", nil, "192.168.68.1")
}

func BuildOption121AndDNSConfig(subnets []string, mode, homeDNS string, domains []string) string {
	return BuildOption121AndDNSConfigWithGateway(subnets, mode, homeDNS, domains, "192.168.68.1")
}

func BuildOption121AndDNSConfigWithGateway(subnets []string, mode, homeDNS string, domains []string, gatewayIP string) string {
	gw := strings.TrimSpace(gatewayIP)
	if gw == "" || gw == "—" {
		gw = "192.168.68.1"
	}
	var cleaned []string
	for _, s := range subnets {
		s = strings.TrimSpace(s)
		if s != "" && strings.Contains(s, "/") && s != "0.0.0.0/0" {
			cleaned = append(cleaned, s)
		}
	}
	var pairs []string
	for _, s := range cleaned {
		pairs = append(pairs, s+","+gw)
	}

	var lines []string
	if mode == "reserve" {
		lines = append(lines, "# standby="+strings.Join(cleaned, ","), "dhcp-option=usb0,3", "dhcp-option=usb0,6")
	} else if mode == "split" {
		lines = append(lines,
			"# Managed by stickd (Stick-Side Split-Routing: Home Only, No Default Gateway)",
			"dhcp-option=usb0,3",
			"dhcp-option=usb0,6",
		)
		if len(pairs) > 0 {
			lines = append(lines, "dhcp-option=usb0,121,"+strings.Join(pairs, ","))
		}
	} else if len(pairs) > 0 {
		lines = append(lines,
			"# Managed by stickd (Stick-Side Full 4G + Home)",
			"dhcp-option=usb0,121,"+strings.Join(pairs, ",")+",0.0.0.0/0,"+gw,
		)
	}

	dnsSrv := strings.TrimSpace(homeDNS)
	if dnsSrv != "" {
		for _, dom := range domains {
			dom = strings.Trim(strings.TrimSpace(dom), "/.")
			if dom != "" {
				lines = append(lines, "server=/"+dom+"/"+dnsSrv)
			}
		}
	}

	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n") + "\n"
}

func ParseSplitDNSConfig(conf string) (string, []string) {
	dnsSrv := ""
	domains := []string{}
	for _, raw := range nonEmptyLines(conf) {
		if !strings.HasPrefix(raw, "server=/") {
			continue
		}
		rest := strings.TrimPrefix(raw, "server=/")
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) == 2 && parts[0] != "" && parts[1] != "" {
			domains = append(domains, parts[0])
			if dnsSrv == "" {
				dnsSrv = parts[1]
			}
		}
	}
	return dnsSrv, domains
}

func parseModemKV(raw string, snap *StatusSnapshot) string {
	seenBands := map[string]bool{}
	seenCurBands := map[string]bool{}
	simPath := ""
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		switch {
		case k == "modem.generic.state":
			snap.ModemState = v
		case k == "modem.generic.state-failed-reason":
			snap.ModemFailedReason = v
		case k == "modem.generic.revision":
			snap.ModemRevision = strings.SplitN(v, "  ", 2)[0]
		case k == "modem.generic.equipment-identifier":
			snap.IMEI = v
		case k == "modem.generic.own-numbers.value[1]":
			snap.OwnNumber = v
		case k == "modem.generic.sim":
			simPath = v
		case k == "modem.generic.current-modes":
			snap.AllowedMode = v
		case k == "modem.3gpp.operator-name":
			snap.OperatorName = v
		case k == "modem.3gpp.operator-code":
			snap.OperatorCode = v
		case k == "modem.3gpp.registration-state":
			snap.RegistrationState = v
		case strings.HasPrefix(k, "modem.generic.access-technologies.value"):
			snap.AccessTech = strings.ToUpper(v)
		case k == "modem.generic.signal-quality.value":
			snap.SignalPercent, _ = strconv.Atoi(v)
		case strings.HasPrefix(k, "modem.generic.supported-bands.value") && strings.HasPrefix(v, "eutran-"):
			b := "B" + strings.TrimPrefix(v, "eutran-")
			if !seenBands[b] {
				seenBands[b] = true
				snap.SupportedBands = append(snap.SupportedBands, b)
			}
		case strings.HasPrefix(k, "modem.generic.current-bands.value") && strings.HasPrefix(v, "eutran-"):
			if !seenCurBands[v] {
				seenCurBands[v] = true
				snap.CurrentBands = append(snap.CurrentBands, v)
			}
		}
	}
	return simPath
}

func ParseMMCLISIMKV(raw string, snap *StatusSnapshot) {
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		switch k {
		case "sim.properties.iccid":
			snap.ICCID = v
		case "sim.properties.imsi":
			snap.IMSI = v
		case "sim.properties.operator-name":
			snap.SIMOperatorName = v
		}
	}
}

func ParseMMCLISignalKV(raw string, snap *StatusSnapshot) {
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		f, err := strconv.ParseFloat(v, 64)
		if err != nil {
			continue
		}
		switch k {
		case "modem.signal.lte.rsrp":
			snap.RSRP = f
		case "modem.signal.lte.rsrq":
			snap.RSRQ = f
		case "modem.signal.lte.snr":
			snap.SINR = f
		case "modem.signal.lte.rssi":
			snap.RSSI = f
		}
	}
}

var (
	qmiRxBytesRe = regexp.MustCompile(`RX bytes OK:\s*(\d+)`)
	qmiTxBytesRe = regexp.MustCompile(`TX bytes OK:\s*(\d+)`)
	qmiEARFCNRe  = regexp.MustCompile(`EUTRA Absolute RF Channel Number:\s*'(\d+)'(?:\s*\(([^)]+)\))?`)
	qmiBandNumRe = regexp.MustCompile(`band\s+(\d+)(?::\s*([0-9]+))?`)
	qmiSingleQRe = regexp.MustCompile(`'([^']+)'`)
)

func ParseQMIWDSPacketStats(raw string) (rxBytes, txBytes uint64, ok bool) {
	mr := qmiRxBytesRe.FindStringSubmatch(raw)
	mt := qmiTxBytesRe.FindStringSubmatch(raw)
	if len(mr) < 2 || len(mt) < 2 {
		return 0, 0, false
	}
	rx, err1 := strconv.ParseUint(mr[1], 10, 64)
	tx, err2 := strconv.ParseUint(mt[1], 10, 64)
	if err1 != nil || err2 != nil {
		return 0, 0, false
	}
	return rx, tx, true
}

func ParseQMICellInfo(raw string) (activeBand string, earfcn int, pci, cellID, tac string, rsrp, rsrq, rssi float64) {
	inCell0 := false
	for _, line := range nonEmptyLines(raw) {
		if strings.HasPrefix(line, "Cell [0]:") {
			inCell0 = true
			continue
		}
		if strings.HasPrefix(line, "Cell [1]:") || strings.HasPrefix(line, "Interfrequency") || strings.HasPrefix(line, "LTE Info Neighboring") {
			inCell0 = false
		}
		switch {
		case strings.HasPrefix(line, "Tracking Area Code:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				tac = m[1]
			}
		case strings.HasPrefix(line, "Global Cell ID:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				cellID = m[1]
			}
		case strings.HasPrefix(line, "Serving Cell ID:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				pci = m[1]
			}
		case strings.HasPrefix(line, "EUTRA Absolute RF Channel Number:"):
			if m := qmiEARFCNRe.FindStringSubmatch(line); len(m) >= 2 {
				earfcn, _ = strconv.Atoi(m[1])
				if len(m) >= 3 && m[2] != "" {
					if bm := qmiBandNumRe.FindStringSubmatch(strings.ToLower(m[2])); len(bm) >= 2 {
						if len(bm) >= 3 && bm[2] != "" {
							activeBand = "Band " + bm[1] + " (" + bm[2] + " MHz)"
						} else {
							activeBand = "Band " + bm[1]
						}
					} else {
						activeBand = m[2]
					}
				}
			}
		case inCell0 && strings.HasPrefix(line, "RSRP:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rsrp, _ = strconv.ParseFloat(m[1], 64)
			}
		case inCell0 && strings.HasPrefix(line, "RSRQ:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rsrq, _ = strconv.ParseFloat(m[1], 64)
			}
		case inCell0 && strings.HasPrefix(line, "RSSI:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rssi, _ = strconv.ParseFloat(m[1], 64)
			}
		}
	}
	return
}

func (c *Collector) collectCellularBytes(ctx context.Context) (uint64, uint64, bool) {
	if out, err := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--wds-get-packet-statistics"); err == nil {
		if rx, tx, ok := ParseQMIWDSPacketStats(out); ok {
			return rx, tx, true
		}
	}
	return 0, 0, false
}

func ReadLEDsMuted() bool {
	leds := []string{"blue:wan", "green:wlan", "red:power"}
	found := 0
	for _, name := range leds {
		trig, err := os.ReadFile("/sys/class/leds/" + name + "/trigger")
		if err != nil {
			continue
		}
		found++
		if !strings.Contains(string(trig), "[none]") {
			return false
		}
		b, err := os.ReadFile("/sys/class/leds/" + name + "/brightness")
		if err == nil && strings.TrimSpace(string(b)) != "0" {
			return false
		}
	}
	return found > 0
}

func readUint64File(path string) uint64 {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	v, _ := strconv.ParseUint(strings.TrimSpace(string(b)), 10, 64)
	return v
}

func nonEmptyLines(s string) []string {
	var out []string
	for _, line := range strings.Split(s, "\n") {
		t := strings.TrimSpace(line)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}

func readSensor(pattern string, scale, low, high float64) *float64 {
	paths, _ := filepath.Glob(pattern)
	for _, path := range paths {
		b, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		v, err := strconv.ParseInt(strings.TrimSpace(string(b)), 10, 64)
		value := float64(v) / scale
		if err == nil && value >= low && value <= high {
			return &value
		}
	}
	return nil
}

func firstNonEmptyLine(s string) string {
	lines := nonEmptyLines(s)
	if len(lines) == 0 {
		return ""
	}
	return lines[0]
}
