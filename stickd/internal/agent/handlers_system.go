package agent

import (
	"encoding/json"
	"net/http"
	"strings"
	"time"
)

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

func (s *Server) handleStatus(w http.ResponseWriter, r *http.Request) {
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
	isBackground := r.URL.Query().Get("bg") == "1"
	if !isBackground {
		wasIdle := time.Since(s.feed.lastViewed()) > time.Minute
		s.feed.viewed()
		if wasIdle {
			select {
			case s.feed.refresh <- struct{}{}:
			default:
			}
		}
	}
	snap := s.feed.get()
	snap.SystemTimeUnix = time.Now().Unix()
	snap.Events = s.Controller.timeline.list()
	snap.TrialUntil = s.Controller.trial.until()
	snap.ArchiveRevision, snap.SMSArchiveCount = s.SMS.stats()
	if !trusted(r) {
		snap.ICCID = ""
		snap.IMSI = ""
		snap.IMEI = ""
		snap.OwnNumber = ""
		// The key is an unsalted ICCID digest. Browsers do not need it.
		snap.SIMKey = ""
	}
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
	if err := s.Config.Update(func(cfg *AgentConfig) { cfg.LEDsMuted = &req.Muted }); err != nil {
		writeError(w, 500, "指示灯策略保存失败")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "leds_muted": ReadLEDsMuted()})
}

func (s *Server) handleReboot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	s.Shutdown()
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
	rec, err := s.Traffic.reset()
	if err != nil {
		writeError(w, 500, "清零未保存")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "record": rec})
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
