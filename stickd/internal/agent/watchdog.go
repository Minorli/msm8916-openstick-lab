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

// keepBamDmuxAwake disables Linux runtime PM autosuspend on Qualcomm bam-dmux,
// preventing mainline 6.12 "bam-dmux: Failed to resume: -22" EAGAIN wedges on wwan0.
func keepBamDmuxAwake() bool {
	// Disable Magic SysRq: the floating UART RX pad (ttyMSM0) on UFI001C PCBs picks up
	// LTE RF TX EMI as UART BREAK + random bytes, which can trigger SysRq+b (instant reboot)
	// under Debian's default kernel.sysrq=438.
	_ = os.WriteFile("/proc/sys/kernel/sysrq", []byte("0\n"), 0o644)
	// Soft-block unused Bluetooth radio (hci0) to save PM8916 / wcnss idle power.
	if rfEntries, err := filepath.Glob("/sys/class/rfkill/rfkill*/type"); err == nil {
		for _, tp := range rfEntries {
			if raw, rerr := os.ReadFile(tp); rerr == nil && strings.TrimSpace(string(raw)) == "bluetooth" {
				_ = os.WriteFile(filepath.Join(filepath.Dir(tp), "soft"), []byte("1\n"), 0o644)
			}
		}
	}
	matches, err := filepath.Glob("/sys/bus/platform/devices/*bam-dmux*/power/control")
	if err != nil || len(matches) == 0 {
		return false
	}
	ok := false
	for _, p := range matches {
		if err := os.WriteFile(p, []byte("on\n"), 0o644); err == nil {
			ok = true
		} else if raw, rerr := os.ReadFile(p); rerr == nil && strings.TrimSpace(string(raw)) == "on" {
			ok = true
		}
	}
	return ok
}

func readBamDmuxNoPM() bool {
	matches, _ := filepath.Glob("/sys/bus/platform/devices/*bam-dmux*/power/control")
	for _, p := range matches {
		if raw, err := os.ReadFile(p); err == nil && strings.TrimSpace(string(raw)) == "on" {
			return true
		}
	}
	return false
}

// StartPowerBankWatchdog monitors UDC state. When powered by a power bank / charger
// (no USB host enumeration for 15+ seconds), it automatically ensures the 2.4GHz Wi-Fi
// AP ("WIFI") is active so the user is never stranded without hotspot access outdoors.
func StartPowerBankWatchdog(ctx context.Context, ctrl *Controller) {
	if keepBamDmuxAwake() {
		log.Printf("[watchdog] disabled bam-dmux runtime autosuspend (power/control=on)")
	}
	go func() {
		// Allow initial boot/USB enumeration to settle
		select {
		case <-ctx.Done():
			return
		case <-time.After(15 * time.Second):
		}

		// Reconcile Wi-Fi radio power once boot/autoconnect has settled:
		// - If WIFI AP is already up (boot autoconnect), apply 14 dBm TX power cap.
		// - If on USB host and wlan0 is idle/disconnected, power down Wi-Fi radio to save heat.
		if ctrl.ops.TryLock() {
			reconcileInitialWiFiPower(ctx, ctrl, ClassifyPowerSource(ReadUDCState()))
			ctrl.ops.Unlock()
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

func reconcileInitialWiFiPower(ctx context.Context, ctrl *Controller, powerSource string) {
	if ctrl == nil || ctrl.Runner == nil {
		return
	}
	out, err := ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION", "dev", "status")
	if err != nil {
		return
	}
	for _, line := range nonEmptyLines(out) {
		if line == "wlan0:connected:WIFI" {
			ctrl.applyHotspotTxPower(ctx)
			return
		}
		if powerSource == "usb_host" && strings.HasPrefix(line, "wlan0:disconnected:") {
			log.Printf("[watchdog] USB-only mode with idle wlan0; powering down Wi-Fi radio to reduce heat")
			_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "off")
			return
		}
	}
}

func dmsUIMUnavailable(out string, err error) bool {
	// qmicli emits protocol error 37 on stderr and exits non-zero.
	return strings.Contains(out, "UimUninitialized") || (err == nil && strings.Contains(out, "not-present"))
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
	dmsUIMUninitialized := dmsUIMUnavailable(dmsUIMOut, dmsUIMErr)

	mmOut, mmErr := ctrl.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
	mmSimMissing := mmErr == nil && strings.Contains(mmOut, "sim-missing")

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

// A fresh handshake through a cellular-only uplink is positive evidence
// when both public ICMP targets time out. Avoid redialing a working tunnel.
func recentGlobalHandshake(st StatusSnapshot, now time.Time) bool {
	age := now.Unix() - st.WGHandshake
	return st.DataEnabled && st.WGActive && st.WGEgressMode == "global" && st.WiFiRole != "sta" &&
		st.WGHandshake > 0 && age >= 0 && age < 150
}

func (s *Server) recoverHome(ctx context.Context, homeFailures int) time.Duration {
	c := s.Controller
	c.ops.Lock()
	defer c.ops.Unlock()
	current, snap := c.policy(), s.feed.get()
	if ctx.Err() != nil || !snap.DataEnabled || len(snap.ActiveCalls) > 0 || time.Since(snap.CollectedAt) > 40*time.Second ||
		current.WGMode == "off" || current.AirplaneMode || current.UserDisabledData || c.trial.until() != 0 {
		return 0
	}
	if snap.WGConfigured && !snap.WGActive {
		if _, err := os.Stat("/opt/mysticks/.legacy-wg-home"); current.WGMode == "" && err != nil {
			return 0
		}
		if _, _, active := WireGuardState(ctx, c.Runner); active {
			return 0
		}
		if err := c.SetWireGuardEnabled(ctx, true); err == nil {
			c.timeline.add("已恢复回家隧道")
			s.kick()
		}
		return 3 * time.Minute
	}
	if snap.WGActive && homeFailures >= 2 && time.Now().Unix()-snap.WGHandshake > 180 {
		if c.refreshEndpoint(ctx) {
			c.timeline.add("家庭探测失败，已刷新对端地址")
		}
		return 5 * time.Minute
	}
	return 0
}

// Run one recovery decision at a time. Never reset the modem because home is down.
func (s *Server) guard(ctx context.Context) {
	c := s.Controller
	var failures, missing, homeFailures int
	var retry, heal, refresh, probe time.Time
	tick := time.NewTicker(10 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		case <-s.feed.bearerReady:
			// A newly established bearer need not wait for the last registered-state probe.
			probe = time.Time{}
			failures, homeFailures = 0, 0
		}
		snap := s.feed.get()
		cfg := c.policy()
		if snap.Sequence == 0 || time.Since(snap.CollectedAt) > 40*time.Second || cfg.AirplaneMode || c.trial.until() != 0 || len(snap.ActiveCalls) > 0 {
			continue
		}
		if snap.ModemState == "failed" || snap.ModemState == "unknown" {
			missing++
			// Explicit failed/sim-missing (e.g. cold-boot coex crash) heals on the first 10s tick;
			// transient "unknown" waits 2 ticks (20s) to avoid racing normal ModemManager startup.
			threshold := 2
			if snap.ModemState == "failed" && snap.ModemFailedReason == "sim-missing" {
				threshold = 1
			}
			if missing >= threshold && c.smartHealEnabled() && time.Now().After(heal) && c.ops.TryLock() {
				if healStuckModem(ctx, c) {
					c.smartHeal.record("SIM 初始化异常恢复", true)
					c.timeline.add("智能自愈：SIM 初始化异常，已尝试恢复")
					heal = time.Now().Add(10 * time.Minute)
				} else {
					heal = time.Now().Add(45 * time.Second)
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
		online := c.cellularProbe(ctx, snap.DataEnabled)
		var home *bool
		if online != nil && *online && snap.WGActive {
			home = c.probe(ctx, "home", homeTarget())
		}
		s.feed.mu.Lock()
		currentSnap := s.feed.value
		if currentSnap.SIMKey != snap.SIMKey || currentSnap.DataEnabled != snap.DataEnabled || currentSnap.WGActive != snap.WGActive {
			s.feed.mu.Unlock()
			continue
		}
		if online != nil && !*online && recentGlobalHandshake(currentSnap, time.Now()) {
			online = nil
		}
		old := s.feed.cellular
		s.feed.cellular = online
		s.feed.home = home
		s.feed.mu.Unlock()
		if online == nil {
			failures = 0
			continue
		}
		if *online {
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
			if time.Now().After(refresh) && ((snap.WGConfigured && !snap.WGActive) || homeFailures >= 2) {
				refresh = time.Now().Add(s.recoverHome(ctx, homeFailures))
			}
			continue
		}
		failures++
		if failures == 1 {
			c.timeline.add("蜂窝直连未通过，等待复查")
		}
		if (snap.ModemState == "registered" || failures >= 3) && c.smartHealEnabled() && time.Now().After(retry) && c.ops.TryLock() {
			current := c.policy()
			if !current.AirplaneMode && !current.UserDisabledData && c.trial.until() == 0 {
				out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
				var live StatusSnapshot
				parseModemKV(out, &live)
				if err == nil && live.ModemState == snap.ModemState {
					keepBamDmuxAwake()
					c.timeline.add("智能自愈：蜂窝承载异常，尝试重新拨号")
					c.smartHeal.record("蜂窝承载异常重拨", false)
					upOut, upErr := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
					if upErr != nil && (strings.Contains(upOut, "could not be readied") || strings.Contains(upOut, "config-failed")) && time.Now().After(heal) && c.smartHeal.allowDeepHeal(time.Now()) {
						log.Printf("[modem-heal] bearer activation wedged (%s); cycling modem operating mode and ModemManager", strings.TrimSpace(upOut))
						c.timeline.add("智能自愈：基带数据通道卡死，正在阶梯重置恢复")
						c.smartHeal.record("基带通道卡死深度自愈", true)
						_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-set-operating-mode=low-power")
						time.Sleep(1200 * time.Millisecond)
						_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-set-operating-mode=online")
						time.Sleep(2 * time.Second)
						_, _ = c.Runner.Run(ctx, "systemctl", "restart", "ModemManager")
						time.Sleep(7 * time.Second)
						_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
						heal = time.Now().Add(15 * time.Minute)
					}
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
