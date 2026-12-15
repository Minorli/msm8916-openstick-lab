package agent

import (
	"context"
	"fmt"
	"net/http"
	"strings"
	"syscall"
	"time"
)

// PreflightItem is one pre-departure check. Status is "ok", "warn", "fail" or
// "unknown" (not verified). Offline marks checks that matter even without data.
type PreflightItem struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Status  string `json:"status"`
	Detail  string `json:"detail"`
	Offline bool   `json:"offline"`
}

type PreflightReport struct {
	CheckedAt int64           `json:"checked_at"`
	Ready     bool            `json:"ready"`
	Items     []PreflightItem `json:"items"`
}

// preflightFacts are the few readings not already in the status snapshot.
type preflightFacts struct {
	NTPSynced       *bool
	HotspotKeyMgmt  string // "" when unknown, "none" when open
	FreeBytes       int64  // -1 when unknown
	FailedDelivery  int
	PendingDelivery int
}

// Preflight evaluates read-only facts. It never changes the device.
func Preflight(st StatusSnapshot, cfg AgentConfig, trialUntil int64, f preflightFacts, now time.Time) PreflightReport {
	var items []PreflightItem
	add := func(id, title, status, detail string, offline bool) {
		items = append(items, PreflightItem{id, title, status, detail, offline})
	}

	switch {
	case trialUntil != 0:
		add("trial", "网络试用", "fail", "有未确认的网络试用，请先确认或回退", true)
	default:
		add("trial", "网络试用", "ok", "没有待确认的变更", true)
	}

	switch {
	case now.Year() < 2025:
		add("clock", "时钟", "fail", "系统时间无效，隧道和证书会失败。请连接 Mac 或蜂窝网络对时", true)
	case f.NTPSynced != nil && *f.NTPSynced:
		add("clock", "时钟", "ok", "已与网络时间同步", true)
	default:
		add("clock", "时钟", "warn", "未与网络时间同步，依赖 Mac 对时。无电池时钟断电后会丢失", true)
	}

	reg := strings.ToLower(st.RegistrationState)
	switch {
	case st.ModemState == "failed" || st.ModemState == "unknown":
		reason := st.ModemFailedReason
		if reason == "" {
			reason = "基带未就绪"
		}
		add("sim", "SIM 与注册", "fail", reason, true)
	case st.ICCID == "" && st.SIMKey == "":
		add("sim", "SIM 与注册", "fail", "未读到 SIM", true)
	case reg == "home" || reg == "roaming":
		add("sim", "SIM 与注册", "ok", "已注册 "+firstNonEmpty(st.OperatorName, st.SIMOperatorName, reg), true)
	default:
		add("sim", "SIM 与注册", "warn", "尚未注册网络（"+firstNonEmpty(reg, "未知")+"），短信可能延迟", true)
	}

	switch {
	case reg == "roaming" && st.DataRoaming:
		add("roaming", "漫游", "warn", "正在漫游且允许数据漫游，可能产生高额费用", false)
	case reg == "roaming":
		add("roaming", "漫游", "ok", "正在漫游，数据漫游已关闭", false)
	case st.DataRoaming:
		add("roaming", "漫游", "warn", "出境前建议关闭数据漫游", false)
	default:
		add("roaming", "漫游", "ok", "数据漫游已关闭", false)
	}

	switch {
	case cfg.AirplaneMode:
		add("data", "蜂窝数据", "warn", "飞行模式开启，无法收短信和联网", true)
	case cfg.UserDisabledData:
		add("data", "蜂窝数据", "warn", "数据已关闭。短信可收，推送需等待其他网络", false)
	case st.DataEnabled && st.CellularReachable != nil && *st.CellularReachable:
		add("data", "蜂窝数据", "ok", "蜂窝直连已验证", false)
	case st.DataEnabled:
		add("data", "蜂窝数据", "unknown", "已拨号，直连探测尚未完成", false)
	default:
		add("data", "蜂窝数据", "warn", "允许数据但尚未拨号", false)
	}

	switch f.HotspotKeyMgmt {
	case "":
		add("hotspot", "热点加密", "unknown", "无法读取热点配置", true)
	case "none":
		add("hotspot", "热点加密", "fail", "热点未设密码，任何人都可连接", true)
	default:
		add("hotspot", "热点加密", "ok", "热点已加密（"+f.HotspotKeyMgmt+"）", true)
	}

	switch {
	case len(cfg.WebPIN) < 6:
		add("access", "管理保护", "warn", "管理 PIN 少于 6 位，建议加长", true)
	case st.SSHWeakPasswordWarn:
		add("access", "管理保护", "warn", "SSH 允许 root 密码登录，热点用户可绕开 PIN", true)
	default:
		add("access", "管理保护", "ok", "PIN 与 SSH 设置正常", true)
	}

	switch {
	case st.ArchiveError != "":
		add("sms", "短信归档", "fail", st.ArchiveError, true)
	case f.FailedDelivery > 0:
		add("sms", "短信归档", "warn", fmt.Sprintf("%d 条推送失败，请检查推送地址", f.FailedDelivery), false)
	case f.PendingDelivery > 0:
		add("sms", "短信归档", "warn", fmt.Sprintf("%d 条推送等待联网", f.PendingDelivery), false)
	case cfg.WebhookURL == "":
		add("sms", "短信归档", "ok", "归档正常，未配置推送", true)
	default:
		add("sms", "短信归档", "ok", "归档与推送正常", true)
	}

	switch {
	case f.FreeBytes < 0:
		add("storage", "存储空间", "unknown", "无法读取剩余空间", true)
	case f.FreeBytes < 200<<20:
		add("storage", "存储空间", "fail", fmt.Sprintf("仅剩 %d MB，归档可能写入失败", f.FreeBytes>>20), true)
	case f.FreeBytes < 1<<30:
		add("storage", "存储空间", "warn", fmt.Sprintf("剩余 %d MB", f.FreeBytes>>20), true)
	default:
		add("storage", "存储空间", "ok", fmt.Sprintf("剩余 %.1f GB", float64(f.FreeBytes)/(1<<30)), true)
	}

	switch {
	case !st.WGConfigured:
		add("home", "回家隧道", "ok", "未配置，跳过", false)
	case !st.WGActive:
		add("home", "回家隧道", "warn", "已配置但未启用", false)
	case st.HomeReachable == nil:
		add("home", "回家隧道", "unknown", "隧道已启用，家庭探测尚未完成", false)
	case *st.HomeReachable:
		add("home", "回家隧道", "ok", "家庭地址可达", false)
	default:
		add("home", "回家隧道", "warn", "隧道已启用，家庭地址未响应", false)
	}

	apn := strings.TrimSpace(st.APN)
	apnUnset := apn == "" || apn == "未配置"
	switch {
	case apnUnset && !st.DataEnabled && !cfg.UserDisabledData && !cfg.AirplaneMode && st.ModemState != "failed":
		add("apn", "APN", "warn", "未拨号且未设置 APN。部分境外或物联网卡需要手动设置", false)
	case apnUnset:
		add("apn", "APN", "ok", "使用运营商默认 APN", false)
	default:
		add("apn", "APN", "ok", "APN "+apn, false)
	}

	switch {
	case st.Temperature != nil && *st.Temperature >= 75:
		add("power", "供电与温度", "warn", fmt.Sprintf("温度 %.0f °C，注意散热，避免放在密闭包内", *st.Temperature), true)
	case st.PowerSource == "power_bank" && st.Voltage != nil && *st.Voltage < 4.6:
		add("power", "供电与温度", "warn", fmt.Sprintf("充电宝供电电压 %.2f V 偏低，可能导致断流或重启", *st.Voltage), true)
	case st.Temperature == nil && st.Voltage == nil:
		add("power", "供电与温度", "unknown", "系统未提供温度或电压读数", true)
	default:
		add("power", "供电与温度", "ok", "温度与供电正常", true)
	}

	switch {
	case cfg.UserDisabledData || cfg.AirplaneMode:
		add("traffic", "流量统计", "ok", "当前未启用蜂窝数据", false)
	case st.TrafficWarning != "":
		add("traffic", "流量统计", "warn", st.TrafficWarning, false)
	default:
		add("traffic", "流量统计", "ok", "按 "+firstNonEmpty(st.TrafficSource, "设备")+" 计数", false)
	}

	ready := true
	for _, it := range items {
		ready = ready && it.Status != "fail"
	}
	return PreflightReport{CheckedAt: now.Unix(), Ready: ready, Items: items}
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func (s *Server) gatherPreflight(ctx context.Context) preflightFacts {
	f := preflightFacts{FreeBytes: -1}
	r := s.Controller.Runner
	if out, err := r.Run(ctx, "timedatectl", "show", "-p", "NTPSynchronized", "--value"); err == nil {
		v := strings.TrimSpace(out) == "yes"
		f.NTPSynced = &v
	}
	if out, err := r.Run(ctx, "nmcli", "-c", "no", "-g", "802-11-wireless-security.key-mgmt", "con", "show", "WIFI"); err == nil {
		f.HotspotKeyMgmt = strings.TrimSpace(out)
		if f.HotspotKeyMgmt == "" {
			f.HotspotKeyMgmt = "none"
		}
	}
	var fs syscall.Statfs_t
	if syscall.Statfs("/opt/mysticks", &fs) == nil || syscall.Statfs("/", &fs) == nil {
		f.FreeBytes = int64(fs.Bavail) * int64(fs.Bsize)
	}
	if s.SMS != nil {
		for _, m := range s.SMS.List() {
			switch m.Delivery {
			case "failed":
				f.FailedDelivery++
			case "pending":
				f.PendingDelivery++
			}
		}
	}
	return f
}

func (s *Server) handlePreflight(w http.ResponseWriter, r *http.Request) {
	if s.feed == nil {
		writeError(w, 503, "采集未启动")
		return
	}
	select {
	case <-s.feed.ready:
	case <-time.After(2200 * time.Millisecond):
		writeError(w, 503, "采集中")
		return
	}
	s.feed.viewed()
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	cfg := AgentConfig{}
	if s.Config != nil {
		cfg = s.Config.Get()
	}
	writeJSON(w, http.StatusOK, Preflight(s.feed.get(), cfg, s.Controller.trial.until(), s.gatherPreflight(ctx), time.Now()))
}
