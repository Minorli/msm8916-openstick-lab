package agent

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/minorli/msm8916-openstick-lab/stickd/internal/socks5"
)

type smartHealTracker struct {
	mu         sync.Mutex
	count      int
	lastAt     int64
	lastReason string
	dayKey     string
	dayCount   int
}

func (h *smartHealTracker) allowDeepHeal(now time.Time) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	key := now.Format("2006-01-02")
	if h.dayKey != key {
		h.dayKey = key
		h.dayCount = 0
	}
	return h.dayCount < 3
}

func (h *smartHealTracker) record(reason string, deep bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := time.Now()
	key := now.Format("2006-01-02")
	if h.dayKey != key {
		h.dayKey = key
		h.dayCount = 0
	}
	h.count++
	if deep {
		h.dayCount++
	}
	h.lastAt = now.Unix()
	h.lastReason = reason
}

func (h *smartHealTracker) stats() (count int, lastAt int64, lastReason string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.count, h.lastAt, h.lastReason
}

type Controller struct {
	Runner           CommandRunner
	Socks            *socks5.Server
	ops              sync.Mutex
	policyMu         sync.Mutex
	Config           *ConfigStore
	timeline         Timeline
	trial            TrialManager
	jiggler          hidJiggler
	labCfg           labConfigStore
	smsCmd           smsCommandManager
	smartHeal        smartHealTracker
	AirplaneMode     bool
	UserDisabledData bool
}

func NewController(r CommandRunner, s *socks5.Server) *Controller {
	if r == nil {
		r = OSRunner{}
	}
	return &Controller{Runner: r, Socks: s}
}

func (c *Controller) ApplyHomeRoutes(ctx context.Context, subnets []string, mode, homeDNS string, domains []string) error {
	if err := validateRoutes(subnets, mode, homeDNS, domains); err != nil {
		return err
	}
	prevRaw, _ := os.ReadFile(Option121ConfPath)
	_, prevMode := ParseOption121Config(string(prevRaw))

	gw := c.DetectUSBGatewayIP(ctx)
	// Clean up legacy v0.x/pre-rename Option 121 drop-in that suppressed DHCP gateway/DNS globally.
	_ = os.Remove("/etc/NetworkManager/dnsmasq-shared.d/mysticks-option121.conf")
	content := BuildOption121AndDNSConfigWithGateway(subnets, mode, homeDNS, domains, gw)
	if content == "" {
		if err := os.Remove(Option121ConfPath); err != nil && !os.IsNotExist(err) {
			return err
		}
	} else {
		if err := os.MkdirAll(filepath.Dir(Option121ConfPath), 0o755); err != nil {
			return err
		}
		if err := writeAtomic(Option121ConfPath, []byte(content), 0o644); err != nil {
			return err
		}
	}
	c.EnsureMSSClamping(ctx)
	if !c.usbActive(ctx) {
		return nil
	}
	// When switching between Full 4G and Split on macOS with TUN proxies (e.g. Clash Verge / mihomo),
	// merely bouncing `ip link set usb0 down/up` keeps the USB NIC attached so mihomo's
	// auto-detect-interface can stay stuck on the previous interface in EITHER direction
	// (full -> split stuck on en8, or split -> full stuck on dead en0).
	// A brief 2s software UDC detach/rebind cleanly removes and re-enumerates the USB NIC
	// (with functionfs + adbd properly restarted), forcing macOS & Clash TUN to rebind cleanly.
	if (prevMode == "full" && mode == "split") || (prevMode == "split" && mode == "full") {
		if _, err := os.Stat("/sys/kernel/config/usb_gadget/g1/UDC"); err == nil {
			return c.SoftReplugUSB(ctx)
		}
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "usb")
	_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "down")
	time.Sleep(800 * time.Millisecond)
	_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "up")
	time.Sleep(300 * time.Millisecond)
	_, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb")
	return err
}

func (c *Controller) policy() AgentConfig {
	if c.Config != nil {
		return c.Config.Get()
	}
	return AgentConfig{AirplaneMode: c.AirplaneMode, UserDisabledData: c.UserDisabledData}
}

func (c *Controller) changePolicy(f func(*AgentConfig)) error {
	if c.Config != nil {
		return c.Config.Update(f)
	}
	p := c.policy()
	f(&p)
	c.AirplaneMode = p.AirplaneMode
	c.UserDisabledData = p.UserDisabledData
	return nil
}

// defaultLEDTrigger resolves the hardware's factory devicetree trigger (so unmuting restores natural blinking).
func defaultLEDTrigger(name string) string {
	dtMap := map[string]string{
		"blue:wan":   "/sys/firmware/devicetree/base/leds/led-b/linux,default-trigger",
		"green:wlan": "/sys/firmware/devicetree/base/leds/led-g/linux,default-trigger",
		"red:power":  "/sys/firmware/devicetree/base/leds/led-r/linux,default-trigger",
	}
	fallback := map[string]string{
		"blue:wan":   "phy0tx",
		"green:wlan": "heartbeat",
		"red:power":  "mmc0",
	}
	if p, ok := dtMap[name]; ok {
		if raw, err := os.ReadFile(p); err == nil {
			trig := strings.TrimSpace(strings.ReplaceAll(string(raw), "\x00", ""))
			if trig != "" {
				return trig
			}
		}
	}
	if fb, ok := fallback[name]; ok {
		return fb
	}
	return "heartbeat"
}

// SetLEDsMuted turns off all onboard status LEDs for distraction-free night use, or restores factory triggers.
func (c *Controller) SetLEDsMuted(muted bool) error {
	leds := []string{"blue:wan", "green:wlan", "red:power"}
	for _, name := range leds {
		base := "/sys/class/leds/" + name
		if _, err := os.Stat(base + "/brightness"); err != nil {
			continue
		}
		if muted {
			_ = os.WriteFile(base+"/trigger", []byte("none\n"), 0o644)
			_ = os.WriteFile(base+"/brightness", []byte("0\n"), 0o644)
		} else {
			_ = os.WriteFile(base+"/trigger", []byte(defaultLEDTrigger(name)+"\n"), 0o644)
		}
	}
	return nil
}

// SetWorkMode cleanly switches between "usb_direct" (USB NCM only, Wi-Fi off),
// "wifi_hotspot" (Wi-Fi AP on, usb0 network down — keeps ADB alive without USB re-enumeration!),
// and "hybrid" (USB NCM + Wi-Fi AP both active).
func (c *Controller) SetWorkMode(ctx context.Context, mode string) error {
	switch strings.ToLower(strings.TrimSpace(mode)) {
	case "usb_direct":
		if err := c.ensureUSBUp(ctx); err != nil {
			return err
		}
		return c.SetHotspotEnabled(ctx, false)
	case "wifi_hotspot":
		if err := c.SetHotspotEnabled(ctx, true); err != nil {
			return err
		}
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "usb")
		_, err := c.Runner.Run(ctx, "ip", "link", "set", "usb0", "down")
		return err
	case "hybrid":
		if err := c.SetHotspotEnabled(ctx, true); err != nil {
			return err
		}
		return c.ensureUSBUp(ctx)
	default:
		return fmt.Errorf("不支持的工作模式: %s", mode)
	}
}

// RebootStick schedules a clean reboot 1 second later so HTTP response returns cleanly first.
func (c *Controller) RebootStick(ctx context.Context) error {
	_, err := c.Runner.Run(ctx, "systemd-run", "--unit=mysticks-reboot", "--collect", "/bin/sh", "-c", "sleep 1 && systemctl reboot")
	return err
}

func (c *Controller) SetSOCKS5(enabled bool) error {
	if c.Socks == nil {
		return fmt.Errorf("SOCKS5 服务未初始化")
	}
	if enabled {
		return c.Socks.Start()
	}
	return c.Socks.Stop()
}

func (c *Controller) RunDiagnostic(ctx context.Context, preset string) (string, error) {
	switch preset {
	case "gadget":
		return c.Runner.Run(ctx, "sh", "-c", "ls -la /sys/kernel/config/usb_gadget/g1/configs/c1.1/; echo '--- UDC ---'; cat /sys/kernel/config/usb_gadget/g1/UDC")
	case "modem":
		return c.Runner.Run(ctx, "sh", "-c", "LC_ALL=C.UTF-8 mmcli -m any -K | head -n 55")
	case "qmi_services":
		return c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--get-service-version-info")
	case "qmi_routes":
		return c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--wms-get-routes")
	case "qmi_voice":
		return c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--voice-get-config")
	case "routes":
		return c.Runner.Run(ctx, "sh", "-c", "ip -br addr; echo '--- Routes ---'; ip route; echo '--- Option 121 ---'; cat "+Option121ConfPath+" 2>/dev/null || echo '(未配置)'")
	default:
		return "", fmt.Errorf("未知诊断项: %s", preset)
	}
}
