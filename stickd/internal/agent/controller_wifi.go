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
