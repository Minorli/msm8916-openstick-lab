package agent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/minorli/msm8916-openstick-lab/stickd/internal/socks5"
)

type Controller struct {
	Runner           CommandRunner
	Socks            *socks5.Server
	ops              sync.Mutex
	policyMu         sync.Mutex
	Config           *ConfigStore
	timeline         Timeline
	trial            TrialManager
	AirplaneMode     bool
	UserDisabledData bool
}

func NewController(r CommandRunner, s *socks5.Server) *Controller {
	if r == nil {
		r = OSRunner{}
	}
	return &Controller{Runner: r, Socks: s}
}

func (c *Controller) SetHotspotEnabled(ctx context.Context, enabled bool) error {
	if enabled {
		if st, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION", "dev", "status"); err == nil {
			for _, line := range nonEmptyLines(st) {
				if line == "wlan0:connected:WIFI" {
					return nil
				}
			}
		}
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "dev", "disconnect", "wlan0")
		if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "WIFI"); err != nil {
			return fmt.Errorf("启动热点失败: %s", strings.TrimSpace(out))
		}
		return nil
	}
	if _, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "dev", "disconnect", "wlan0"); err != nil {
		state, e := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE", "dev", "status")
		if e != nil || !(strings.Contains(state, "wlan0:disconnected") || strings.Contains(state, "wlan0:unavailable")) {
			return fmt.Errorf("无线连接未关闭")
		}
	}
	return nil
}

// ValidateHotspot rejects settings NetworkManager would refuse or silently drop.
// An empty password keeps the current one.
func ValidateHotspot(ssid, password string) error {
	if strings.TrimSpace(ssid) == "" || len(ssid) > 32 {
		return fmt.Errorf("SSID 需为 1~32 字节")
	}
	if password == "" {
		return nil
	}
	if len(password) == 64 {
		if _, err := hex.DecodeString(password); err == nil {
			return nil
		}
	}
	if len(password) < 8 || len(password) > 63 {
		return fmt.Errorf("热点密码需为 8~63 位")
	}
	for _, r := range password {
		if r < 0x20 || r > 0x7e {
			return fmt.Errorf("热点密码仅支持英文字母、数字和常见符号")
		}
	}
	return nil
}

func (c *Controller) UpdateHotspot(ctx context.Context, ssid, password string, channel int) error {
	if err := ValidateHotspot(ssid, password); err != nil {
		return err
	}
	args := []string{"-c", "no", "con", "modify", "WIFI", "802-11-wireless.ssid", ssid}
	if channel >= 1 && channel <= 13 {
		args = append(args, "802-11-wireless.channel", strconv.Itoa(channel))
	}
	if password != "" {
		args = append(args, "wifi-sec.psk", password)
	}
	if out, err := c.Runner.Run(ctx, "nmcli", args...); err != nil {
		return fmt.Errorf("修改热点失败: %s", strings.TrimSpace(out))
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "WIFI"); err != nil {
		return fmt.Errorf("重启热点失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) ScanWiFi(ctx context.Context) ([]ScannedWiFi, error) {
	wasAP := false
	if st, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION", "dev", "status"); err == nil {
		for _, line := range nonEmptyLines(st) {
			if line == "wlan0:connected:WIFI" {
				wasAP = true
			}
		}
	}
	if wasAP {
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "WIFI")
		time.Sleep(800 * time.Millisecond)
		defer func() {
			_, _ = c.Runner.Run(context.Background(), "nmcli", "-c", "no", "con", "up", "WIFI")
		}()
	}

	raw, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "IN-USE,SIGNAL,CHAN,SECURITY,SSID", "dev", "wifi", "list", "--rescan", "yes")
	if err != nil {
		return nil, fmt.Errorf("Wi-Fi 扫描失败: %s", strings.TrimSpace(raw))
	}

	return ParseScannedWiFi(raw), nil
}

func ParseScannedWiFi(raw string) []ScannedWiFi {
	var nets []ScannedWiFi
	seen := map[string]bool{}
	for _, line := range nonEmptyLines(raw) {
		parts := SplitNMCLITerse(line, 5)
		if len(parts) != 5 {
			continue
		}
		sig, err1 := strconv.Atoi(strings.TrimSpace(parts[1]))
		ch, err2 := strconv.Atoi(strings.TrimSpace(parts[2]))
		if err1 != nil || err2 != nil {
			continue
		}
		ssid := strings.TrimSpace(parts[4])
		if ssid == "" || ssid == "--" || seen[ssid] {
			continue
		}
		seen[ssid] = true
		sec := strings.TrimSpace(parts[3])
		if sec == "" {
			sec = "开放"
		}
		nets = append(nets, ScannedWiFi{
			SSID:     ssid,
			Signal:   sig,
			Channel:  ch,
			Security: sec,
			InUse:    strings.TrimSpace(parts[0]) == "*",
		})
	}
	sort.Slice(nets, func(i, j int) bool { return nets[i].Signal > nets[j].Signal })
	return nets
}

func (c *Controller) ConnectWiFiSTA(ctx context.Context, ssid, password string) error {
	if strings.TrimSpace(ssid) == "" {
		return fmt.Errorf("SSID 不能为空")
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "WIFI")
	args := []string{"-c", "no", "dev", "wifi", "connect", ssid, "ifname", "wlan0"}
	if password != "" {
		args = append(args, "password", password)
	}
	if out, err := c.Runner.Run(ctx, "nmcli", args...); err != nil {
		return fmt.Errorf("连接 Wi-Fi 失败: %s", strings.TrimSpace(out))
	}
	return nil
}

// DetectUSBGatewayIP returns the stick's configured usb0 IPv4 gateway address
// (checking NetworkManager's `usb` profile first so pending IP changes apply immediately,
// then live `usb0` interface, falling back to 192.168.68.1).
func (c *Controller) DetectUSBGatewayIP(ctx context.Context) string {
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "ipv4.addresses", "con", "show", "usb"); err == nil {
		for _, line := range nonEmptyLines(out) {
			parts := SplitNMCLITerse(line, 2)
			if len(parts) == 2 && parts[0] == "ipv4.addresses" {
				raw := strings.TrimSpace(strings.SplitN(parts[1], ",", 2)[0])
				ipStr := strings.TrimSpace(strings.SplitN(raw, "/", 2)[0])
				if ip := net.ParseIP(ipStr); ip != nil && ip.To4() != nil {
					return ip.String()
				}
			}
		}
	}
	if iface, err := net.InterfaceByName("usb0"); err == nil {
		if addrs, err := iface.Addrs(); err == nil {
			for _, a := range addrs {
				if ipNet, ok := a.(*net.IPNet); ok && ipNet.IP.To4() != nil {
					return ipNet.IP.String()
				}
			}
		}
	}
	return "192.168.68.1"
}

func (c *Controller) ApplyHomeRoutes(ctx context.Context, subnets []string, mode, homeDNS string, domains []string) error {
	if err := validateRoutes(subnets, mode, homeDNS, domains); err != nil {
		return err
	}
	gw := c.DetectUSBGatewayIP(ctx)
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
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "usb")
	_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "down")
	time.Sleep(800 * time.Millisecond)
	_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "up")
	time.Sleep(300 * time.Millisecond)
	_, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb")
	return err
}

func (c *Controller) SwitchSIMSlot(ctx context.Context, slot int) error {
	sel := "1"
	sel2 := "0"
	if slot == 2 {
		sel = "0"
		sel2 = "1"
	}
	if _, err := os.Stat("/sys/class/leds/sim:sel/brightness"); err != nil {
		return fmt.Errorf("当前板型未暴露 sim:sel GPIO")
	}
	// The card may already be off; a failed power-off is not fatal.
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-off=1")
	var errs []error
	for _, gpio := range []struct{ name, value string }{{"sim:en", "0"}, {"sim:sel", sel}, {"sim:en2", "0"}, {"sim:sel2", sel2}} {
		path := "/sys/class/leds/" + gpio.name + "/brightness"
		if _, err := os.Stat(path); err != nil {
			continue
		}
		if err := os.WriteFile(path, []byte(gpio.value+"\n"), 0o644); err != nil {
			errs = append(errs, fmt.Errorf("写入 %s 失败", gpio.name))
		}
	}
	time.Sleep(300 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-on=1"); err != nil {
		errs = append(errs, fmt.Errorf("SIM 上电失败: %s", strings.TrimSpace(out)))
	}
	time.Sleep(1200 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "systemctl", "restart", "ModemManager"); err != nil {
		errs = append(errs, fmt.Errorf("重启 ModemManager 失败: %s", strings.TrimSpace(out)))
	}
	return errors.Join(errs...)
}

func (c *Controller) SwitchUSBProtocol(ctx context.Context, mode string) error {
	var funcDir, devClass, devSubClass, devProto, pid string
	switch mode {
	case "CDC NCM":
		funcDir, devClass, devSubClass, devProto, pid = "ncm.usb0", "0xef", "0x02", "0x01", "0xd002"
	case "CDC ECM":
		funcDir, devClass, devSubClass, devProto, pid = "ecm.usb0", "0xef", "0x02", "0x01", "0xd003"
	case "RNDIS":
		funcDir, devClass, devSubClass, devProto, pid = "rndis.rndis.1", "0x00", "0x00", "0x00", "0xd001"
	case "仅 ADB 调试":
		return fmt.Errorf("当前硬件不支持安全切换仅 ADB")
	default:
		return fmt.Errorf("不支持的 USB 协议: %s", mode)
	}

	// Ensure safe split-mode Option 121 exists before NCM/ECM comes up so Mac Wi-Fi is never stolen.
	if mode == "CDC NCM" || mode == "CDC ECM" {
		if _, err := os.Stat(Option121ConfPath); os.IsNotExist(err) {
			if err := writeAtomic(Option121ConfPath, []byte(BuildOption121Config(nil, "split")), 0o644); err != nil {
				return err
			}
		}
	}

	hostName, _ := os.Hostname()
	devMAC, hostMAC := USBMACs(ExtractLabel(hostName), boardID())
	osDescUse := "0"
	if mode == "RNDIS" {
		osDescUse = "1"
	}

	createNet := "# ADB only"
	if funcDir != "" {
		createNet = fmt.Sprintf(`mkdir -p "$G/functions/%s"
echo "%s" > "$G/functions/%s/dev_addr" || true
echo "%s" > "$G/functions/%s/host_addr" || true
ln -s "$G/functions/%s" "$G/configs/c1.1/%s"`, funcDir, devMAC, funcDir, hostMAC, funcDir, funcDir, funcDir)
	}

	upUSB := "# no usb0 in ADB-only mode"
	if funcDir != "" {
		upUSB = "sleep 1.5\nnmcli -c no con up usb || true"
	}

	script := fmt.Sprintf(`#!/bin/sh
set -u
exec >/run/mysticks/usb-switch.log 2>&1
G=/sys/kernel/config/usb_gadget/g1
UDC=$(ls /sys/class/udc | head -n 1)
sleep 0.5
echo "" > "$G/UDC" || true
pkill -x adbd || true
sleep 0.5
for l in "$G/configs/c1.1"/*; do
    [ -L "$l" ] || continue
    target=$(basename "$(readlink "$l")")
    case "$target" in
        ffs.*) ;;
        *) rm -f "$l" ;;
    esac
done
for d in "$G/functions"/rndis.* "$G/functions"/ecm.* "$G/functions"/ncm.*; do
    [ -d "$d" ] && rmdir "$d" || true
done
echo %s > "$G/os_desc/use" 2>/dev/null || true
echo %s > "$G/bDeviceClass" || true
echo %s > "$G/bDeviceSubClass" || true
echo %s > "$G/bDeviceProtocol" || true
echo %s > "$G/idProduct" || true
%s
umount /dev/usb-ffs/adb || true
mkdir -p /dev/usb-ffs/adb
mount -t functionfs adb /dev/usb-ffs/adb
adbd -D &
i=0
while [ ! -e /dev/usb-ffs/adb/ep1 ] && [ "$i" -lt 30 ]; do
    sleep 0.2
    i=$((i + 1))
done
if ! echo "$UDC" > "$G/UDC"; then
    pkill -x adbd || true
    umount /dev/usb-ffs/adb || true
    /usr/sbin/linux-usb-gadget setup || true
fi
%s
`, osDescUse, devClass, devSubClass, devProto, pid, createNet, upUSB)

	// A root-owned directory, not shared /tmp: systemd runs this file as root.
	if err := writeAtomic(usbSwitchScript, []byte(script), 0o700); err != nil {
		return err
	}
	_, _ = c.Runner.Run(ctx, "systemctl", "reset-failed", "mysticks-usb-switch")
	_, err := c.Runner.Run(ctx, "systemd-run", "-p", "KillMode=none", "--unit=mysticks-usb-switch", "--collect", usbSwitchScript)
	return err
}

const usbSwitchScript = "/run/mysticks/usb-switch.sh"

// USBMACs gives each stick its own locally administered MAC pair so macOS never
// sees two gadgets with the same address. 1917 and 1679 keep their published
// addresses; other boards derive theirs from the eMMC board digest.
func USBMACs(label, board string) (dev, host string) {
	switch label {
	case "1917":
		return "02:19:17:00:19:17", "02:19:17:00:19:18"
	case "1679":
		return "02:19:17:00:16:79", "02:19:17:00:16:7a"
	}
	b, err := hex.DecodeString(board)
	if err != nil || len(b) < 3 {
		sum := sha256.Sum256([]byte("usb-mac|" + label))
		b = sum[:]
	}
	return fmt.Sprintf("02:19:18:%02x:%02x:%02x", b[0], b[1], b[2]&0xfe),
		fmt.Sprintf("02:19:18:%02x:%02x:%02x", b[0], b[1], b[2]|0x01)
}

func (c *Controller) SetAPN(ctx context.Context, apn string) error {
	trimmed := strings.TrimSpace(apn)
	if strings.EqualFold(trimmed, "auto") || trimmed == "自动" {
		trimmed = ""
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "gsm.apn", trimmed); err != nil {
		return fmt.Errorf("设置 APN 失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) SetAirplane(ctx context.Context, enabled bool) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if err := c.changePolicy(func(p *AgentConfig) { p.AirplaneMode = enabled }); err != nil {
		return err
	}
	return c.applyAirplane(ctx, enabled)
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
func (c *Controller) applyAirplane(ctx context.Context, on bool) error {
	state := "on"
	if on {
		state = "off"
	}
	if _, err := c.Runner.Run(ctx, "nmcli", "radio", "wwan", state); err != nil {
		return fmt.Errorf("设置蜂窝射频失败")
	}
	if on {
		return nil
	}
	_, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--enable")
	return err
}

// SetRadioPolicy locks cellular access mode (e.g. "4g" vs "2g|3g|4g") and/or LTE bands (e.g. ["eutran-1","eutran-3"]).
func (c *Controller) SetRadioPolicy(ctx context.Context, allowedMode string, bands []string) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	mode := strings.TrimSpace(allowedMode)
	if mode != "" {
		args := []string{"-m", "any", "--set-allowed-modes=" + mode}
		if strings.Contains(mode, "|") && strings.Contains(mode, "4g") {
			args = append(args, "--set-preferred-mode=4g")
		}
		if out, err := c.Runner.Run(ctx, "mmcli", args...); err != nil {
			return fmt.Errorf("设置网络制式失败: %s", strings.TrimSpace(out))
		}
	}
	if len(bands) > 0 {
		var cleaned []string
		for _, b := range bands {
			b = strings.TrimSpace(strings.ToLower(b))
			if b == "all" {
				b = "any"
			} else if strings.HasPrefix(b, "b") && len(b) >= 2 {
				b = "eutran-" + strings.TrimPrefix(b, "b")
			}
			if b != "" {
				cleaned = append(cleaned, b)
			}
		}
		if len(cleaned) > 0 {
			if out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--set-current-bands="+strings.Join(cleaned, "|")); err != nil {
				return fmt.Errorf("锁频段失败: %s", strings.TrimSpace(out))
			}
		}
	}
	if (mode != "" || len(bands) > 0) && !c.policy().UserDisabledData {
		time.Sleep(1500 * time.Millisecond)
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
	}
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

// SoftResetModem wakes a stuck baseband/SIM session via QMI and restarts ModemManager.
func (c *Controller) SoftResetModem(ctx context.Context) error {
	if c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-set-operating-mode=online")
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-off=1")
	time.Sleep(500 * time.Millisecond)
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-on=1")
	time.Sleep(2500 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "systemctl", "restart", "ModemManager"); err != nil {
		return fmt.Errorf("重启 ModemManager 失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) ensureUSBUp(ctx context.Context) error {
	return c.activateUSB(ctx, false)
}

// A disconnected usb0 may have been administratively disabled. An active
// connection still needs reactivation after changing DHCP or DNS files.
func (c *Controller) activateUSB(ctx context.Context, reload bool) error {
	if !c.usbActive(ctx) {
		if _, err := c.Runner.Run(ctx, "ip", "link", "set", "usb0", "up"); err != nil {
			return fmt.Errorf("无法启用 usb0: %w", err)
		}
		select {
		case <-time.After(300 * time.Millisecond):
		case <-ctx.Done():
			return ctx.Err()
		}
	} else if !reload {
		return nil
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb"); err != nil {
		return fmt.Errorf("启用 USB 网卡失败: %s", strings.TrimSpace(out))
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

// SetCellularData connects or disconnects the cellular data bearer without disabling SMS/voice radio.
func (c *Controller) SetCellularData(ctx context.Context, enabled bool) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if enabled && c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	if err := c.changePolicy(func(p *AgentConfig) { p.UserDisabledData = !enabled }); err != nil {
		return err
	}
	return c.applyData(ctx, enabled)
}
func (c *Controller) applyData(ctx context.Context, enabled bool) error {
	auto, action := "no", "down"
	if enabled {
		auto, action = "yes", "up"
	}
	_, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "connection.autoconnect", auto)
	if err != nil && enabled {
		return fmt.Errorf("无法启用自动连接")
	}
	_, actErr := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", action, "modem")
	if err != nil {
		return fmt.Errorf("无法保存自动连接策略")
	}
	if actErr != nil {
		if !enabled {
			if out, e := c.Runner.Run(ctx, "nmcli", "-t", "-f", "NAME", "con", "show", "--active"); e == nil && !strings.Contains("\n"+out+"\n", "\nmodem\n") {
				return nil
			}
		}
		return fmt.Errorf("蜂窝连接状态变更失败，等待复查")
	}
	return nil
}

// SetDataRoaming toggles NetworkManager gsm.home-only to allow or block cellular data roaming.
func (c *Controller) SetDataRoaming(ctx context.Context, allowRoaming bool) error {
	homeOnly := "yes"
	if allowRoaming {
		homeOnly = "no"
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "gsm.home-only", homeOnly); err != nil {
		return fmt.Errorf("修改漫游设置失败: %s", strings.TrimSpace(out))
	}
	return c.changePolicy(func(p *AgentConfig) { p.Roaming = &allowRoaming })
}

// RebootStick schedules a clean reboot 1 second later so HTTP response returns cleanly first.
func (c *Controller) RebootStick(ctx context.Context) error {
	_, err := c.Runner.Run(ctx, "systemd-run", "--unit=mysticks-reboot", "--collect", "/bin/sh", "-c", "sleep 1 && systemctl reboot")
	return err
}

var phoneNumberRule = regexp.MustCompile(`^\+?[0-9]{3,20}$`)

// NormalizePhoneNumber drops common separators and accepts only digits with an
// optional leading plus sign.
func NormalizePhoneNumber(number string) (string, error) {
	clean := strings.Map(func(r rune) rune {
		switch r {
		case ' ', '-', '(', ')', '.':
			return -1
		}
		return r
	}, strings.TrimSpace(number))
	if !phoneNumberRule.MatchString(clean) {
		return "", fmt.Errorf("号码格式无效，仅支持数字和开头的 +")
	}
	return clean, nil
}

// smsProperties quotes the text for ModemManager's key-value parser, which
// accepts either quote character but has no escapes. The text is never altered.
func smsProperties(number, text string) (string, error) {
	quote := "'"
	if strings.Contains(text, "'") {
		if strings.Contains(text, `"`) {
			return "", fmt.Errorf("短信不能同时包含单引号和双引号，请删去其中一种")
		}
		quote = `"`
	}
	return "text=" + quote + text + quote + ",number='" + number + "'", nil
}

// SendSMS returns a definite error when nothing could have been sent, so the
// caller may safely retry. Errors after the send command are left uncertain.
func (c *Controller) SendSMS(ctx context.Context, number, text string) (string, error) {
	cleanNum, err := NormalizePhoneNumber(number)
	if err != nil {
		return "", definite(err)
	}
	cleanText := strings.TrimSpace(text)
	if cleanText == "" || utf8.RuneCountInString(cleanText) > 1000 {
		return "", definite(fmt.Errorf("短信内容需为 1~1000 字"))
	}
	props, err := smsProperties(cleanNum, cleanText)
	if err != nil {
		return "", definite(err)
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-create-sms="+props)
	if err != nil {
		return "", definite(fmt.Errorf("创建短信失败: %s", strings.TrimSpace(out)))
	}
	m := smsIDRegex.FindStringSubmatch(out)
	if len(m) < 2 {
		return "", definite(fmt.Errorf("无法解析短信 ID: %s", strings.TrimSpace(out)))
	}
	if out2, err := c.Runner.Run(ctx, "mmcli", "-s", m[1], "--send"); err != nil {
		return "", fmt.Errorf("发送短信失败: %s", strings.TrimSpace(out2))
	}
	return m[1], nil
}

func (c *Controller) DeleteModemSMS(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		return nil
	}
	_, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-delete-sms="+id)
	return err
}

func (c *Controller) DialCall(ctx context.Context, number string) (string, error) {
	var b strings.Builder
	for _, r := range number {
		if (r >= '0' && r <= '9') || r == '+' || r == '*' || r == '#' {
			b.WriteRune(r)
		}
	}
	safeNum := b.String()
	if safeNum == "" {
		return "", definite(fmt.Errorf("无效号码"))
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-create-call=number="+safeNum)
	if err != nil {
		return "", definite(fmt.Errorf("创建呼叫失败: %s", strings.TrimSpace(out)))
	}
	m := callIDRegex.FindStringSubmatch(out)
	if len(m) < 2 {
		return "", definite(fmt.Errorf("无法解析呼叫 ID: %s", strings.TrimSpace(out)))
	}
	if out2, err := c.Runner.Run(ctx, "mmcli", "-o", m[1], "--start"); err != nil {
		return "", fmt.Errorf("发起呼叫失败: %s", strings.TrimSpace(out2))
	}
	return m[1], nil
}

func (c *Controller) AcceptCall(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		return fmt.Errorf("缺少呼叫 ID")
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--accept")
	if err != nil {
		return fmt.Errorf("接听失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) HangupCall(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-hangup-all")
		if err != nil {
			return fmt.Errorf("挂断失败: %s", strings.TrimSpace(out))
		}
		return nil
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--hangup")
	if err != nil {
		return fmt.Errorf("挂断失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) SendDTMF(ctx context.Context, id, dtmf string) error {
	id = strings.TrimSpace(id)
	dtmf = strings.TrimSpace(dtmf)
	if id == "" || dtmf == "" {
		return fmt.Errorf("缺少呼叫 ID 或按键")
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--send-dtmf="+dtmf)
	if err != nil {
		return fmt.Errorf("发送按键音失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) ClearTerminatedCalls(ctx context.Context) error {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-list-calls")
	if err != nil {
		return nil
	}
	for _, line := range nonEmptyLines(out) {
		if strings.Contains(line, "(terminated)") {
			if m := callIDRegex.FindStringSubmatch(line); len(m) >= 2 {
				_, _ = c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-delete-call="+m[1])
			}
		}
	}
	return nil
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
