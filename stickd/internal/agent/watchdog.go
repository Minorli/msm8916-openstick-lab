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
		for {
			state := ReadUDCState()
			if ClassifyPowerSource(state) == "power_bank" {
				consecutivePowerBank++
				if consecutivePowerBank >= 1 {
					ensureHotspotUp(ctx, ctrl)
				}
			} else {
				consecutivePowerBank = 0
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
}

// IsAllowedLocalClient enforces strict private management access:
// allows loopback (ADB forward), wlan0 hotspot subnet (10.42.0.0/24), and usb0 NCM subnet (192.168.68.0/24).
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
