package agent

import (
	"context"
	"encoding/hex"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"
)

// applyHotspotTxPower lowers 2.4 GHz AP transmit power from 20 dBm (100 mW) to 14 dBm (25 mW),
// cutting WCN3620 PA / PM8916 heat significantly while keeping full bars across a hotel room / desk.
func (c *Controller) applyHotspotTxPower(ctx context.Context) {
	_, _ = c.Runner.Run(ctx, "iw", "dev", "wlan0", "set", "txpower", "fixed", "1400")
}

func (c *Controller) SetHotspotEnabled(ctx context.Context, enabled bool) error {
	if enabled {
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "on")
		if st, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION", "dev", "status"); err == nil {
			for _, line := range nonEmptyLines(st) {
				if line == "wlan0:connected:WIFI" {
					c.applyHotspotTxPower(ctx)
					return nil
				}
			}
		}
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "dev", "disconnect", "wlan0")
		if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "WIFI"); err != nil {
			return fmt.Errorf("启动热点失败: %s", strings.TrimSpace(out))
		}
		c.applyHotspotTxPower(ctx)
		return nil
	}
	if _, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "dev", "disconnect", "wlan0"); err != nil {
		state, e := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE", "dev", "status")
		if e != nil || !(strings.Contains(state, "wlan0:disconnected") || strings.Contains(state, "wlan0:unavailable")) {
			return fmt.Errorf("无线连接未关闭")
		}
	}
	// Power down the Wi-Fi radio completely in USB-only mode so wcn36xx / wpa_supplicant stop scanning & heating.
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "off")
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
	args := []string{"-c", "no", "con", "modify", "WIFI", "802-11-wireless.ssid", ssid, "802-11-wireless-security.pmf", "1"}
	if channel >= 1 && channel <= 13 {
		args = append(args, "802-11-wireless.channel", strconv.Itoa(channel))
	}
	if password != "" {
		args = append(args, "wifi-sec.psk", password)
	}
	if out, err := c.Runner.Run(ctx, "nmcli", args...); err != nil {
		return fmt.Errorf("修改热点失败: %s", strings.TrimSpace(out))
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "on")
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "WIFI"); err != nil {
		return fmt.Errorf("重启热点失败: %s", strings.TrimSpace(out))
	}
	c.applyHotspotTxPower(ctx)
	return nil
}

func (c *Controller) ScanWiFi(ctx context.Context) ([]ScannedWiFi, error) {
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "on")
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
			c.applyHotspotTxPower(context.Background())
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
	ssid = strings.TrimSpace(ssid)
	if ssid == "" {
		return fmt.Errorf("SSID 不能为空")
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "radio", "wifi", "on")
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
		// Give Qualcomm wcn36xx time to tear down AP mode and enter managed STA mode before scanning.
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(1200 * time.Millisecond):
		}
	}

	// Refresh NetworkManager's STA BSS list so freshly exited AP radios don't fail with "No network with SSID found".
	found := false
	for attempt := 0; attempt < 3 && !found; attempt++ {
		if listOut, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "SSID", "dev", "wifi", "list", "ifname", "wlan0", "--rescan", "yes"); err == nil {
			for _, line := range nonEmptyLines(listOut) {
				if strings.TrimSpace(line) == ssid {
					found = true
					break
				}
			}
		}
		if !found && attempt < 2 {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(1500 * time.Millisecond):
			}
		}
	}

	// Build an explicit NetworkManager STA profile instead of `nmcli dev wifi connect`,
	// which fails on NM 1.52 with "802-11-wireless-security.key-mgmt: property is missing"
	// whenever a stale/incomplete profile or global wifi-sec drop-in exists.
	conName := ssid
	switch strings.ToLower(conName) {
	case "wifi", "usb", "modem":
		conName = "sta-" + ssid
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "delete", conName)

	addArgs := []string{"-c", "no", "con", "add", "type", "wifi", "ifname", "wlan0", "con-name", conName, "ssid", ssid, "autoconnect", "no"}
	if password != "" {
		addArgs = append(addArgs, "wifi-sec.key-mgmt", "wpa-psk", "wifi-sec.psk", password)
	}
	if out, err := c.Runner.Run(ctx, "nmcli", addArgs...); err != nil {
		if wasAP {
			_, _ = c.Runner.Run(context.Background(), "nmcli", "-c", "no", "con", "up", "WIFI")
			c.applyHotspotTxPower(context.Background())
		}
		return fmt.Errorf("创建 Wi-Fi 配置失败: %s", strings.TrimSpace(out))
	}

	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", conName); err != nil {
		_, _ = c.Runner.Run(context.Background(), "nmcli", "-c", "no", "con", "delete", conName)
		if wasAP {
			// Restore hotspot so the stick does not lose Wi-Fi access on failed STA attempts.
			_, _ = c.Runner.Run(context.Background(), "nmcli", "-c", "no", "con", "up", "WIFI")
			c.applyHotspotTxPower(context.Background())
		}
		msg := strings.TrimSpace(out)
		if !found {
			return fmt.Errorf("未扫到 2.4 GHz 热点「%s」（棒子仅支持 2.4 GHz，请确认路由器开启了 2.4 GHz 频段且密码正确）", ssid)
		}
		if strings.Contains(msg, "Secrets were required") || strings.Contains(msg, "no-secrets") || strings.Contains(msg, "Passwords or encryption keys") {
			return fmt.Errorf("Wi-Fi 密码错误或路由器拒绝了 4 次握手（请核对「%s」的密码及路由器是否为 WPA2 兼容模式）", ssid)
		}
		return fmt.Errorf("连接 Wi-Fi 失败: %s", msg)
	}
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", conName, "connection.autoconnect", "yes")
	return nil
}
