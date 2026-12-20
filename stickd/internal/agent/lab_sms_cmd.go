package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

const smsCommandsConfigPath = "/opt/mysticks/data/sms-commands.json"

type SMSCommandConfig struct {
	Enabled       bool     `json:"enabled"`
	Whitelist     []string `json:"whitelist"`
	Prefix        string   `json:"prefix"`
	ProcessedKeys []string `json:"processed_keys,omitempty"`
}

type smsCommandManager struct {
	mu       sync.Mutex
	path     string
	loaded   bool
	cfg      SMSCommandConfig
	lastExec time.Time
	hourHits []time.Time
}

func (m *smsCommandManager) filePath() string {
	if m.path != "" {
		return m.path
	}
	return smsCommandsConfigPath
}

func (m *smsCommandManager) loadLocked() {
	if m.loaded {
		return
	}
	m.cfg = SMSCommandConfig{Prefix: "#"}
	_ = readJSON(m.filePath(), &m.cfg)
	if strings.TrimSpace(m.cfg.Prefix) == "" {
		m.cfg.Prefix = "#"
	}
	m.loaded = true
}

func (m *smsCommandManager) get() SMSCommandConfig {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.loadLocked()
	out := m.cfg
	out.Whitelist = append([]string(nil), m.cfg.Whitelist...)
	out.ProcessedKeys = nil // Internal dedup state does not need to be exposed
	return out
}

func (m *smsCommandManager) update(enabled bool, whitelist []string, prefix string, seedKeys []string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.loadLocked()
	cleanList := make([]string, 0, len(whitelist))
	seen := map[string]bool{}
	for _, raw := range whitelist {
		norm := NormalizePhoneTail(raw)
		if len(norm) >= 6 && !seen[norm] {
			seen[norm] = true
			cleanList = append(cleanList, strings.TrimSpace(raw))
		}
	}
	p := strings.TrimSpace(prefix)
	if p == "" {
		p = "#"
	}
	if len(p) > 12 {
		return fmt.Errorf("指令前缀长度不能超过 12 个字符")
	}
	// When enabling fresh, seed all existing archived SMS keys so historical messages never trigger!
	if enabled && !m.cfg.Enabled {
		keySet := map[string]bool{}
		for _, k := range m.cfg.ProcessedKeys {
			keySet[k] = true
		}
		for _, k := range seedKeys {
			if k != "" && !keySet[k] {
				keySet[k] = true
				m.cfg.ProcessedKeys = append(m.cfg.ProcessedKeys, k)
			}
		}
		if len(m.cfg.ProcessedKeys) > 256 {
			m.cfg.ProcessedKeys = m.cfg.ProcessedKeys[len(m.cfg.ProcessedKeys)-256:]
		}
	}
	m.cfg.Enabled = enabled
	m.cfg.Whitelist = cleanList
	m.cfg.Prefix = p
	return persistJSON(m.filePath(), m.cfg)
}

// NormalizePhoneTail strips non-digits and keeps trailing 11 digits (matches +86 / 0086 / local formats).
func NormalizePhoneTail(raw string) string {
	var digits strings.Builder
	for _, r := range raw {
		if r >= '0' && r <= '9' {
			digits.WriteRune(r)
		}
	}
	s := digits.String()
	if len(s) > 11 {
		return s[len(s)-11:]
	}
	return s
}

func (m *smsCommandManager) isWhitelisted(sender string, list []string) bool {
	sNorm := NormalizePhoneTail(sender)
	if len(sNorm) < 6 {
		return false
	}
	for _, item := range list {
		if NormalizePhoneTail(item) == sNorm {
			return true
		}
	}
	return false
}

// ParseSMSCommand parses a command message starting with prefix (e.g. "#status", "#wifi on", "#重连回家").
func ParseSMSCommand(body, prefix string) (cmd, arg string, ok bool) {
	p := strings.TrimSpace(prefix)
	if p == "" {
		p = "#"
	}
	trimmed := strings.TrimSpace(body)
	if !strings.HasPrefix(trimmed, p) {
		return "", "", false
	}
	rest := strings.TrimSpace(strings.TrimPrefix(trimmed, p))
	if rest == "" {
		return "", "", false
	}
	fields := strings.Fields(rest)
	rawCmd := strings.ToLower(fields[0])
	rawArg := ""
	if len(fields) > 1 {
		rawArg = strings.ToLower(fields[1])
	}
	switch rawCmd {
	case "status", "状态":
		return "status", "", true
	case "wg", "重连回家":
		return "wg", "", true
	case "modem", "重置基带":
		return "modem", "", true
	case "wifi", "热点":
		if rawArg == "on" || rawArg == "开" || rawArg == "1" {
			return "wifi", "on", true
		}
		if rawArg == "off" || rawArg == "关" || rawArg == "0" {
			return "wifi", "off", true
		}
		return "", "", false
	case "热点开":
		return "wifi", "on", true
	case "热点关":
		return "wifi", "off", true
	case "reboot", "重启":
		return "reboot", "", true
	case "help", "帮助":
		return "help", "", true
	default:
		return "", "", false
	}
}

func (m *smsCommandManager) tryClaim(item ArchivedSMS, now time.Time) (cmd, arg string, ok bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.loadLocked()
	if !m.cfg.Enabled || len(m.cfg.Whitelist) == 0 || item.State != "received" || item.Key == "" {
		return "", "", false
	}
	// Ignore messages older than 10 minutes to prevent re-executing stale inbox items.
	ts := stamp(item)
	if ts.IsZero() || now.Sub(ts) > 10*time.Minute || ts.After(now.Add(2*time.Minute)) {
		return "", "", false
	}
	for _, seen := range m.cfg.ProcessedKeys {
		if seen == item.Key {
			return "", "", false
		}
	}
	if !m.isWhitelisted(item.Number, m.cfg.Whitelist) {
		return "", "", false
	}
	cmd, arg, matched := ParseSMSCommand(item.Text, m.cfg.Prefix)
	if !matched {
		return "", "", false
	}
	// Rate limiting: min 15s between commands, max 10/hour.
	if !m.lastExec.IsZero() && now.Sub(m.lastExec) < 15*time.Second {
		return "", "", false
	}
	cutoff := now.Add(-time.Hour)
	kept := m.hourHits[:0]
	for _, t := range m.hourHits {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	m.hourHits = kept
	if len(m.hourHits) >= 10 {
		return "", "", false
	}
	m.lastExec = now
	m.hourHits = append(m.hourHits, now)
	m.cfg.ProcessedKeys = append(m.cfg.ProcessedKeys, item.Key)
	if len(m.cfg.ProcessedKeys) > 256 {
		m.cfg.ProcessedKeys = m.cfg.ProcessedKeys[len(m.cfg.ProcessedKeys)-256:]
	}
	_ = persistJSON(m.filePath(), m.cfg)
	return cmd, arg, true
}

func (s *Server) processIncomingSMSCommands(ctx context.Context, items []ArchivedSMS) {
	if s == nil || s.Controller == nil {
		return
	}
	now := time.Now()
	for _, item := range items {
		cmd, arg, ok := s.Controller.smsCmd.tryClaim(item, now)
		if !ok {
			continue
		}
		sender := item.Number
		go s.executeSMSCommand(ctx, sender, cmd, arg)
		return // At most one command per tick
	}
}

func (s *Server) executeSMSCommand(ctx context.Context, sender, cmd, arg string) {
	c := s.Controller
	log.Printf("[sms-cmd] executing command=%s arg=%s", cmd, arg)
	c.timeline.add(fmt.Sprintf("白名单短信指令：执行 %s %s", cmd, arg))

	reply := ""
	switch cmd {
	case "help":
		p := c.smsCmd.get().Prefix
		reply = fmt.Sprintf("支持指令：%s状态 | %s重连回家 | %s重置基带 | %s热点开 | %s热点关 | %s重启", p, p, p, p, p, p)
	case "status":
		snap := s.latestSnapshot()
		tempStr := "—"
		if snap.Temperature != nil {
			tempStr = fmt.Sprintf("%.1f°C", *snap.Temperature)
		}
		usedGB := float64(snap.MonthlyRxBytes+snap.MonthlyTxBytes) / (1024 * 1024 * 1024)
		wgStr := "关"
		if snap.WGActive {
			wgStr = "在线"
			if snap.HomeReachable != nil && !*snap.HomeReachable {
				wgStr = "未响应"
			}
		}
		apStr := "关"
		if snap.WiFiEnabled {
			apStr = "开"
		}
		host, _ := os.Hostname()
		reply = fmt.Sprintf("[%s] %s %s %.0fdBm | 温%s | 运%dm | 月%.2fGB | WG:%s | 热点:%s",
			host, snap.OperatorName, snap.ActiveBand, snap.RSRP, tempStr, snap.UptimeSeconds/60, usedGB, wgStr, apStr)
	case "wg":
		snap := s.latestSnapshot()
		c.ops.Lock()
		mode := c.policy().WGMode
		if mode == "" || mode == "off" {
			mode = "home"
		}
		err := c.SetWireGuardEgressMode(ctx, mode, snap.HomeSubnets, snap.HomeDNSServer)
		c.ops.Unlock()
		if err != nil {
			reply = "WireGuard 重连失败：" + err.Error()
		} else {
			reply = "WireGuard 已重连（模式：" + mode + "）"
		}
	case "wifi":
		c.ops.Lock()
		err := c.SetHotspotEnabled(ctx, arg == "on")
		c.ops.Unlock()
		if err != nil {
			reply = "切换热点失败：" + err.Error()
		} else if arg == "on" {
			reply = "2.4G Wi-Fi 热点已开启"
		} else {
			reply = "2.4G Wi-Fi 热点已关闭"
		}
	case "modem":
		c.ops.Lock()
		err := c.SoftResetModem(ctx)
		c.ops.Unlock()
		if err != nil {
			reply = "基带重置失败：" + err.Error()
		} else {
			reply = "基带已重置，正在重新驻网"
		}
	case "reboot":
		_, _ = c.SendSMS(ctx, sender, "收到重启指令，设备将在 3 秒后重启")
		time.Sleep(3 * time.Second)
		_ = c.RebootStick(ctx)
		return
	}

	if reply != "" {
		sendCtx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		if _, err := c.SendSMS(sendCtx, sender, reply); err != nil {
			log.Printf("[sms-cmd] reply failed: %v", err)
		}
	}
	s.kick()
}

func (s *Server) handleLabSMSCommands(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		writeJSON(w, http.StatusOK, s.Controller.smsCmd.get())
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "GET or POST required")
		return
	}
	var req struct {
		Enabled   bool     `json:"enabled"`
		Whitelist []string `json:"whitelist"`
		Prefix    string   `json:"prefix"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	var seedKeys []string
	if s.SMS != nil {
		for _, it := range s.SMS.List() {
			seedKeys = append(seedKeys, it.Key)
		}
	}
	if err := s.Controller.smsCmd.update(req.Enabled, req.Whitelist, req.Prefix, seedKeys); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.Enabled {
		s.Controller.timeline.add(fmt.Sprintf("已开启白名单短信指令（白名单 %d 个号码）", len(s.Controller.smsCmd.get().Whitelist)))
	} else {
		s.Controller.timeline.add("已关闭白名单短信指令")
	}
	s.kick()
	writeJSON(w, http.StatusOK, s.Controller.smsCmd.get())
}
