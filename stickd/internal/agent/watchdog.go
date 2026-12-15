package agent

import (
	"context"
	"log"
	"net"
	"net/http"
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

		consecutivePowerBank := 0
		sntpDone := false
		for {
			state := ReadUDCState()
			src := ClassifyPowerSource(state)
			if src == "power_bank" {
				consecutivePowerBank++
				if consecutivePowerBank >= 1 {
					ensureHotspotUp(ctx, ctrl)
				}
			} else {
				consecutivePowerBank = 0
			// Wait: in wifi_hotspot mode, usb0 is intentionally turned down by user, so do not force usb0 back up.
			if src == "usb_host" && !sntpDone && time.Now().Year() < 2025 {
				if ctrl.BootstrapSNTP(ctx) {
					sntpDone = true
				}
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
		if line == "wlan0:connected:WIFI" {
			return // Already serving hotspot AP
		}
	}
	log.Printf("[watchdog] power-bank mode detected (UDC=%s) and WIFI AP is not active; bringing up WIFI hotspot", ReadUDCState())
	_ = ctrl.SetHotspotEnabled(ctx, true)
	// Also attempt pure-IP SNTP bootstrap when running standalone without a Mac host
	_ = ctrl.BootstrapSNTP(ctx)
}

// healStuckModem recovers MSM8916 baseband when cold/soft boot leaves QMI DMS in
// "shutting-down"/"low-power"/"offline", or leaves DMS UIM stuck in "not-present"/"UimUninitialized"
// even though QMI UIM sees the SIM present (which causes ModemManager to fail with sim-missing).
func healStuckModem(ctx context.Context, ctrl *Controller) bool {
	if ctrl == nil || ctrl.Runner == nil || ctrl.AirplaneMode {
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
	dmsUIMUninitialized := dmsUIMErr != nil || !strings.Contains(dmsUIMOut, "'initialization-completed'")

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
	_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
	return true
}

// StartZombieBearerWatchdog periodically checks baseband boot health + cellular data-plane liveness.
// 1) Automatically recovers MSM8916 cold-boot DMS shutting-down / DMS UIM UimUninitialized within seconds of rmtfs ready.
// 2) Probes cellular connectivity (CN + Global targets) with exponential backoff when connected.
func StartZombieBearerWatchdog(ctx context.Context, coll *Collector, ctrl *Controller) {
	// Boot-time baseband self-heal loop (spaced at 20s so an in-progress ModemManager init is never interrupted)
	go func() {
		for attempt := 0; attempt < 6; attempt++ {
			select {
			case <-ctx.Done():
				return
			case <-time.After(20 * time.Second):
			}
			mmOut, _ := ctrl.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
			if strings.Contains(mmOut, "modem.generic.state                             : connected") {
				return
			}
			if healStuckModem(ctx, ctrl) {
				if _, conf, act := WireGuardState(ctx, ctrl.Runner); conf && !act {
					log.Printf("[modem-heal] modem recovered; restarting mysticks-wg-home.service")
					_, _ = ctrl.Runner.Run(ctx, "systemctl", "restart", "--no-block", "mysticks-wg-home.service")
				}
			}
		}
	}()

	go func() {
		backoff := 60 * time.Second
		consecutiveFails := 0
		for {
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}

			snap := coll.Collect(ctx, false, 10808)
			if snap.ModemState == "failed" || snap.ModemState == "unknown" {
				if healStuckModem(ctx, ctrl) {
					backoff = 30 * time.Second
					continue
				}
			}
			// Auto-redial if carrier/CSFB dropped wwan0 back to "registered" (and user didn't disable data or airplane mode)
			if snap.ModemState == "registered" && !ctrl.AirplaneMode && !ctrl.UserDisabledData {
				log.Printf("[bearer-watchdog] modem registered without data bearer (likely CSFB/tower drop); reconnecting modem")
				_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
				backoff = 30 * time.Second
				continue
			}
			if snap.ModemState != "connected" || snap.WWANIP == "" || snap.WWANIP == "—" {
				consecutiveFails = 0
				backoff = 30 * time.Second
				continue
			}

			// Lightweight probe to detect silent GTP tunnel stalls across China and global networks.
			// Succeed if either CN (223.5.5.5) or global (1.1.1.1) responds so overseas travel never false-triggers.
			probeTargets := []string{"223.5.5.5", "1.1.1.1"}
			var probeErr error
			for _, target := range probeTargets {
				if snap.WGEgressMode == "global" {
					_, probeErr = ctrl.Runner.Run(ctx, "ping", "-c", "1", "-W", "3", target)
				} else {
					_, probeErr = ctrl.Runner.Run(ctx, "ping", "-I", "wwan0", "-c", "1", "-W", "3", target)
				}
				if probeErr == nil {
					break
				}
			}
			if probeErr == nil {
				consecutiveFails = 0
				backoff = 60 * time.Second
				continue
			}

			consecutiveFails++
			log.Printf("[bearer-watchdog] wwan0 probe failed (count=%d)", consecutiveFails)
			switch consecutiveFails {
			case 1:
				_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
				backoff = 60 * time.Second
			case 2:
				_, _ = ctrl.Runner.Run(ctx, "mmcli", "-m", "any", "--simple-disconnect")
				_, _ = ctrl.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
				backoff = 120 * time.Second
			default:
				_, _ = ctrl.Runner.Run(ctx, "systemctl", "restart", "ModemManager")
				if backoff < 600*time.Second {
					backoff *= 2
				}
			}
		}
	}()
}

// StartSMSArchiver polls ModemManager for new SMS every 15s (only when modem is enabled),
// persists them locally to /opt/mysticks/data/sms.json, optionally cleans old SIM slots,
// and forwards newly arrived incoming messages to configured Webhook (Bark / Telegram / JSON).
func StartSMSArchiver(ctx context.Context, coll *Collector, ctrl *Controller, cfgStore *ConfigStore, smsStore *SMSStore) {
	go func() {
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
			if coll == nil || smsStore == nil {
				continue
			}
			out, err := coll.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
			if err != nil || strings.Contains(out, "sim-missing") || strings.Contains(out, "state                             : failed") {
				continue
			}
			live := coll.collectSMS(ctx)
			if len(live) == 0 {
				continue
			}
			newly := smsStore.MergeLive(live)
			cfg := AgentConfig{}
			if cfgStore != nil {
				cfg = cfgStore.Get()
			}
			for _, msg := range newly {
				if cfg.WebhookURL != "" {
					_ = ForwardWebhook(ctx, cfg, msg)
				}
			}
			// Optional SIM slot cleanup to prevent 20-50 slot overflow once archived safely on disk
			if cfg.AutoCleanSIMSlots && len(live) >= 15 {
				for _, item := range live[:len(live)-5] {
					_, _ = ctrl.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-delete-sms="+item.ID)
				}
			}
		}
	}()
}

// IsAllowedLocalClient enforces strict private management access:
// allows loopback (ADB forward), live usb0 / wlan0 local subnets (including custom subnets such as 10.191.17.0/24),
// plus legacy defaults (10.42.0.0/24, 192.168.68.0/24, 192.168.69.0/24).
// Blocks any access coming from cellular wwan0 or external networks.
func IsAllowedLocalClient(remoteAddr string) bool {
	host := remoteAddr
	if h, _, err := net.SplitHostPort(remoteAddr); err == nil {
		host = h
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	if ip == nil {
		return false
	}
	if ip.IsLoopback() {
		return true
	}
	// Dynamically allow whatever IPv4 subnet is configured on local host-facing usb0 / wlan0
	for _, ifName := range []string{"usb0", "wlan0"} {
		iface, err := net.InterfaceByName(ifName)
		if err != nil {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			if ipNet, ok := a.(*net.IPNet); ok && ipNet.IP.To4() != nil && ipNet.Contains(ip) {
				return true
			}
		}
	}
	allowedCIDRs := []string{
		"10.42.0.0/24",
		"192.168.68.0/24",
		"192.168.69.0/24",
	}
	for _, cidr := range allowedCIDRs {
		_, network, err := net.ParseCIDR(cidr)
		if err == nil && network.Contains(ip) {
			return true
		}
	}
	return false
}

func localOnlyMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !IsAllowedLocalClient(r.RemoteAddr) {
			http.Error(w, "Forbidden: local management subnets only", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}
