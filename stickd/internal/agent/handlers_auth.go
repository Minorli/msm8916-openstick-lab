package agent

import (
	"encoding/json"
	"net/http"
	"strings"
)

func (s *Server) handleAuthVerify(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PIN string `json:"pin"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	expected := ""
	if s.Config != nil {
		expected = s.Config.Get().WebPIN
	}
	ip := clientIP(r.RemoteAddr).String()
	if wait := s.attempts.blocked(ip); wait > 0 {
		retryAfter(w, wait)
		return
	}
	if secretEqual(strings.TrimSpace(req.PIN), expected) {
		s.attempts.succeed(ip)
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
		return
	}
	s.attempts.fail(ip)
	writeError(w, http.StatusUnauthorized, "PIN 码错误")
}

func (s *Server) handleAuthPIN(w http.ResponseWriter, r *http.Request) {
	if s.Config == nil {
		writeError(w, http.StatusInternalServerError, "配置存储未初始化")
		return
	}
	if r.Method == http.MethodGet {
		cfg := s.Config.Get()
		writeJSON(w, http.StatusOK, map[string]any{"pin": cfg.WebPIN, "token": cfg.DeviceToken})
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

// handleAuthToken replaces the device token. Other Macs that cached the old
// token fall back to the ADB loopback, which needs none, and read the new one.
func (s *Server) handleAuthToken(w http.ResponseWriter, r *http.Request) {
	if s.Config == nil {
		writeError(w, http.StatusInternalServerError, "配置存储未初始化")
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "需要 POST")
		return
	}
	token := generateToken()
	if len(token) < 32 {
		writeError(w, http.StatusInternalServerError, "无法生成令牌")
		return
	}
	if err := s.Config.Update(func(c *AgentConfig) { c.DeviceToken = token }); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "token": token})
}
