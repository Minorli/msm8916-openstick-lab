package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	SMSArchivePath    = "/opt/mysticks/data/sms.json"
	TrafficRecordPath = "/opt/mysticks/data/traffic.json"
	MaxArchivedSMS    = 500
)

type ArchivedSMS struct {
	Key       string `json:"key"` // dedup key: number|timestamp|text
	ID        string `json:"id"`
	Number    string `json:"number"`
	Text      string `json:"text"`
	Timestamp string `json:"timestamp"`
	State     string `json:"state"`
	OTP       string `json:"otp,omitempty"`
	SavedAt   string `json:"saved_at"`
}

type SMSStore struct {
	mu    sync.RWMutex
	path  string
	items []ArchivedSMS
	seen  map[string]bool
}

func NewSMSStore(path string) *SMSStore {
	if path == "" {
		path = SMSArchivePath
	}
	st := &SMSStore{path: path, seen: map[string]bool{}}
	st.load()
	return st
}

func (s *SMSStore) load() {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := os.ReadFile(s.path)
	if err != nil {
		return
	}
	var list []ArchivedSMS
	if err := json.Unmarshal(data, &list); err == nil {
		s.items = list
		for _, it := range list {
			s.seen[it.Key] = true
		}
	}
}

func (s *SMSStore) List() []ArchivedSMS {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]ArchivedSMS, len(s.items))
	copy(out, s.items)
	return out
}

// MergeLive adds newly observed SMS items, persists atomically, and returns ONLY the newly arrived incoming items.
func (s *SMSStore) MergeLive(live []LiveSMSItem) []ArchivedSMS {
	s.mu.Lock()
	defer s.mu.Unlock()
	var newlyAdded []ArchivedSMS
	changed := false
	for _, it := range live {
		key := it.Number + "|" + it.Timestamp + "|" + it.Text
		if s.seen[key] {
			continue
		}
		s.seen[key] = true
		rec := ArchivedSMS{
			Key:       key,
			ID:        it.ID,
			Number:    it.Number,
			Text:      it.Text,
			Timestamp: it.Timestamp,
			State:     it.State,
			OTP:       ExtractOTP(it.Text),
			SavedAt:   time.Now().UTC().Format(time.RFC3339),
		}
		s.items = append(s.items, rec)
		changed = true
		if strings.ToLower(it.State) != "sent" {
			newlyAdded = append(newlyAdded, rec)
		}
	}
	if len(s.items) > MaxArchivedSMS {
		drop := len(s.items) - MaxArchivedSMS
		for _, old := range s.items[:drop] {
			delete(s.seen, old.Key)
		}
		s.items = s.items[drop:]
		changed = true
	}
	if changed {
		_ = s.saveLocked()
	}
	return newlyAdded
}

// RecordSent persists an outgoing SMS immediately so it survives across polls and restarts.
func (s *SMSStore) RecordSent(id, number, text string) {
	ts := time.Now().UTC().Format(time.RFC3339)
	s.MergeLive([]LiveSMSItem{{
		ID:        id,
		Number:    strings.TrimSpace(number),
		Text:      strings.TrimSpace(text),
		Timestamp: ts,
		State:     "sent",
	}})
}

// Delete removes archived SMS entries matching key or modem SMS id.
func (s *SMSStore) Delete(key, id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	kept := make([]ArchivedSMS, 0, len(s.items))
	removed := false
	for _, it := range s.items {
		if (key != "" && it.Key == key) || (id != "" && it.ID == id) {
			delete(s.seen, it.Key)
			removed = true
			continue
		}
		kept = append(kept, it)
	}
	if removed {
		s.items = kept
		_ = s.saveLocked()
	}
	return removed
}

func (s *SMSStore) saveLocked() error {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(s.items, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

var otpPattern = regexp.MustCompile(`(?:^|[^0-9])(\d{4,8})(?:[^0-9]|$)`)

func ExtractOTP(text string) string {
	lower := strings.ToLower(text)
	hasKeyword := false
	for _, kw := range []string{"验证码", "校验码", "动态码", "code", "otp", "pin"} {
		if strings.Contains(lower, kw) {
			hasKeyword = true
			break
		}
	}
	if !hasKeyword {
		return ""
	}
	m := otpPattern.FindStringSubmatch(text)
	if len(m) >= 2 {
		return m[1]
	}
	return ""
}

// ForwardWebhook sends an incoming SMS alert to Bark, Telegram, or a generic JSON HTTP endpoint.
func ForwardWebhook(ctx context.Context, cfg AgentConfig, msg ArchivedSMS) error {
	target := strings.TrimSpace(cfg.WebhookURL)
	if target == "" {
		return nil
	}
	client := &http.Client{Timeout: 8 * time.Second}
	title := fmt.Sprintf("MySticks 短信 (%s)", msg.Number)
	if msg.OTP != "" {
		title = fmt.Sprintf("验证码 %s (%s)", msg.OTP, msg.Number)
	}

	switch strings.ToLower(cfg.WebhookKind) {
	case "bark":
		base := strings.TrimRight(target, "/")
		full := fmt.Sprintf("%s/%s/%s", base, url.PathEscape(title), url.PathEscape(msg.Text))
		if msg.OTP != "" {
			full += "?copy=" + url.QueryEscape(msg.OTP) + "&autoCopy=1"
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, full, nil)
		if err != nil {
			return err
		}
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		return nil
	default:
		payload, _ := json.Marshal(map[string]any{
			"title":     title,
			"number":    msg.Number,
			"text":      msg.Text,
			"otp":       msg.OTP,
			"timestamp": msg.Timestamp,
		})
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, target, bytes.NewReader(payload))
		if err != nil {
			return err
		}
		req.Header.Set("Content-Type", "application/json")
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		return nil
	}
}

// TrafficTracker persists cumulative monthly wwan0 rx/tx bytes across reboots.
type TrafficRecord struct {
	Month       string `json:"month"` // YYYY-MM
	RxBytes     uint64 `json:"rx_bytes"`
	TxBytes     uint64 `json:"tx_bytes"`
	UpdatedAt   string `json:"updated_at"`
}

type TrafficTracker struct {
	mu          sync.Mutex
	path        string
	rec         TrafficRecord
	lastWWANRx  uint64
	lastWWANTx  uint64
	initialized bool
	lastFlush   time.Time
}

func NewTrafficTracker(path string) *TrafficTracker {
	if path == "" {
		path = TrafficRecordPath
	}
	tt := &TrafficTracker{path: path}
	tt.load()
	return tt
}

func (t *TrafficTracker) load() {
	t.mu.Lock()
	defer t.mu.Unlock()
	curMonth := time.Now().Format("2006-01")
	if data, err := os.ReadFile(t.path); err == nil {
		var r TrafficRecord
		if err := json.Unmarshal(data, &r); err == nil && r.Month == curMonth {
			t.rec = r
			return
		}
	}
	t.rec = TrafficRecord{Month: curMonth}
}

func (t *TrafficTracker) Update(wwanRx, wwanTx uint64, forceFlush bool) TrafficRecord {
	t.mu.Lock()
	defer t.mu.Unlock()
	curMonth := time.Now().Format("2006-01")
	if t.rec.Month != curMonth {
		t.rec = TrafficRecord{Month: curMonth}
	}
	if !t.initialized {
		t.lastWWANRx = wwanRx
		t.lastWWANTx = wwanTx
		t.initialized = true
	} else {
		if wwanRx >= t.lastWWANRx {
			t.rec.RxBytes += wwanRx - t.lastWWANRx
		} else {
			t.rec.RxBytes += wwanRx // interface counter reset
		}
		if wwanTx >= t.lastWWANTx {
			t.rec.TxBytes += wwanTx - t.lastWWANTx
		} else {
			t.rec.TxBytes += wwanTx
		}
		t.lastWWANRx = wwanRx
		t.lastWWANTx = wwanTx
	}
	t.rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339)

	// Flush at most once every 5 minutes to protect eMMC flash
	if forceFlush || time.Since(t.lastFlush) >= 5*time.Minute {
		_ = t.saveLocked()
		t.lastFlush = time.Now()
	}
	return t.rec
}

func (t *TrafficTracker) saveLocked() error {
	if err := os.MkdirAll(filepath.Dir(t.path), 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(t.rec, "", "  ")
	if err != nil {
		return err
	}
	tmp := t.path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, t.path)
}
