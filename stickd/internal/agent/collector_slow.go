package agent

import (
	"context"
	"os"
	"strconv"
	"strings"
	"time"
)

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
