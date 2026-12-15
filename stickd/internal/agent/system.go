package agent

import (
	"context"
	"encoding/binary"
	"errors"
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
	wgRoutingMark             = 51820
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
func peerCount(s string) int {
	n := 0
	for _, line := range nonEmptyLines(s) {
		if strings.EqualFold(strings.TrimSpace(strings.SplitN(line, "#", 2)[0]), "[Peer]") {
			n++
		}
	}
	return n
}
func MergeWireGuardSecrets(newConf, existingConf string) string {
	if peerCount(existingConf) > 1 || peerCount(newConf) > 1 {
		return existingConf
	}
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
	if peerCount(confText) > 1 {
		return confText, ""
	}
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

	// The tunnel carries IPv4 only. Disable IPv6 on the cellular link while it is
	// up so global mode cannot leak native IPv6 traffic past the home gateway.
	const globalPolicyPostUp = "PostUp = wg set %i fwmark 51820; ip -4 route replace default dev %i table 51820; ip -4 rule del not fwmark 51820 table 51820 2>/dev/null || true; ip -4 rule del table main suppress_prefixlength 0 2>/dev/null || true; ip -4 rule add not fwmark 51820 table 51820; ip -4 rule add table main suppress_prefixlength 0; sysctl -qw net.ipv6.conf.wwan0.disable_ipv6=1 || true"
	const globalPolicyPostDown = "PostDown = ip -4 rule del not fwmark 51820 table 51820 2>/dev/null || true; ip -4 rule del table main suppress_prefixlength 0 2>/dev/null || true; ip -4 route flush table 51820 2>/dev/null || true; sysctl -qw net.ipv6.conf.wwan0.disable_ipv6=0 || true"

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

func (c *Controller) applyWGGlobalDNS(ctx context.Context, enable bool, dnsIP string) error {
	if enable && strings.TrimSpace(dnsIP) != "" {
		content := fmt.Sprintf("# Managed by stickd: forward client DNS via home gateway in WireGuard global mode\nno-resolv\nserver=%s\n", strings.TrimSpace(dnsIP))
		if err := writeAtomic(WGGlobalDNSConfPath, []byte(content), 0644); err != nil {
			return err
		}
	} else if err := restoreFile(WGGlobalDNSConfPath, nil, 0644); err != nil {
		return err
	}
	return c.reloadSharedDNS(ctx, true)
}

// NetworkManager starts one dnsmasq per shared connection. Only reactivate
// live profiles. A station or disabled cable must stay as it was.
func (c *Controller) reloadSharedDNS(ctx context.Context, includeUSB bool) error {
	out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE,CONNECTION,CON-UUID", "dev", "status")
	if err != nil {
		return fmt.Errorf("无法读取共享网络状态: %w", err)
	}
	var errs []error
	for _, line := range nonEmptyLines(out) {
		fields := SplitNMCLITerse(line, 4)
		if len(fields) != 4 || fields[1] != "connected" {
			continue
		}
		device, profile, uuid := fields[0], fields[2], fields[3]
		switch {
		case device == "usb0" && includeUSB && profile == "usb":
		case device == "wlan0" && profile == "WIFI":
			ap, err := sharedHotspot(ctx, c.Runner, uuid)
			if err != nil {
				errs = append(errs, err)
				continue
			}
			if !ap {
				continue
			}
		default:
			continue
		}
		if _, e := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "uuid", uuid, "ifname", device); e != nil {
			errs = append(errs, fmt.Errorf("重载 %s DNS 失败: %w", device, e))
		}
	}
	return errors.Join(errs...)
}

func sharedHotspot(ctx context.Context, r CommandRunner, uuid string) (bool, error) {
	if uuid == "" || uuid == "--" {
		return false, fmt.Errorf("无法确认热点配置")
	}
	out, err := r.Run(ctx, "nmcli", "-c", "no", "-g", "802-11-wireless.mode,ipv4.method", "con", "show", "uuid", uuid)
	if err != nil {
		return false, fmt.Errorf("无法确认热点模式: %w", err)
	}
	return strings.TrimSpace(out) == "ap\nshared", nil
}

// SetWireGuardEgressMode switches between "off", "home" (split home subnets), and "global" (full tunnel via home gateway).
func (c *Controller) SetWireGuardEgressMode(ctx context.Context, mode string, homeSubnets []string, homeDNS string) error {
	mode = strings.ToLower(strings.TrimSpace(mode))
	if err := validateRoutes(homeSubnets, "full", homeDNS, nil); err != nil {
		return err
	}
	if raw, _ := os.ReadFile(WireGuardConfPath); peerCount(string(raw)) > 1 {
		return fmt.Errorf("多 Peer 配置仅支持查看")
	}
	switch mode {
	case "off":
		if _, _, active := WireGuardState(ctx, c.Runner); active {
			if err := c.SetWireGuardEnabled(ctx, false); err != nil {
				return err
			}
		}
		if err := c.applyWGGlobalDNS(ctx, false, ""); err != nil {
			return err
		}
		return c.changePolicy(func(p *AgentConfig) { p.WGMode = "off" })
	case "home", "global":
		if _, err := c.Runner.Run(ctx, "which", "wg-quick"); err != nil {
			return fmt.Errorf("棒内尚未安装 wireguard-tools（请联网后执行 apt install -y wireguard-tools）")
		}
		raw, err := os.ReadFile(WireGuardConfPath)
		if err != nil {
			return fmt.Errorf("尚未配置 WireGuard（请先导入 /opt/mysticks/wg/home.conf）")
		}
		rewritten, inferredGW := RewriteWireGuardAllowedIPs(string(raw), mode, homeSubnets)
		_, _, active := WireGuardState(ctx, c.Runner)
		if active {
			if err := c.SetWireGuardEnabled(ctx, false); err != nil {
				return err
			}
		}
		recoverOld := func() {
			if writeAtomic(WireGuardConfPath, raw, 0600) == nil && active {
				_ = c.SetWireGuardEnabled(context.Background(), true)
			}
		}
		if err := writeAtomic(WireGuardConfPath, []byte(rewritten), 0600); err != nil {
			recoverOld()
			return err
		}
		if err := c.SetWireGuardEnabled(ctx, true); err != nil {
			recoverOld()
			return err
		}
		if mode == "global" {
			dnsTarget := strings.TrimSpace(homeDNS)
			if dnsTarget == "" {
				dnsTarget = inferredGW
			}
			if err := c.applyWGGlobalDNS(ctx, true, dnsTarget); err != nil {
				return err
			}
		} else {
			if err := c.applyWGGlobalDNS(ctx, false, ""); err != nil {
				return err
			}
		}
		return c.changePolicy(func(p *AgentConfig) { p.WGMode = mode })
	default:
		return fmt.Errorf("不支持的 WireGuard 出口模式: %s", mode)
	}
}

// SaveAndToggleWireGuard manages /opt/mysticks/wg/home.conf (mode 0600) and toggles wg-quick.
func (c *Controller) prepareWireGuard(confText string) ([]byte, error) {
	trimmed := strings.TrimSpace(confText)
	old, _ := os.ReadFile(WireGuardConfPath)
	if peerCount(string(old)) > 1 || peerCount(trimmed) != 1 || !strings.Contains(trimmed, "[Interface]") {
		return nil, fmt.Errorf("仅支持单 Peer 配置，空白不会删除现有文件")
	}
	for _, line := range nonEmptyLines(trimmed) {
		if strings.ContainsAny(line, "\r\x00") {
			return nil, fmt.Errorf("配置包含无效字符")
		}
		if strings.HasPrefix(line, "#") || line == "[Interface]" || line == "[Peer]" {
			continue
		}
		k, _, ok := strings.Cut(line, "=")
		if !ok {
			return nil, fmt.Errorf("配置行无效")
		}
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "privatekey", "publickey", "presharedkey", "address", "endpoint", "allowedips", "mtu", "persistentkeepalive", "listenport", "dns":
		case "table", "postup", "postdown":
			if !strings.Contains("\n"+string(old)+"\n", "\n"+line+"\n") {
				return nil, fmt.Errorf("不能导入或修改脚本与策略表")
			}
		default:
			return nil, fmt.Errorf("不支持的 WireGuard 参数")
		}
	}
	for _, line := range strings.Split(trimmed, "\n") {
		if strings.Contains(line, WireGuardKeepPrivSentinel) && strings.TrimSpace(line) != "PrivateKey = "+WireGuardKeepPrivSentinel {
			return nil, fmt.Errorf("私钥占位符位置错误")
		}
		if strings.Contains(line, WireGuardKeepPSKSentinel) && strings.TrimSpace(line) != "PresharedKey = "+WireGuardKeepPSKSentinel {
			return nil, fmt.Errorf("预共享密钥占位符位置错误")
		}
	}
	trimmed = MergeWireGuardSecrets(trimmed, string(old))
	if strings.Contains(trimmed, WireGuardKeepPrivSentinel) || strings.Contains(trimmed, WireGuardKeepPSKSentinel) {
		return nil, fmt.Errorf("未找到原密钥")
	}
	return []byte(trimmed + "\n"), nil
}

func (c *Controller) SaveWireGuardConfig(confText string) error {
	raw, err := c.prepareWireGuard(confText)
	if err != nil {
		return err
	}
	return writeAtomic(WireGuardConfPath, raw, 0600)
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
	_, err := c.Runner.Run(ctx, "wg-quick", action, WireGuardConfPath)
	if err != nil {
		return fmt.Errorf("wg-quick %s 失败，请检查配置和对时", action)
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
		if out, err := r.Run(ctx, "wg", "show", "interfaces"); err == nil {
			for _, iface := range strings.Fields(out) {
				if iface == "home" {
					active = true
				}
			}
		}
	}
	return
}
