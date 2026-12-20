package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync"
)

const labConfigFilePath = "/opt/mysticks/data/lab-config.json"

type LabConfig struct {
	TTLFixValue      int      `json:"ttl_fix_value"`      // 0 (off) | 64 | 65
	HotspotLimitMbps int      `json:"hotspot_limit_mbps"` // 0 (unlimited) | 2 | 5 | 10 | 20
	BlockedMACs      []string `json:"blocked_macs"`
	SmartHealEnabled *bool    `json:"smart_heal_enabled,omitempty"` // default true
	USBDriveSizeMB   int      `json:"usb_drive_size_mb,omitempty"`  // 128 | 512 | 1024 | 2048
}

type labConfigStore struct {
	mu     sync.RWMutex
	path   string
	loaded bool
	cfg    LabConfig
}

func (c *Controller) labConfigPath() string {
	if c.labCfg.path != "" {
		return c.labCfg.path
	}
	return labConfigFilePath
}

func (c *Controller) labConfig() LabConfig {
	c.labCfg.mu.Lock()
	defer c.labCfg.mu.Unlock()
	if !c.labCfg.loaded {
		_ = readJSON(c.labConfigPath(), &c.labCfg.cfg)
		c.labCfg.loaded = true
	}
	out := c.labCfg.cfg
	out.BlockedMACs = append([]string(nil), c.labCfg.cfg.BlockedMACs...)
	return out
}

func (c *Controller) smartHealEnabled() bool {
	cfg := c.labConfig()
	if cfg.SmartHealEnabled == nil {
		return true
	}
	return *cfg.SmartHealEnabled
}

func (c *Controller) updateLabConfig(mutate func(*LabConfig)) error {
	c.labCfg.mu.Lock()
	defer c.labCfg.mu.Unlock()
	if !c.labCfg.loaded {
		_ = readJSON(c.labConfigPath(), &c.labCfg.cfg)
		c.labCfg.loaded = true
	}
	next := c.labCfg.cfg
	next.BlockedMACs = append([]string(nil), c.labCfg.cfg.BlockedMACs...)
	mutate(&next)
	if err := persistJSON(c.labConfigPath(), next); err != nil {
		return err
	}
	c.labCfg.cfg = next
	return nil
}

func NormalizeMAC(raw string) (string, error) {
	hw, err := net.ParseMAC(strings.TrimSpace(raw))
	if err != nil || len(hw) != 6 {
		return "", fmt.Errorf("MAC 地址格式无效：%q", raw)
	}
	return strings.ToLower(hw.String()), nil
}

func hasNFTBinary() bool {
	_, err := exec.LookPath("nft")
	return err == nil
}

// BuildNFTLabRuleset builds an atomic, idempotent nftables ruleset for TTL spoofing,
// hotspot guest bandwidth limiting, and MAC blocklisting inside isolated table `inet mysticks_lab`.
func BuildNFTLabRuleset(cfg LabConfig) string {
	hasTTL := cfg.TTLFixValue == 64 || cfg.TTLFixValue == 65
	hasLimit := cfg.HotspotLimitMbps > 0 && cfg.HotspotLimitMbps <= 100
	var macs []string
	seen := map[string]bool{}
	for _, raw := range cfg.BlockedMACs {
		if m, err := NormalizeMAC(raw); err == nil && !seen[m] {
			seen[m] = true
			macs = append(macs, m)
		}
	}
	sort.Strings(macs)

	var b strings.Builder
	b.WriteString("add table inet mysticks_lab\n")
	b.WriteString("delete table inet mysticks_lab\n")
	if !hasTTL && !hasLimit && len(macs) == 0 {
		return b.String()
	}

	b.WriteString("table inet mysticks_lab {\n")
	if hasTTL {
		b.WriteString("    chain postrouting_ttl {\n")
		b.WriteString("        type filter hook postrouting priority mangle; policy accept;\n")
		b.WriteString(fmt.Sprintf("        oifname \"wwan0\" ip ttl set %d\n", cfg.TTLFixValue))
		b.WriteString(fmt.Sprintf("        oifname \"wwan0\" ip6 hoplimit set %d\n", cfg.TTLFixValue))
		b.WriteString("    }\n")
	}
	if len(macs) > 0 || hasLimit {
		b.WriteString("    chain forward_guard {\n")
		b.WriteString("        type filter hook forward priority filter; policy accept;\n")
		for _, m := range macs {
			b.WriteString(fmt.Sprintf("        iifname \"wlan0\" ether saddr %s drop\n", m))
		}
		if hasLimit {
			// Convert Mbps -> KiB/s (1 Mbps = 125 KB/s) with small burst for smooth TCP pacing.
			kbps := cfg.HotspotLimitMbps * 125
			burst := kbps / 2
			if burst < 64 {
				burst = 64
			}
			b.WriteString(fmt.Sprintf("        iifname \"wlan0\" limit rate over %d kbytes/second burst %d kbytes drop\n", kbps, burst))
			b.WriteString(fmt.Sprintf("        oifname \"wlan0\" limit rate over %d kbytes/second burst %d kbytes drop\n", kbps, burst))
		}
		b.WriteString("    }\n")
	}
	if len(macs) > 0 {
		b.WriteString("    chain input_guard {\n")
		b.WriteString("        type filter hook input priority filter; policy accept;\n")
		for _, m := range macs {
			b.WriteString(fmt.Sprintf("        iifname \"wlan0\" ether saddr %s drop\n", m))
		}
		b.WriteString("    }\n")
	}
	b.WriteString("}\n")
	return b.String()
}

func (c *Controller) ApplyLabNetGuard(ctx context.Context) error {
	cfg := c.labConfig()
	ruleset := BuildNFTLabRuleset(cfg)
	if !hasNFTBinary() {
		if cfg.TTLFixValue > 0 || cfg.HotspotLimitMbps > 0 || len(cfg.BlockedMACs) > 0 {
			return fmt.Errorf("棒内未安装 nftables（请运行 apt-get install -y nftables 或重新执行 optimize-openstick.sh）")
		}
		return nil
	}
	cmd := exec.CommandContext(ctx, "nft", "-f", "-")
	cmd.Stdin = bytes.NewBufferString(ruleset)
	if out, err := cmd.CombinedOutput(); err != nil {
		return fmt.Errorf("应用 nftables 规则失败: %s", strings.TrimSpace(string(out)))
	}
	return nil
}

type iwStationInfo struct {
	SignalRSSI int
	RxBytes    uint64
	TxBytes    uint64
}

// ParseIWStationDump parses `iw dev wlan0 station dump` into MAC -> station telemetry.
func ParseIWStationDump(raw string) map[string]iwStationInfo {
	out := map[string]iwStationInfo{}
	var curMAC string
	var cur iwStationInfo
	flush := func() {
		if curMAC != "" {
			out[curMAC] = cur
		}
	}
	for _, line := range strings.Split(raw, "\n") {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "Station ") {
			flush()
			fields := strings.Fields(t)
			if len(fields) >= 2 {
				curMAC = strings.ToLower(fields[1])
				cur = iwStationInfo{}
			}
			continue
		}
		if curMAC == "" {
			continue
		}
		switch {
		case strings.HasPrefix(t, "signal:"):
			fields := strings.Fields(strings.TrimPrefix(t, "signal:"))
			if len(fields) > 0 {
				if v, err := strconv.Atoi(fields[0]); err == nil {
					cur.SignalRSSI = v
				}
			}
		case strings.HasPrefix(t, "rx bytes:"):
			fields := strings.Fields(strings.TrimPrefix(t, "rx bytes:"))
			if len(fields) > 0 {
				if v, err := strconv.ParseUint(fields[0], 10, 64); err == nil {
					cur.RxBytes = v
				}
			}
		case strings.HasPrefix(t, "tx bytes:"):
			fields := strings.Fields(strings.TrimPrefix(t, "tx bytes:"))
			if len(fields) > 0 {
				if v, err := strconv.ParseUint(fields[0], 10, 64); err == nil {
					cur.TxBytes = v
				}
			}
		}
	}
	flush()
	return out
}

// --- HTTP Handlers (MacOnly) ---

func (s *Server) handleLabTTL(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		TTL int `json:"ttl"` // 0 | 64 | 65
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.TTL != 0 && req.TTL != 64 && req.TTL != 65 {
		writeError(w, http.StatusBadRequest, "TTL 仅支持 0（关闭）、64 或 65")
		return
	}
	prev := s.Controller.labConfig().TTLFixValue
	if err := s.Controller.updateLabConfig(func(lc *LabConfig) { lc.TTLFixValue = req.TTL }); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if err := s.Controller.ApplyLabNetGuard(r.Context()); err != nil {
		_ = s.Controller.updateLabConfig(func(lc *LabConfig) { lc.TTLFixValue = prev })
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if req.TTL == 0 {
		s.Controller.timeline.add("硬件实验箱：已关闭蜂窝出口 TTL 伪装")
	} else {
		s.Controller.timeline.add(fmt.Sprintf("硬件实验箱：已开启蜂窝出口 TTL=%d 伪装", req.TTL))
	}
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "ttl": req.TTL})
}

func (s *Server) handleLabHotspotGuard(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		LimitMbps  *int   `json:"limit_mbps"`
		BlockMAC   string `json:"block_mac"`
		UnblockMAC string `json:"unblock_mac"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	prev := s.Controller.labConfig()
	var kickedMAC string
	var validationErr error
	if err := s.Controller.updateLabConfig(func(lc *LabConfig) {
		if req.LimitMbps != nil {
			v := *req.LimitMbps
			if v < 0 || v > 100 {
				validationErr = fmt.Errorf("限速范围应为 0~100 Mbps")
				return
			}
			lc.HotspotLimitMbps = v
		}
		if strings.TrimSpace(req.BlockMAC) != "" {
			m, err := NormalizeMAC(req.BlockMAC)
			if err != nil {
				validationErr = err
				return
			}
			found := false
			for _, existing := range lc.BlockedMACs {
				if existing == m {
					found = true
					break
				}
			}
			if !found {
				lc.BlockedMACs = append(lc.BlockedMACs, m)
			}
			kickedMAC = m
		}
		if strings.TrimSpace(req.UnblockMAC) != "" {
			m, err := NormalizeMAC(req.UnblockMAC)
			if err != nil {
				validationErr = err
				return
			}
			filtered := make([]string, 0, len(lc.BlockedMACs))
			for _, existing := range lc.BlockedMACs {
				if existing != m {
					filtered = append(filtered, existing)
				}
			}
			lc.BlockedMACs = filtered
		}
	}); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if validationErr != nil {
		_ = s.Controller.updateLabConfig(func(lc *LabConfig) { *lc = prev })
		writeError(w, http.StatusBadRequest, validationErr.Error())
		return
	}
	if err := s.Controller.ApplyLabNetGuard(r.Context()); err != nil {
		_ = s.Controller.updateLabConfig(func(lc *LabConfig) { *lc = prev })
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if kickedMAC != "" {
		_, _ = s.Controller.Runner.Run(r.Context(), "iw", "dev", "wlan0", "station", "del", kickedMAC)
		s.Controller.timeline.add("热点管控：已拉黑并踢出设备 " + kickedMAC)
	} else if req.UnblockMAC != "" {
		s.Controller.timeline.add("热点管控：已解除拉黑 " + strings.ToLower(strings.TrimSpace(req.UnblockMAC)))
	} else if req.LimitMbps != nil {
		if *req.LimitMbps == 0 {
			s.Controller.timeline.add("热点管控：已取消访客限速")
		} else {
			s.Controller.timeline.add(fmt.Sprintf("热点管控：已将热点访客限速设为 %d Mbps", *req.LimitMbps))
		}
	}
	s.Collector.invalidate()
	s.kick()
	cur := s.Controller.labConfig()
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":           true,
		"limit_mbps":   cur.HotspotLimitMbps,
		"blocked_macs": cur.BlockedMACs,
	})
}

func (s *Server) handleLabSmartHeal(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	enabled := req.Enabled
	if err := s.Controller.updateLabConfig(func(lc *LabConfig) { lc.SmartHealEnabled = &enabled }); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if enabled {
		s.Controller.timeline.add("已开启智能基带故障自愈（仅连续异常时阶梯恢复）")
	} else {
		s.Controller.timeline.add("已暂停智能基带故障自愈")
	}
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "enabled": enabled})
}
