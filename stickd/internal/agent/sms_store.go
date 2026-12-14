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

// TrafficTracker persists cumulative monthly and daily (30-day) cellular rx/tx bytes across reboots.
type TrafficRecord struct {
	Month     string              `json:"month"` // YYYY-MM
	RxBytes   uint64              `json:"rx_bytes"`
	TxBytes   uint64              `json:"tx_bytes"`
	Daily     []DailyTrafficEntry `json:"daily,omitempty"`
	UpdatedAt string              `json:"updated_at"`
}

type TrafficTracker struct {
	mu           sync.Mutex
	path         string
	rec          TrafficRecord
	lastWWANRx   uint64
	lastWWANTx   uint64
	dirtyBytes   uint64
	initialized  bool
	lastFlush    time.Time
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
		if err := json.Unmarshal(data, &r); err == nil {
			if r.Month == curMonth {
				t.rec = r
				return
			}
			// New month: keep recent daily history, reset monthly counters
			t.rec = TrafficRecord{Month: curMonth, Daily: r.Daily}
			return
		}
	}
	t.rec = TrafficRecord{Month: curMonth}
}

func (t *TrafficTracker) addDailyLocked(date string, drx, dtx uint64) {
	if drx == 0 && dtx == 0 {
		return
	}
	for i := range t.rec.Daily {
		if t.rec.Daily[i].Date == date {
			t.rec.Daily[i].RxBytes += drx
			t.rec.Daily[i].TxBytes += dtx
			return
		}
	}
	t.rec.Daily = append(t.rec.Daily, DailyTrafficEntry{Date: date, RxBytes: drx, TxBytes: dtx})
	if len(t.rec.Daily) > 30 {
		t.rec.Daily = t.rec.Daily[len(t.rec.Daily)-30:]
	}
}

func (t *TrafficTracker) TodayBytes() (uint64, uint64) {
	t.mu.Lock()
	defer t.mu.Unlock()
	today := time.Now().Format("2006-01-02")
	for _, d := range t.rec.Daily {
		if d.Date == today {
			return d.RxBytes, d.TxBytes
		}
	}
	return 0, 0
}

func (t *TrafficTracker) Flush() {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.rec.Month == "" {
		t.rec.Month = time.Now().Format("2006-01")
	}
	t.rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	_ = t.saveLocked()
	t.dirtyBytes = 0
	t.lastFlush = time.Now()
}

func (t *TrafficTracker) ResetMonthly() TrafficRecord {
	t.mu.Lock()
	defer t.mu.Unlock()
	curMonth := time.Now().Format("2006-01")
	today := time.Now().Format("2006-01-02")
	t.rec.Month = curMonth
	t.rec.RxBytes = 0
	t.rec.TxBytes = 0
	// Also reset today's entry cleanly
	for i := range t.rec.Daily {
		if t.rec.Daily[i].Date == today {
			t.rec.Daily[i].RxBytes = 0
			t.rec.Daily[i].TxBytes = 0
		}
	}
	t.rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	_ = t.saveLocked()
	t.dirtyBytes = 0
	t.lastFlush = time.Now()
	return t.copyLocked()
}

func (t *TrafficTracker) copyLocked() TrafficRecord {
	cp := t.rec
	if len(t.rec.Daily) > 0 {
		cp.Daily = make([]DailyTrafficEntry, len(t.rec.Daily))
		copy(cp.Daily, t.rec.Daily)
	} else {
		cp.Daily = []DailyTrafficEntry{}
	}
	return cp
}

func (t *TrafficTracker) Update(wwanRx, wwanTx uint64, forceFlush bool) TrafficRecord {
	t.mu.Lock()
	defer t.mu.Unlock()
	now := time.Now()
	curMonth := now.Format("2006-01")
	today := now.Format("2006-01-02")
	if t.rec.Month != curMonth {
		t.rec.Month = curMonth
		t.rec.RxBytes = 0
		t.rec.TxBytes = 0
	}
	var drx, dtx uint64
	if !t.initialized {
		t.lastWWANRx = wwanRx
		t.lastWWANTx = wwanTx
		t.initialized = true
		// If this is a fresh record with zero saved bytes but modem already transferred traffic in this boot session,
		// seed it so the user immediately sees accurate session/monthly traffic instead of 0.00 GB.
		if t.rec.RxBytes == 0 && t.rec.TxBytes == 0 && (wwanRx > 0 || wwanTx > 0) {
			drx = wwanRx
			dtx = wwanTx
		}
	} else {
		if wwanRx >= t.lastWWANRx {
			drx = wwanRx - t.lastWWANRx
		} else {
			drx = wwanRx // interface/bearer counter reset
		}
		if wwanTx >= t.lastWWANTx {
			dtx = wwanTx - t.lastWWANTx
		} else {
			dtx = wwanTx
		}
		t.lastWWANRx = wwanRx
		t.lastWWANTx = wwanTx
	}
	if drx > 0 || dtx > 0 {
		t.rec.RxBytes += drx
		t.rec.TxBytes += dtx
		t.addDailyLocked(today, drx, dtx)
		t.dirtyBytes += drx + dtx
	}
	t.rec.UpdatedAt = now.UTC().Format(time.RFC3339)

	// Flush on force, or >=1 MiB accumulated (at most once per 30s), or every 2 minutes if dirty
	shouldFlush := forceFlush ||
		(t.dirtyBytes >= 1<<20 && time.Since(t.lastFlush) >= 30*time.Second) ||
		(t.dirtyBytes > 0 && time.Since(t.lastFlush) >= 2*time.Minute)
	if shouldFlush {
		_ = t.saveLocked()
		t.dirtyBytes = 0
		t.lastFlush = now
	}
	return t.copyLocked()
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
