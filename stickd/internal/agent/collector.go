package agent

import (
	"context"
	"math"
	"os"
	"os/exec"
	"path/filepath"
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

func NewCollector(r CommandRunner) *Collector {
	if r == nil {
		r = OSRunner{}
	}
	return &Collector{Runner: r}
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
	snap.Temperature, snap.ThermalZones = readThermalZones("/sys/class/thermal/thermal_zone*")
	if snap.Temperature == nil {
		snap.Temperature = readSensor("/sys/class/thermal/thermal_zone*/temp", 1000, -40, 150)
	}
	snap.Voltage = readSensor("/sys/class/power_supply/*/voltage_now", 1e6, 0, 30)
	snap.Current = readSensor("/sys/class/power_supply/*/current_now", 1e6, -20, 20)
	snap.WatchdogActive, snap.WatchdogTimeout = readWatchdogStatus("/sys/class/watchdog/watchdog0")
	snap.HWButtonReady = FindHardwareButtonDevice() != ""
	snap.BamDmuxNoPM = readBamDmuxNoPM()
	snap.USBHIDActive, snap.USBMassStorageActive, snap.USBMassStorageRO, snap.USBACMActive = readUSBLabGadgetState()
	snap.USBDriveSizeMB, snap.USBDriveUsedMB = readUSBDriveStats(usbDriveImagePath)
	snap.NFTAvailable = hasNFTBinary()
	snap.DropzoneFileCount, snap.DropzoneUsedBytes, _, _ = readDropzoneSummary(defaultDropzoneDir)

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
	stations := map[string]iwStationInfo{}
	if out, err := c.Runner.Run(ctx, "iw", "dev", "wlan0", "station", "dump"); err == nil {
		stations = ParseIWStationDump(out)
	}
	if data, err := os.ReadFile("/var/lib/NetworkManager/dnsmasq-wlan0.leases"); err == nil {
		for _, line := range nonEmptyLines(string(data)) {
			f := strings.Fields(line)
			if len(f) >= 4 && !seen[f[2]] {
				seen[f[2]] = true
				mac := strings.ToLower(f[1])
				name := f[3]
				if name == "*" {
					name = mac
				}
				st := stations[mac]
				clients = append(clients, ConnectedClient{
					Name: name, IPAddress: f[2], MAC: mac,
					SignalRSSI: st.SignalRSSI, RxBytes: st.RxBytes, TxBytes: st.TxBytes,
				})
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
				mac := ""
				name := f[0]
				for i := 0; i < len(f)-1; i++ {
					if f[i] == "lladdr" {
						mac = strings.ToLower(f[i+1])
						name = mac
						break
					}
				}
				st := stations[mac]
				clients = append(clients, ConnectedClient{
					Name: name, IPAddress: f[0], MAC: mac,
					SignalRSSI: st.SignalRSSI, RxBytes: st.RxBytes, TxBytes: st.TxBytes,
				})
			}
		}
	}
	return clients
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

func readThermalZones(pattern string) (*float64, map[string]float64) {
	dirs, _ := filepath.Glob(pattern)
	sort.Strings(dirs)
	zones := make(map[string]float64)
	var maxVal float64
	hasMax := false
	for _, dir := range dirs {
		rawTemp, err := os.ReadFile(filepath.Join(dir, "temp"))
		if err != nil {
			continue
		}
		v, err := strconv.ParseInt(strings.TrimSpace(string(rawTemp)), 10, 64)
		if err != nil {
			continue
		}
		c := math.Round(float64(v)/100.0) / 10.0 // millidegrees -> 0.1 C
		if c < -40 || c > 150 {
			continue
		}
		rawType, _ := os.ReadFile(filepath.Join(dir, "type"))
		t := strings.ToLower(strings.TrimSpace(string(rawType)))
		key := ""
		switch {
		case strings.Contains(t, "modem"):
			key = "modem"
		case strings.HasPrefix(t, "cpu"):
			key = "cpu"
		case strings.Contains(t, "gpu"):
			key = "gpu"
		case strings.HasPrefix(t, "pm"):
			key = "pmic"
		case strings.Contains(t, "camera"):
			// Unused dummy sensor on headless dongle; still counts toward max only if nothing else exists.
			key = ""
		default:
			if t != "" {
				key = t
			}
		}
		if key != "" {
			if prev, ok := zones[key]; !ok || c > prev {
				zones[key] = c
			}
			if !hasMax || c > maxVal {
				maxVal = c
				hasMax = true
			}
		} else if !hasMax {
			maxVal = c
			hasMax = true
		}
	}
	if !hasMax {
		return nil, nil
	}
	if len(zones) == 0 {
		zones = nil
	}
	return &maxVal, zones
}

func readWatchdogStatus(baseDir string) (bool, int) {
	st, err := os.ReadFile(filepath.Join(baseDir, "state"))
	if err != nil {
		return false, 0
	}
	active := strings.TrimSpace(string(st)) == "active"
	var timeout int
	if raw, err := os.ReadFile(filepath.Join(baseDir, "timeout")); err == nil {
		timeout, _ = strconv.Atoi(strings.TrimSpace(string(raw)))
	}
	return active, timeout
}

func firstNonEmptyLine(s string) string {
	lines := nonEmptyLines(s)
	if len(lines) == 0 {
		return ""
	}
	return lines[0]
}
