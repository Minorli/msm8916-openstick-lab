package agent

import (
	"encoding/json"
	"errors"
	"net/http"
	"sort"
	"strings"
	"time"
)

func (s *Server) handleSendSMS(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Number string `json:"number"`
		Text   string `json:"text"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	key := r.Header.Get("Idempotency-Key")
	if key == "" || len(key) > 128 {
		writeError(w, 400, "缺少有效操作编号，请更新客户端")
		return
	}
	if strings.TrimSpace(strings.ReplaceAll(req.Number, "'", "")) == "" || strings.TrimSpace(req.Text) == "" {
		writeError(w, 400, "号码和短信内容不能为空")
		return
	}
	smsID, err := s.once(key, "sms", req, func() (string, error) {
		id, err := s.Controller.SendSMS(r.Context(), req.Number, req.Text)
		if err != nil {
			return "", err
		}
		if s.SMS != nil && s.Collector != nil {
			ctx := r.Context()
			msg := LiveSMSItem{ID: id, Number: req.Number, Text: req.Text, Timestamp: time.Now().UTC().Format(time.RFC3339), State: "sent"}
			if out, e := s.Collector.Runner.Run(ctx, "mmcli", "--sms="+id, "-J"); e == nil {
				if live, ok := ParseMMCLISMSJSON(id, out); ok && live.State == "sent" {
					msg = live
				}
			}
			if _, err = s.SMS.merge([]LiveSMSItem{msg}, s.Collector.currentSIM(ctx), AgentConfig{}); err != nil {
				return "", err
			}
		}
		return id, nil
	})
	if err != nil {
		var sure definiteError
		if errors.As(err, &sure) {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeError(w, http.StatusInternalServerError, err.Error())
		return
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
	if s.SMS == nil || req.Key == "" {
		writeError(w, 400, "请从归档选择短信")
		return
	}
	msg, found := s.SMS.find(req.Key)
	if !found {
		writeError(w, 404, "归档不存在")
		return
	}
	if req.ID != "" {
		if req.ID != msg.ID || s.Collector == nil || s.Collector.deleteVerified(r.Context(), s.Controller, msg) != nil {
			writeError(w, 409, "设备短信已变化或不在线，归档已保留。可单独删除归档")
			return
		}
	}
	if err := s.SMS.remove(req.Key, ""); err != nil {
		writeError(w, 500, "删除归档失败")
		return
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
	callID, err := s.once(r.Header.Get("Idempotency-Key"), "dial", req, func() (string, error) { return s.Controller.DialCall(r.Context(), req.Number) })
	if err != nil {
		var sure definiteError
		if errors.As(err, &sure) {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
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
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, 400, "无效请求")
		return
	}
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
	if s.SMS.loadErr != nil {
		writeError(w, 503, "无法读取短信归档，原始文件已保留")
		return
	}
	revision, items := s.SMS.snapshot()
	for i, j := 0, len(items)-1; i < j; i, j = i+1, j-1 {
		items[i], items[j] = items[j], items[i]
	}
	sort.SliceStable(items, func(i, j int) bool { return stamp(items[i]).After(stamp(items[j])) })
	writeJSON(w, 200, map[string]any{"items": items, "revision": revision})
}

func (s *Server) handleSMSWebhook(w http.ResponseWriter, r *http.Request) {
	if s.Config == nil {
		writeError(w, http.StatusInternalServerError, "配置存储未初始化")
		return
	}
	if r.Method == http.MethodGet {
		cfg := s.Config.Get()
		writeJSON(w, http.StatusOK, map[string]any{
			"webhook_filter":       cfg.WebhookFilter,
			"webhook_url":          cfg.WebhookURL,
			"webhook_kind":         cfg.WebhookKind,
			"auto_clean_sim_slots": cfg.AutoCleanSIMSlots,
		})
		return
	}
	var req struct {
		WebhookFilter     string `json:"webhook_filter"`
		WebhookURL        string `json:"webhook_url"`
		WebhookKind       string `json:"webhook_kind"`
		AutoCleanSIMSlots bool   `json:"auto_clean_sim_slots"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := ValidateWebhook(req.WebhookURL, req.WebhookKind); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	err := s.Config.Update(func(c *AgentConfig) {
		c.WebhookURL = strings.TrimSpace(req.WebhookURL)
		c.WebhookFilter = strings.TrimSpace(req.WebhookFilter)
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
