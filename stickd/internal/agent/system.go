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
	JournaldDropInPath        = "/etc/systemd/journald.conf.d/mysticks-volatile.conf"
	WireGuardConfPath         = "/opt/mysticks/wg/home.conf"
	WGGlobalDNSConfPath       = "/etc/NetworkManager/dnsmasq-shared.d/mysticks-wg-global-dns.conf"
	WireGuardKeepPrivSentinel = "<KEEP_EXISTING_PRIVATE_KEY>"
	WireGuardKeepPSKSentinel  = "<KEEP_EXISTING_PRESHARED_KEY>"
	wgSavedHomeAllowedPrefix  = "# MySticks-Home-AllowedIPs:"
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

// BootstrapSNTP tries well-known public NTP IPs (China + Global, no DNS needed) when local clock is unsynced.
func (c *Controller) BootstrapSNTP(ctx context.Context) bool {
	servers := []string{"203.107.6.88:123", "162.159.200.1:123", "119.28.183.184:123", "216.239.35.0:123"}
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

// RedactWireGuardConfig masks PrivateKey / PresharedKey lines for safe display in UI.
func RedactWireGuardConfig(raw string) string {
	var out []string
	for _, line := range strings.Split(strings.ReplaceAll(raw, "\r\n", "\n"), "\n") {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if strings.HasPrefix(lower, "privatekey") && strings.Contains(trimmed, "=") {
			out = append(out, "PrivateKey = "+WireGuardKeepPrivSentinel)
		} else if strings.HasPrefix(lower, "presharedkey") && strings.Contains(trimmed, "=") {
			out = append(out, "PresharedKey = "+WireGuardKeepPSKSentinel)
		} else {
			out = append(out, line)
		}
	}
	return strings.TrimSpace(strings.Join(out, "\n"))
}

// MergeWireGuardSecrets restores preserved PrivateKey / PresharedKey from existingConf when sentinels are present.
func MergeWireGuardSecrets(newConf, existingConf string) string {
	var existingPriv, existingPSK string
	for _, line := range strings.Split(strings.ReplaceAll(existingConf, "\r\n", "\n"), "\n") {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if strings.HasPrefix(lower, "privatekey") && strings.Contains(trimmed, "=") {
			existingPriv = strings.TrimSpace(strings.SplitN(trimmed, "=", 2)[1])
		} else if strings.HasPrefix(lower, "presharedkey") && strings.Contains(trimmed, "=") {
			existingPSK = strings.TrimSpace(strings.SplitN(trimmed, "=", 2)[1])
		}
	}
	res := newConf
	if existingPriv != "" {
		res = strings.ReplaceAll(res, WireGuardKeepPrivSentinel, existingPriv)
	}
	if existingPSK != "" {
		res = strings.ReplaceAll(res, WireGuardKeepPSKSentinel, existingPSK)
	}
	return res
}

func ReadRedactedWireGuardConfig() string {
	data, err := os.ReadFile(WireGuardConfPath)
	if err != nil {
		return ""
	}
	return RedactWireGuardConfig(string(data))
}

// DetectWireGuardEgressMode classifies the current WireGuard egress mode as "off", "home", or "global".
func DetectWireGuardEgressMode(active bool, confText string) string {
	if !active {
		return "off"
	}
	for _, line := range strings.Split(strings.ReplaceAll(confText, "\r\n", "\n"), "\n") {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if strings.HasPrefix(lower, "allowedips") && strings.Contains(trimmed, "=") {
			val := strings.TrimSpace(strings.SplitN(trimmed, "=", 2)[1])
			for _, tok := range strings.Split(val, ",") {
				if strings.TrimSpace(tok) == "0.0.0.0/0" {
					return "global"
				}
			}
		}
	}
	return "home"
}

func ReadWireGuardEgressMode(active bool) string {
	if !active {
		return "off"
	}
	data, err := os.ReadFile(WireGuardConfPath)
	if err != nil {
		return "home"
	}
	return DetectWireGuardEgressMode(active, string(data))
}

// RewriteWireGuardAllowedIPs rewrites AllowedIPs between "home" (split tunnel) and "global" (0.0.0.0/0)
// while preserving the original home AllowedIPs in a comment header and inferring the best home DNS IP.
func RewriteWireGuardAllowedIPs(confText, mode string, fallbackHomeSubnets []string) (rewritten string, inferredGateway string) {
	lines := strings.Split(strings.ReplaceAll(confText, "\r\n", "\n"), "\n")
	savedHome := ""
	currentAllowed := ""

	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, wgSavedHomeAllowedPrefix) {
			savedHome = strings.TrimSpace(strings.TrimPrefix(trimmed, wgSavedHomeAllowedPrefix))
		}
		if strings.HasPrefix(strings.ToLower(trimmed), "allowedips") && strings.Contains(trimmed, "=") {
			currentAllowed = strings.TrimSpace(strings.SplitN(trimmed, "=", 2)[1])
		}
	}

	isCurrentGlobal := false
	for _, tok := range strings.Split(currentAllowed, ",") {
		if strings.TrimSpace(tok) == "0.0.0.0/0" {
			isCurrentGlobal = true
			break
		}
	}

	if savedHome == "" && currentAllowed != "" && !isCurrentGlobal {
		savedHome = currentAllowed
	}
	if savedHome == "" {
		var defaults []string
		for _, s := range fallbackHomeSubnets {
			s = strings.TrimSpace(s)
			if s != "" && s != "0.0.0.0/0" {
				defaults = append(defaults, s)
			}
		}
		if len(defaults) == 0 {
			defaults = []string{"10.8.0.0/24", "172.16.0.0/24"}
		}
		savedHome = strings.Join(defaults, ", ")
	}

	// Infer home gateway IP (prefer LAN RFC1918 .1, fallback to tunnel .1 such as 10.8.0.1)
	var tunnelGW, lanGW string
	for _, tok := range strings.Split(savedHome, ",") {
		cidr := strings.TrimSpace(tok)
		ip, ipNet, err := net.ParseCIDR(cidr)
		if err != nil || ip.To4() == nil {
			continue
		}
		v4 := ipNet.IP.To4()
		gw := fmt.Sprintf("%d.%d.%d.1", v4[0], v4[1], v4[2])
		if v4[0] == 10 && v4[1] == 8 {
			if tunnelGW == "" {
				tunnelGW = gw
			}
		} else if lanGW == "" {
			lanGW = gw
		}
	}
	if lanGW != "" {
		inferredGateway = lanGW
	} else if tunnelGW != "" {
		inferredGateway = tunnelGW
	} else {
		inferredGateway = "10.8.0.1"
	}

	targetAllowed := savedHome
	if mode == "global" {
		targetAllowed = "0.0.0.0/0"
	}

	const globalPolicyPostUp = "PostUp = wg set %i fwmark 51820; ip -4 route replace default dev %i table 51820; ip -4 rule del not fwmark 51820 table 51820 2>/dev/null || true; ip -4 rule del table main suppress_prefixlength 0 2>/dev/null || true; ip -4 rule add not fwmark 51820 table 51820; ip -4 rule add table main suppress_prefixlength 0"
	const globalPolicyPostDown = "PostDown = ip -4 rule del not fwmark 51820 table 51820 2>/dev/null || true; ip -4 rule del table main suppress_prefixlength 0 2>/dev/null || true; ip -4 route flush table 51820 2>/dev/null || true"

	var out []string
	out = append(out, wgSavedHomeAllowedPrefix+" "+savedHome)
	replacedAllowed := false
	insertedGlobalInterfaceOpts := false
	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		lower := strings.ToLower(trimmed)
		if strings.HasPrefix(trimmed, wgSavedHomeAllowedPrefix) {
			continue
		}
		// Strip previously managed global policy lines so switching global <-> home stays idempotent
		if lower == "table = off" || strings.Contains(trimmed, "fwmark 51820") || strings.Contains(trimmed, "table 51820") {
			continue
		}
		if strings.HasPrefix(lower, "allowedips") && strings.Contains(trimmed, "=") && !replacedAllowed {
			out = append(out, "AllowedIPs = "+targetAllowed)
			replacedAllowed = true
			continue
		}
		out = append(out, line)
		if mode == "global" && lower == "[interface]" && !insertedGlobalInterfaceOpts {
			// Avoid wg-quick's iptables raw table requirement (absent on MSM8916 stock kernels)
			// by using kernel fwmark + suppress_prefixlength policy routing directly.
			out = append(out, "Table = off", globalPolicyPostUp, globalPolicyPostDown)
			insertedGlobalInterfaceOpts = true
		}
	}
	if !replacedAllowed {
		out = append(out, "AllowedIPs = "+targetAllowed)
	}
	return strings.TrimSpace(strings.Join(out, "\n")) + "\n", inferredGateway
}

func (c *Controller) applyWGGlobalDNS(ctx context.Context, enable bool, dnsIP string) {
	if enable && strings.TrimSpace(dnsIP) != "" {
		content := fmt.Sprintf("# Managed by stickd: forward client DNS via home gateway in WireGuard global mode\nno-resolv\nserver=%s\n", strings.TrimSpace(dnsIP))
		_ = os.MkdirAll(filepath.Dir(WGGlobalDNSConfPath), 0o755)
		_ = os.WriteFile(WGGlobalDNSConfPath, []byte(content), 0o644)
	} else {
		_ = os.Remove(WGGlobalDNSConfPath)
	}
	// Reload usb0 dnsmasq cleanly without dropping ADB
	_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb")
}

// SetWireGuardEgressMode switches between "off", "home" (split home subnets), and "global" (full tunnel via home gateway).
func (c *Controller) SetWireGuardEgressMode(ctx context.Context, mode string, homeSubnets []string, homeDNS string) error {
	mode = strings.ToLower(strings.TrimSpace(mode))
	switch mode {
	case "off":
		c.applyWGGlobalDNS(ctx, false, "")
		if _, _, active := WireGuardState(ctx, c.Runner); active {
			return c.SetWireGuardEnabled(ctx, false)
		}
		return nil
	case "home", "global":
		if _, err := c.Runner.Run(ctx, "which", "wg-quick"); err != nil {
			return fmt.Errorf("棒内尚未安装 wireguard-tools（请联网后执行 apt install -y wireguard-tools）")
		}
		raw, err := os.ReadFile(WireGuardConfPath)
		if err != nil {
			return fmt.Errorf("尚未配置 WireGuard（请先导入 /opt/mysticks/wg/home.conf）")
		}
		rewritten, inferredGW := RewriteWireGuardAllowedIPs(string(raw), mode, homeSubnets)
		if err := os.WriteFile(WireGuardConfPath, []byte(rewritten), 0o600); err != nil {
			return err
		}
		c.EnsureMSSClamping(ctx)
		if _, _, active := WireGuardState(ctx, c.Runner); active {
			_, _ = c.Runner.Run(ctx, "wg-quick", "down", WireGuardConfPath)
		}
		if out, err := c.Runner.Run(ctx, "wg-quick", "up", WireGuardConfPath); err != nil {
			c.applyWGGlobalDNS(ctx, false, "")
			return fmt.Errorf("wg-quick up 失败: %s", strings.TrimSpace(out))
		}
		if mode == "global" {
			dnsTarget := strings.TrimSpace(homeDNS)
			if dnsTarget == "" {
				dnsTarget = inferredGW
			}
			c.applyWGGlobalDNS(ctx, true, dnsTarget)
		} else {
			c.applyWGGlobalDNS(ctx, false, "")
		}
		return nil
	default:
		return fmt.Errorf("不支持的 WireGuard 出口模式: %s", mode)
	}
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
	if strings.Contains(trimmed, WireGuardKeepPrivSentinel) || strings.Contains(trimmed, WireGuardKeepPSKSentinel) {
		if existing, err := os.ReadFile(WireGuardConfPath); err == nil {
			trimmed = MergeWireGuardSecrets(trimmed, string(existing))
		}
		if strings.Contains(trimmed, WireGuardKeepPrivSentinel) {
			return fmt.Errorf("未找到已有私钥，请粘贴真实 PrivateKey")
		}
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
