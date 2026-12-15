package agent

import (
	"context"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// ReadUDCState inspects Linux USB Device Controller state (e.g. "configured", "not attached", "powered").
func ReadUDCState() string {
	matches, err := filepath.Glob("/sys/class/udc/*/state")
	if err != nil || len(matches) == 0 {
		return "unknown"
	}
	b, err := os.ReadFile(matches[0])
	if err != nil {
		return "unknown"
	}
	s := strings.TrimSpace(string(b))
	if s == "" {
		return "unknown"
	}
	return s
}

// ClassifyPowerSource determines whether the stick is enumerated by a USB host (Mac/PC)
// or running standalone on a power bank / wall charger.
func ClassifyPowerSource(udcState string) string {
	switch strings.ToLower(strings.TrimSpace(udcState)) {
	case "configured":
		return "usb_host"
	case "not attached", "attached", "powered", "suspended", "default":
		return "power_bank"
	default:
		return "unknown"
	}
}

// StartPowerBankWatchdog monitors UDC state. When powered by a power bank / charger
// (no USB host enumeration for 15+ seconds), it automatically ensures the 2.4GHz Wi-Fi
// AP ("WIFI") is active so the user is never stranded without hotspot access outdoors.
func StartPowerBankWatchdog(ctx context.Context, ctrl *Controller) {
	go func() {
		// Allow initial boot/USB enumeration to settle
		select {
		case <-ctx.Done():
			return
		case <-time.After(15 * time.Second):
		}

		ticker := time.NewTicker(10 * time.Second)
		defer ticker.Stop()

		var standaloneSince time.Time
		var synced, nextTry time.Time
		for {
			state := ReadUDCState()
			src := ClassifyPowerSource(state)
			if src == "power_bank" && state != "suspended" {
				if standaloneSince.IsZero() {
					standaloneSince = time.Now()
				}
				if time.Since(standaloneSince) >= 10*time.Second && ctrl.ops.TryLock() {
					policy := ctrl.policy()
					if policy.Standalone != "inbox" && policy.Standalone != "sta" && ctrl.trial.until() == 0 {
						ensureHotspotUp(ctx, ctrl)
					}
					ctrl.ops.Unlock()
				}
			} else {
				standaloneSince = time.Time{}
			}
			if synced.IsZero() && time.Now().After(nextTry) && !ctrl.policy().AirplaneMode {
				nextTry = time.Now().Add(45 * time.Second)
				if out, _ := ctrl.Runner.Run(ctx, "timedatectl", "show", "-p", "NTPSynchronized", "--value"); strings.TrimSpace(out) == "yes" || ctrl.BootstrapSNTP(ctx) {
					synced = time.Now()
				}
			}

			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
}

func ensureHotspotUp(ctx context.Context, ctrl *Controller) {
	if ctrl == nil || ctrl.Runner == nil {
		return
	}
	out, err := ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION", "dev", "status")
	if err != nil {
		return
	}
	for _, line := range nonEmptyLines(out) {
		if strings.HasPrefix(line, "wlan0:connected:") {
			return // Already serving hotspot AP
		}
	}
	log.Printf("[watchdog] power-bank mode detected (UDC=%s) and WIFI AP is not active; bringing up WIFI hotspot", ReadUDCState())
	_ = ctrl.SetHotspotEnabled(ctx, true)

}

// healStuckModem recovers MSM8916 baseband when cold/soft boot leaves QMI DMS in
// "shutting-down"/"low-power"/"offline", or leaves DMS UIM stuck in "not-present"/"UimUninitialized"
// even though QMI UIM sees the SIM present (which causes ModemManager to fail with sim-missing).
func healStuckModem(ctx context.Context, ctrl *Controller) bool {
	if ctrl == nil || ctrl.Runner == nil || ctrl.policy().AirplaneMode {
		return false
	}
	if _, err := os.Stat("/dev/wwan0qmi0"); err != nil {
		return false
	}
	opOut, err := ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-get-operating-mode")
	if err != nil {
		return false
	}
	dmsStuck := strings.Contains(opOut, "'shutting-down'") ||
		strings.Contains(opOut, "'low-power'") ||
		strings.Contains(opOut, "'offline'")

	uimOut, uimErr := ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-get-card-status")
	simPresent := (uimErr == nil && strings.Contains(uimOut, "Card state: 'present'"))

	dmsUIMOut, dmsUIMErr := ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-uim-get-state")
	dmsUIMUninitialized := dmsUIMErr == nil && (strings.Contains(dmsUIMOut, "not-present") || strings.Contains(dmsUIMOut, "UimUninitialized"))

	mmOut, _ := ctrl.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
	mmSimMissing := strings.Contains(mmOut, "sim-missing")

	if !dmsStuck && !(simPresent && (dmsUIMUninitialized || mmSimMissing)) {
		return false
	}

	log.Printf("[modem-heal] recovering baseband (dmsStuck=%v simPresent=%v dmsUIMBad=%v mmSimMissing=%v)", dmsStuck, simPresent, dmsUIMUninitialized, mmSimMissing)
	_, _ = ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-set-operating-mode=online")
	_, _ = ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-off=1")
	time.Sleep(600 * time.Millisecond)
	_, _ = ctrl.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-on=1")
	time.Sleep(2500 * time.Millisecond)
	_, _ = ctrl.Runner.Run(ctx, "systemctl", "restart", "ModemManager")
	time.Sleep(7 * time.Second)
	if !ctrl.policy().UserDisabledData {
		_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
	}
	return true
}

// Run one recovery decision at a time. Never reset the modem because home is down.
func (s *Server) guard(ctx context.Context) {
	c := s.Controller
	var failures, missing, homeFailures int
	var retry, heal, refresh, probe time.Time
	tick := time.NewTicker(20 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
		snap := s.feed.get()
		cfg := c.policy()
		if snap.Sequence == 0 || time.Since(snap.CollectedAt) > 40*time.Second || cfg.AirplaneMode || c.trial.until() != 0 || len(snap.ActiveCalls) > 0 {
			continue
		}
		if snap.ModemState == "failed" || snap.ModemState == "unknown" {
			missing++
			if missing >= 2 && time.Now().After(heal) && c.ops.TryLock() {
				if healStuckModem(ctx, c) {
					c.timeline.add("SIM 初始化异常，已尝试恢复")
					heal = time.Now().Add(10 * time.Minute)
				}
				c.ops.Unlock()
			}
			continue
		}
		missing = 0
		if cfg.UserDisabledData {
			continue
		}
		if snap.ModemState != "registered" && !snap.DataEnabled {
			continue
		}
		if time.Now().Before(probe) {
			continue
		}
		probe = time.Now().Add(60 * time.Second)
		online := snap.DataEnabled && (c.probe(ctx, "wwan0", "223.5.5.5") || c.probe(ctx, "wwan0", "1.1.1.1"))
		var home *bool
		target := homeTarget()
		if online && snap.WGActive && target != "" {
			ok := c.probe(ctx, "home", target)
			home = &ok
		}
		s.feed.mu.Lock()
		old := s.feed.cellular
		s.feed.cellular = &online
		s.feed.home = home
		s.feed.mu.Unlock()
		if online {
			if old != nil && !*old {
				c.timeline.add("蜂窝直连恢复")
			}
			failures = 0
			if home != nil && !*home {
				homeFailures++
			} else {
				homeFailures = 0
			}
			if homeFailures == 1 {
				c.timeline.add("蜂窝正常，家庭探测未响应")
			}
			if time.Now().After(refresh) && c.ops.TryLock() {
				current := c.policy()
				if current.WGMode != "off" && !current.AirplaneMode && !current.UserDisabledData && c.trial.until() == 0 {
					_, legacy := os.Stat("/opt/mysticks/.legacy-wg-home")
					if snap.WGConfigured && !snap.WGActive && (current.WGMode != "" || legacy == nil) {
						if err := c.SetWireGuardEnabled(ctx, true); err == nil {
							c.timeline.add("已恢复回家隧道")
						}
						refresh = time.Now().Add(3 * time.Minute)
					} else if homeFailures >= 2 && time.Now().Unix()-snap.WGHandshake > 180 {
						if c.refreshEndpoint(ctx) {
							c.timeline.add("家庭探测失败，已刷新对端地址")
						}
						refresh = time.Now().Add(5 * time.Minute)
					}
				}
				c.ops.Unlock()
			}
			continue
		}
		failures++
		if failures == 1 {
			c.timeline.add("蜂窝直连未通过，等待复查")
		}
		if (snap.ModemState == "registered" || failures >= 3) && time.Now().After(retry) && c.ops.TryLock() {
			current := c.policy()
			if !current.AirplaneMode && !current.UserDisabledData && c.trial.until() == 0 {
				out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
				var live StatusSnapshot
				parseModemKV(out, &live)
				if err == nil && live.ModemState == snap.ModemState {
					c.timeline.add("蜂窝承载异常，尝试重新连接")
					_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
					retry = time.Now().Add(time.Minute << min(failures-1, 4))
				}
			}
			c.ops.Unlock()
		}
	}
}

// IsAllowedLocalClient is used for address-only checks, including isolated unit tests.
func IsAllowedLocalClient(remote string) bool {
	ip := clientIP(remote)
	if ip.IsLoopback() {
		return true
	}
	if ip.To4() == nil {
		return false
	}
	return strings.HasPrefix(ip.String(), "10.42.0.") || strings.HasPrefix(ip.String(), "192.168.68.")
}
