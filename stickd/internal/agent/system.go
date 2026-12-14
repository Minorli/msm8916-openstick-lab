package agent

import (
	"context"
	"encoding/binary"
	"fmt"
	"math"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	JournaldDropInPath = "/etc/systemd/journald.conf.d/mysticks-volatile.conf"
	WireGuardConfPath  = "/opt/mysticks/wg/home.conf"
)

// SyncSystemTime updates Linux system clock from a trusted UTC Unix timestamp
// if local clock drift exceeds 5 seconds (or force == true).
func (c *Controller) SyncSystemTime(ctx context.Context, unixSec int64, force bool) (int64, bool, error) {
	if unixSec < 1700000000 { // Sanity bound (>= 2023-11)
		return 0, false, fmt.Errorf("无效的 Unix 时间戳: %d", unixSec)
	}
	now := time.Now().Unix()
	drift := unixSec - now
	if !force && math.Abs(float64(drift)) <= 5 {
		return drift, false, nil
	}
	if out, err := c.Runner.Run(ctx, "date", "-u", "-s", fmt.Sprintf("@%d", unixSec)); err != nil {
		return drift, false, fmt.Errorf("对时失败: %s", strings.TrimSpace(out))
	}
	return drift, true, nil
}

// QuerySNTP performs a minimal RFC 4330 SNTP query directly to an IPv4 NTP server
// (zero DNS dependency, works before VPN/DNS is up on power-bank boot).
func QuerySNTP(serverAddr string, timeout time.Duration) (time.Time, error) {
	conn, err := net.DialTimeout("udp4", serverAddr, timeout)
	if err != nil {
		return time.Time{}, err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(timeout))

	req := make([]byte, 48)
	req[0] = 0x1B // LI=0, VN=3, Mode=3 (client)
	if _, err := conn.Write(req); err != nil {
		return time.Time{}, err
	}
	resp := make([]byte, 48)
	if _, err := conn.Read(resp); err != nil {
		return time.Time{}, err
	}
	const ntpEpochOffset = 2208988800
	secs := binary.BigEndian.Uint32(resp[40:44])
	if secs <= ntpEpochOffset {
		return time.Time{}, fmt.Errorf("invalid NTP timestamp")
	}
	return time.Unix(int64(secs)-ntpEpochOffset, 0).UTC(), nil
}

// BootstrapSNTP tries well-known public NTP IPs (no DNS needed) when local clock is clearly unsynced.
func (c *Controller) BootstrapSNTP(ctx context.Context) bool {
	servers := []string{"203.107.6.88:123", "119.28.183.184:123", "162.159.200.1:123"}
	for _, srv := range servers {
		t, err := QuerySNTP(srv, 2*time.Second)
		if err == nil {
			_, _, err2 := c.SyncSystemTime(ctx, t.Unix(), false)
			return err2 == nil
		}
	}
	return false
}

// SetFlashGuard configures systemd-journald to write exclusively to RAM (Storage=volatile)
// to protect low-end eMMC flash from 24x7 logging wear.
func (c *Controller) SetFlashGuard(ctx context.Context, enabled bool) error {
	if enabled {
		if err := os.MkdirAll(filepath.Dir(JournaldDropInPath), 0o755); err != nil {
			return err
		}
		conf := "# Managed by stickd: keep journald strictly in RAM to reduce eMMC wear\n[Journal]\nStorage=volatile\nRuntimeMaxUse=16M\n"
		if err := os.WriteFile(JournaldDropInPath, []byte(conf), 0o644); err != nil {
			return err
		}
	} else {
		_ = os.Remove(JournaldDropInPath)
	}
	_, err := c.Runner.Run(ctx, "systemctl", "restart", "systemd-journald")
	return err
}

func IsFlashGuardEnabled() bool {
	data, err := os.ReadFile(JournaldDropInPath)
	if err != nil {
		return false
	}
	return strings.Contains(string(data), "Storage=volatile")
}

// EnsureMSSClamping idempotently installs iptables TCP MSS clamping in the FORWARD chain
// to prevent LTE + WireGuard PMTU blackholes (ping/SSH works, large HTTPS/git hangs).
func (c *Controller) EnsureMSSClamping(ctx context.Context) bool {
	checkArgs := []string{"-t", "mangle", "-C", "FORWARD", "-p", "tcp", "--tcp-flags", "SYN,RST", "SYN", "-j", "TCPMSS", "--clamp-mss-to-pmtu"}
	if _, err := c.Runner.Run(ctx, "iptables", checkArgs...); err == nil {
		return true
	}
	addArgs := []string{"-t", "mangle", "-A", "FORWARD", "-p", "tcp", "--tcp-flags", "SYN,RST", "SYN", "-j", "TCPMSS", "--clamp-mss-to-pmtu"}
	if _, err := c.Runner.Run(ctx, "iptables", addArgs...); err == nil {
		return true
	}
	return false
}

func (c *Controller) IsMSSClampingActive(ctx context.Context) bool {
	checkArgs := []string{"-t", "mangle", "-C", "FORWARD", "-p", "tcp", "--tcp-flags", "SYN,RST", "SYN", "-j", "TCPMSS", "--clamp-mss-to-pmtu"}
	_, err := c.Runner.Run(ctx, "iptables", checkArgs...)
	return err == nil
}

// SaveAndToggleWireGuard manages /opt/mysticks/wg/home.conf (mode 0600) and toggles wg-quick.
func (c *Controller) SaveWireGuardConfig(confText string) error {
	trimmed := strings.TrimSpace(confText)
	if trimmed == "" {
		_ = os.Remove(WireGuardConfPath)
		return nil
	}
	if !strings.Contains(trimmed, "[Interface]") || !strings.Contains(trimmed, "[Peer]") {
		return fmt.Errorf("配置格式无效：必须包含 [Interface] 与 [Peer] 段")
	}
	if err := os.MkdirAll(filepath.Dir(WireGuardConfPath), 0o700); err != nil {
		return err
	}
	return os.WriteFile(WireGuardConfPath, []byte(trimmed+"\n"), 0o600)
}

func (c *Controller) SetWireGuardEnabled(ctx context.Context, enabled bool) error {
	if _, err := c.Runner.Run(ctx, "which", "wg-quick"); err != nil {
		return fmt.Errorf("棒内尚未安装 wireguard-tools（请联网后执行 apt install -y wireguard-tools）")
	}
	if _, err := os.Stat(WireGuardConfPath); err != nil {
		return fmt.Errorf("请先导入 WireGuard 配置文件")
	}
	action := "down"
	if enabled {
		action = "up"
		c.EnsureMSSClamping(ctx)
	}
	out, err := c.Runner.Run(ctx, "wg-quick", action, WireGuardConfPath)
	if err != nil {
		return fmt.Errorf("wg-quick %s 失败: %s", action, strings.TrimSpace(out))
	}
	return nil
}

func WireGuardState(ctx context.Context, r CommandRunner) (installed, configured, active bool) {
	if _, err := r.Run(ctx, "which", "wg"); err == nil {
		installed = true
	}
	if _, err := os.Stat(WireGuardConfPath); err == nil {
		configured = true
	}
	if installed {
		if out, err := r.Run(ctx, "wg", "show", "interfaces"); err == nil && strings.TrimSpace(out) != "" {
			active = true
		}
	}
	return
}
