package agent

import (
	_ "embed"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

//go:embed web/index.html
var embeddedWebUI []byte

type Server struct {
	Collector  *Collector
	Controller *Controller
	Config     *ConfigStore
	SMS        *SMSStore
	Traffic    *TrafficTracker
	StartedAt  time.Time
	SOCKS5Port int
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", s.handleWebUI)
	mux.HandleFunc("/healthz", s.handleHealth)
	mux.HandleFunc("/api/v1/version", s.handleHealth)
	mux.HandleFunc("/api/v1/auth/verify", s.handleAuthVerify)
	mux.HandleFunc("/api/v1/auth/pin", s.handleAuthPIN)
	mux.HandleFunc("/api/v1/status", s.handleStatus)
	mux.HandleFunc("/api/v1/system/time", s.handleSystemTime)
	mux.HandleFunc("/api/v1/system/flash-guard", s.handleFlashGuard)
	mux.HandleFunc("/api/v1/system/leds", s.handleLEDs)
	mux.HandleFunc("/api/v1/system/reboot", s.handleReboot)
	mux.HandleFunc("/api/v1/traffic/reset", s.handleTrafficReset)
	mux.HandleFunc("/api/v1/wifi/hotspot", s.handleHotspot)
	mux.HandleFunc("/api/v1/wifi/scan", s.handleWiFiScan)
	mux.HandleFunc("/api/v1/wifi/connect", s.handleWiFiConnect)
	mux.HandleFunc("/api/v1/routes/home", s.handleHomeRoutes)
	mux.HandleFunc("/api/v1/vpn/wireguard", s.handleWireGuard)
	mux.HandleFunc("/api/v1/work-mode", s.handleWorkMode)
	mux.HandleFunc("/api/v1/network/speedtest", s.handleSpeedTest)
	mux.HandleFunc("/api/v1/sim/switch", s.handleSIMSwitch)
	mux.HandleFunc("/api/v1/usb/protocol", s.handleUSBProtocol)
	mux.HandleFunc("/api/v1/modem/apn", s.handleAPN)
	mux.HandleFunc("/api/v1/modem/airplane", s.handleAirplane)
	mux.HandleFunc("/api/v1/modem/data", s.handleCellularData)
	mux.HandleFunc("/api/v1/modem/roaming", s.handleDataRoaming)
	mux.HandleFunc("/api/v1/modem/radio", s.handleRadioPolicy)
	mux.HandleFunc("/api/v1/modem/reset", s.handleModemReset)
	mux.HandleFunc("/api/v1/sms/send", s.handleSendSMS)
	mux.HandleFunc("/api/v1/sms/delete", s.handleDeleteSMS)
	mux.HandleFunc("/api/v1/sms/archive", s.handleSMSArchive)
	mux.HandleFunc("/api/v1/sms/webhook", s.handleSMSWebhook)
	mux.HandleFunc("/api/v1/voice/dial", s.handleVoiceDial)
	mux.HandleFunc("/api/v1/voice/accept", s.handleVoiceAccept)
	mux.HandleFunc("/api/v1/voice/hangup", s.handleVoiceHangup)
	mux.HandleFunc("/api/v1/voice/dtmf", s.handleVoiceDTMF)
	mux.HandleFunc("/api/v1/voice/clear", s.handleVoiceClear)
	mux.HandleFunc("/api/v1/euicc/info", s.handleEUICCInfo)
	mux.HandleFunc("/api/v1/euicc/download", s.handleEUICCDownload)
	mux.HandleFunc("/api/v1/euicc/profile", s.handleEUICCProfile)
	mux.HandleFunc("/api/v1/socks5", s.handleSOCKS5)
	mux.HandleFunc("/api/v1/diagnostics", s.handleDiagnostics)
	mux.HandleFunc("/api/v1/logs", s.handleSystemLogs)
	return localOnlyMiddleware(s.requestLogMiddleware(s.pinAuthMiddleware(mux)))
}

type statusCaptureWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusCaptureWriter) WriteHeader(code int) {
	w.status = code
	w.ResponseWriter.WriteHeader(code)
}

func (s *Server) requestLogMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			next.ServeHTTP(w, r)
			return
		}
		start := time.Now()
		cw := &statusCaptureWriter{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(cw, r)
		log.Printf("[api] %s %s from=%s status=%d dur=%dms", r.Method, r.URL.Path, r.RemoteAddr, cw.status, time.Since(start).Milliseconds())
	})
}

func (s *Server) handleSystemLogs(w http.ResponseWriter, r *http.Request) {
	out, err := s.Controller.Runner.Run(
		r.Context(),
		"sh", "-c",
		"echo '=== stickd (mysticks-agent) ==='; journalctl -u mysticks-agent -n 45 --no-pager 2>/dev/null || true; "+
			"echo '\n=== WireGuard (mysticks-wg-home) ==='; journalctl -u mysticks-wg-home -n 25 --no-pager 2>/dev/null || true; "+
			"echo '\n=== ModemManager ==='; journalctl -u ModemManager -n 30 --no-pager 2>/dev/null || true",
	)
	if err != nil && strings.TrimSpace(out) == "" {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"output": out})
}

func (s *Server) handleWebUI(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(embeddedWebUI)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	host, _ := os.Hostname()
	writeJSON(w, http.StatusOK, HealthResponse{
		Status:          "ok",
		AgentVersion:    AgentVersion,
		ProtocolVersion: ProtocolVersion,
		SHA256:          BinarySHA256,
		Hostname:        host,
		UptimeSeconds:   int64(time.Since(s.StartedAt).Seconds()),
		Capabilities:    DefaultCapabilities(),
	})
}

func (s *Server) handleAuthVerify(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PIN string `json:"pin"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	expected := ""
	if s.Config != nil {
		expected = s.Config.Get().WebPIN
	}
	if expected == "" || strings.TrimSpace(req.PIN) == expected {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		return
	}
	writeError(w, http.StatusUnauthorized, "PIN 码错误")
}

func (s *Server) handleAuthPIN(w http.ResponseWriter, r *http.Request) {
	if s.Config == nil {
		writeError(w, http.StatusInternalServerError, "配置存储未初始化")
		return
	}
	if r.Method == http.MethodGet {
		writeJSON(w, http.StatusOK, map[string]any{"pin": s.Config.Get().WebPIN})
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "GET/POST required")
		return
	}
	var req struct {
		PIN string `json:"pin"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	p := strings.TrimSpace(req.PIN)
	if len(p) < 4 || len(p) > 16 {
		writeError(w, http.StatusBadRequest, "PIN 长度需为 4~16 位")
		return
	}
	if err := s.Config.Update(func(c *AgentConfig) { c.WebPIN = p }); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "pin": p})
}

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
	socksRunning := s.Controller.Socks != nil && s.Controller.Socks.IsRunning()
	snap := s.Collector.Collect(r.Context(), socksRunning, s.SOCKS5Port)
	writeJSON(w, http.StatusOK, snap)
}

func (s *Server) handleSystemTime(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Unix  int64 `json:"unix"`
		Force bool  `json:"force"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	drift, updated, err := s.Controller.SyncSystemTime(r.Context(), req.Unix, req.Force)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "drift_seconds": drift, "updated": updated, "now_unix": time.Now().Unix()})
}

func (s *Server) handleFlashGuard(w http.ResponseWriter, r *http.Request) {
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
	if err := s.Controller.SetFlashGuard(r.Context(), req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "enabled": IsFlashGuardEnabled()})
}

func (s *Server) handleLEDs(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Muted bool `json:"muted"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetLEDsMuted(req.Muted); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "leds_muted": ReadLEDsMuted()})
}

func (s *Server) handleReboot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	if s.Traffic != nil {
		s.Traffic.Flush()
	}
	if err := s.Controller.RebootStick(r.Context()); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleTrafficReset(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	if s.Traffic == nil {
		writeError(w, http.StatusInternalServerError, "流量统计未初始化")
		return
	}
	rec := s.Traffic.ResetMonthly()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "record": rec})
}

func (s *Server) handleWorkMode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Mode string `json:"mode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetWorkMode(r.Context(), req.Mode); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "mode": req.Mode})
}

func (s *Server) handleSpeedTest(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Region string `json:"region"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	res, err := s.Controller.RunSpeedTest(r.Context(), req.Region)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleCellularData(w http.ResponseWriter, r *http.Request) {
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
	if err := s.Controller.SetCellularData(r.Context(), req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "enabled": req.Enabled})
}

func (s *Server) handleDataRoaming(w http.ResponseWriter, r *http.Request) {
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
	if err := s.Controller.SetDataRoaming(r.Context(), req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "enabled": req.Enabled})
}

func (s *Server) handleRadioPolicy(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		AllowedMode string   `json:"allowed_mode"`
		Bands       []string `json:"bands"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetRadioPolicy(r.Context(), req.AllowedMode, req.Bands); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleModemReset(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	if err := s.Controller.SoftResetModem(r.Context()); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleHotspot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Enabled  *bool  `json:"enabled"`
		SSID     string `json:"ssid"`
		Password string `json:"password"`
		Channel  int    `json:"channel"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.SSID != "" {
		if err := s.Controller.UpdateHotspot(r.Context(), req.SSID, req.Password, req.Channel); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	} else if req.Enabled != nil {
		if err := s.Controller.SetHotspotEnabled(r.Context(), *req.Enabled); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleWiFiScan(w http.ResponseWriter, r *http.Request) {
	nets, err := s.Controller.ScanWiFi(r.Context())
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"networks": nets})
}

func (s *Server) handleWiFiConnect(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		SSID     string `json:"ssid"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.ConnectWiFiSTA(r.Context(), req.SSID, req.Password); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleHomeRoutes(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Subnets         []string `json:"subnets"`
		Mode            string   `json:"mode"` // "split" | "full"
		HomeDNSServer   string   `json:"home_dns_server"`
		HomeDNSSuffixes []string `json:"home_dns_suffixes"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.ApplyHomeRoutes(r.Context(), req.Subnets, req.Mode, req.HomeDNSServer, req.HomeDNSSuffixes); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleWireGuard(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		inst, conf, act := WireGuardState(r.Context(), s.Controller.Runner)
		writeJSON(w, http.StatusOK, map[string]any{
			"installed":       inst,
			"configured":      conf,
			"active":          act,
			"egress_mode":     ReadWireGuardEgressMode(act),
			"config_redacted": ReadRedactedWireGuardConfig(),
		})
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "GET/POST required")
		return
	}
	var req struct {
		Config        *string  `json:"config"`
		Enabled       *bool    `json:"enabled"`
		EgressMode    *string  `json:"egress_mode"`
		HomeSubnets   []string `json:"home_subnets"`
		HomeDNSServer string   `json:"home_dns_server"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.Config != nil {
		if err := s.Controller.SaveWireGuardConfig(*req.Config); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
	}
	if req.EgressMode != nil && strings.TrimSpace(*req.EgressMode) != "" {
		if err := s.Controller.SetWireGuardEgressMode(r.Context(), *req.EgressMode, req.HomeSubnets, req.HomeDNSServer); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	} else if req.Enabled != nil {
		if err := s.Controller.SetWireGuardEnabled(r.Context(), *req.Enabled); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	}
	inst, conf, act := WireGuardState(r.Context(), s.Controller.Runner)
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":              true,
		"installed":       inst,
		"configured":      conf,
		"active":          act,
		"egress_mode":     ReadWireGuardEgressMode(act),
		"config_redacted": ReadRedactedWireGuardConfig(),
	})
}

func (s *Server) handleSIMSwitch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Slot int `json:"slot"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SwitchSIMSlot(r.Context(), req.Slot); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleUSBProtocol(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Protocol string `json:"protocol"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SwitchUSBProtocol(r.Context(), req.Protocol); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleAPN(w http.ResponseWriter, r *http.Request) {
	var req struct {
		APN string `json:"apn"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetAPN(r.Context(), req.APN); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleAirplane(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetAirplane(r.Context(), req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleSendSMS(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Number string `json:"number"`
		Text   string `json:"text"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	smsID, err := s.Controller.SendSMS(r.Context(), req.Number, req.Text)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if s.SMS != nil {
		s.SMS.RecordSent(smsID, req.Number, req.Text)
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "id": smsID})
}

func (s *Server) handleDeleteSMS(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		ID  string `json:"id"`
		Key string `json:"key"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.ID != "" {
		_ = s.Controller.DeleteModemSMS(r.Context(), req.ID)
	}
	if s.SMS != nil {
		s.SMS.Delete(req.Key, req.ID)
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleVoiceDial(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Number string `json:"number"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	callID, err := s.Controller.DialCall(r.Context(), req.Number)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "id": callID})
}

func (s *Server) handleVoiceAccept(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.AcceptCall(r.Context(), req.ID); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleVoiceHangup(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		ID string `json:"id"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if err := s.Controller.HangupCall(r.Context(), req.ID); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleVoiceDTMF(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		ID   string `json:"id"`
		DTMF string `json:"dtmf"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SendDTMF(r.Context(), req.ID, req.DTMF); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleVoiceClear(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	_ = s.Controller.ClearTerminatedCalls(r.Context())
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleSMSArchive(w http.ResponseWriter, r *http.Request) {
	if s.SMS == nil {
		writeJSON(w, http.StatusOK, map[string]any{"items": []ArchivedSMS{}})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": s.SMS.List()})
}

func (s *Server) handleSMSWebhook(w http.ResponseWriter, r *http.Request) {
	if s.Config == nil {
		writeError(w, http.StatusInternalServerError, "配置存储未初始化")
		return
	}
	if r.Method == http.MethodGet {
		cfg := s.Config.Get()
		writeJSON(w, http.StatusOK, map[string]any{
			"webhook_url":          cfg.WebhookURL,
			"webhook_kind":         cfg.WebhookKind,
			"auto_clean_sim_slots": cfg.AutoCleanSIMSlots,
		})
		return
	}
	var req struct {
		WebhookURL        string `json:"webhook_url"`
		WebhookKind       string `json:"webhook_kind"`
		AutoCleanSIMSlots bool   `json:"auto_clean_sim_slots"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	err := s.Config.Update(func(c *AgentConfig) {
		c.WebhookURL = strings.TrimSpace(req.WebhookURL)
		if req.WebhookKind != "" {
			c.WebhookKind = req.WebhookKind
		}
		c.AutoCleanSIMSlots = req.AutoCleanSIMSlots
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleEUICCInfo(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.Controller.GetEUICCInfo(r.Context()))
}

func (s *Server) handleEUICCDownload(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ActivationCode string `json:"activation_code"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	out, err := s.Controller.DownloadEUICCProfile(r.Context(), req.ActivationCode)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error()+": "+out)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "output": out})
}

func (s *Server) handleEUICCProfile(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Action string `json:"action"`
		ICCID  string `json:"iccid"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	out, err := s.Controller.ManageEUICCProfile(r.Context(), req.Action, req.ICCID)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error()+": "+out)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "output": out})
}

func (s *Server) handleSOCKS5(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetSOCKS5(req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "running": s.Controller.Socks.IsRunning(), "port": s.SOCKS5Port})
}

func (s *Server) handleDiagnostics(w http.ResponseWriter, r *http.Request) {
	preset := r.URL.Query().Get("preset")
	out, err := s.Controller.RunDiagnostic(r.Context(), preset)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"output": out})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]any{"error": msg})
}
