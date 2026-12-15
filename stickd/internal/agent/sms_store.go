package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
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
	SIM         string `json:"sim,omitempty"`
	Delivery    string `json:"delivery,omitempty"`
	Attempts    int    `json:"attempts,omitempty"`
	RetryAt     int64  `json:"retry_at,omitempty"`
	Destination string `json:"destination,omitempty"`
	Key         string `json:"key"`
	ID          string `json:"id"`
	Number      string `json:"number"`
	Text        string `json:"text"`
	Timestamp   string `json:"timestamp"`
	State       string `json:"state"`
	OTP         string `json:"otp,omitempty"`
	SavedAt     string `json:"saved_at"`
}

type SMSStore struct {
	mu        sync.RWMutex
	path      string
	items     []ArchivedSMS
	loadErr   error
	encrypted bool
	revision  uint64
}

func NewSMSStore(path string) *SMSStore {
	if path == "" {
		path = SMSArchivePath
	}
	s := &SMSStore{path: path}
	s.loadErr = s.load()
	for i := range s.items {
		it := &s.items[i]
		if it.Key == "" || strings.Contains(it.Key, "|") {
			it.Key = smsKey(it.SIM, it.Number, it.Timestamp, it.Text, it.State)
		}
	}
	return s
}

func smsKey(sim, num, ts, body, state string) string {
	return digest(sim, num, ts, body, strings.ToLower(state))
}

func (s *SMSStore) Revision() uint64 { s.mu.RLock(); defer s.mu.RUnlock(); return s.revision }

func (s *SMSStore) stats() (uint64, int) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.revision, len(s.items)
}
func (s *SMSStore) List() []ArchivedSMS { _, items := s.snapshot(); return items }
func (s *SMSStore) snapshot() (uint64, []ArchivedSMS) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]ArchivedSMS, len(s.items))
	copy(out, s.items)
	return s.revision, out
}

func (s *SMSStore) commit(next []ArchivedSMS) error {
	if s.loadErr != nil {
		return s.loadErr
	}
	if err := s.save(next); err != nil {
		return err
	}
	s.items = next
	s.revision++
	return nil
}
func (s *SMSStore) MergeLive(live []LiveSMSItem) []ArchivedSMS {
	added, _ := s.merge(live, "", AgentConfig{})
	return added
}

func (s *SMSStore) merge(live []LiveSMSItem, sim string, cfg AgentConfig) ([]ArchivedSMS, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.loadErr != nil {
		return nil, s.loadErr
	}
	next := append([]ArchivedSMS(nil), s.items...)
	seen := map[string]int{}
	for i, it := range next {
		seen[it.Key] = i
	}
	var added []ArchivedSMS
	changed := false
	for _, it := range live {
		key := smsKey(sim, it.Number, it.Timestamp, it.Text, it.State)
		if i, ok := seen[key]; ok {
			if next[i].ID != it.ID {
				next[i].ID = it.ID
				changed = true
			}
			continue
		}
		legacy := smsKey("", it.Number, it.Timestamp, it.Text, it.State)
		if i, ok := seen[legacy]; ok && next[i].SIM == "" {
			next[i].SIM = sim
			next[i].ID = it.ID
			next[i].Key = key
			seen[key] = i
			changed = true
			continue
		}
		rec := ArchivedSMS{Key: key, SIM: sim, ID: it.ID, Number: it.Number, Text: it.Text, Timestamp: it.Timestamp, State: it.State, OTP: ExtractOTP(it.Text), SavedAt: time.Now().UTC().Format(time.RFC3339)}
		if it.State == "received" {
			if cfg.WebhookURL != "" && matchesFilter(cfg.WebhookFilter, rec) {
				rec.Delivery = "pending"
				rec.Destination = digest(cfg.WebhookKind, cfg.WebhookURL)
			}
			added = append(added, rec)
		}
		seen[key] = len(next)
		next = append(next, rec)
		changed = true
	}
	if !changed {
		return nil, nil
	}
	if len(next) > MaxArchivedSMS {
		// Never evict a pending delivery or a message still on the modem.
		for i := 0; len(next) > MaxArchivedSMS && i < len(next); {
			if next[i].Delivery == "pending" {
				i++
				continue
			}
			active := false
			for _, it := range live {
				if next[i].Key == smsKey(sim, it.Number, it.Timestamp, it.Text, it.State) {
					active = true
					break
				}
			}
			if active {
				i++
				continue
			}
			next = append(next[:i], next[i+1:]...)
		}
	}
	if err := s.commit(next); err != nil {
		return nil, err
	}
	return added, nil
}

func matchesFilter(filter string, item ArchivedSMS) bool {
	if strings.TrimSpace(filter) == "" {
		return true
	}
	for _, token := range strings.FieldsFunc(filter, func(r rune) bool { return r == ',' || r == '，' }) {
		token = strings.ToLower(strings.TrimSpace(token))
		if token == "" {
			continue
		}
		if token == "otp" {
			if item.OTP != "" {
				return true
			}
			continue
		}
		if strings.HasPrefix(token, "from=") {
			if item.Number == strings.TrimSpace(strings.TrimPrefix(token, "from=")) {
				return true
			}
			continue
		}
		if strings.Contains(strings.ToLower(item.Text), token) {
			return true
		}
	}
	return false
}

func (s *SMSStore) RecordSent(id, number, text string) {
	s.MergeLive([]LiveSMSItem{{ID: id, Number: number, Text: text, Timestamp: time.Now().UTC().Format(time.RFC3339), State: "sent"}})
}

func (s *SMSStore) Delete(key, id string) bool { return s.remove(key, id) == nil }
func (s *SMSStore) remove(key, id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	match := -1
	for i, it := range s.items {
		if (key != "" && it.Key == key) || (key == "" && id != "" && it.ID == id) {
			if match >= 0 {
				return fmt.Errorf("短信标识不唯一")
			}
			match = i
		}
	}
	if match < 0 {
		return fmt.Errorf("未找到归档短信")
	}
	next := append([]ArchivedSMS{}, s.items[:match]...)
	next = append(next, s.items[match+1:]...)
	return s.commit(next)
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
	client := &http.Client{Timeout: 8 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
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
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return fmt.Errorf("webhook HTTP %d", resp.StatusCode)
		}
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
		req.Header.Set("Idempotency-Key", msg.Key)
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			return fmt.Errorf("webhook HTTP %d", resp.StatusCode)
		}
		return nil
	}
}

// TrafficTracker persists cumulative monthly and daily (30-day) cellular rx/tx bytes across reboots.
type TrafficRecord struct {
	SIM       string              `json:"sim,omitempty"`
	Boot      string              `json:"boot,omitempty"`
	LastRx    uint64              `json:"last_rx"`
	LastTx    uint64              `json:"last_tx"`
	Baseline  bool                `json:"baseline"`
	Month     string              `json:"month"` // YYYY-MM
	RxBytes   uint64              `json:"rx_bytes"`
	TxBytes   uint64              `json:"tx_bytes"`
	Daily     []DailyTrafficEntry `json:"daily,omitempty"`
	UpdatedAt string              `json:"updated_at"`
}

type TrafficTracker struct {
	mu         sync.Mutex
	path       string
	rec        TrafficRecord
	root       string
	boot       string
	dirtyBytes uint64
	lastFlush  time.Time
	loadErr    error
}

func NewTrafficTracker(path string) *TrafficTracker {
	if path == "" {
		path = TrafficRecordPath
	}
	boot, _ := os.ReadFile("/proc/sys/kernel/random/boot_id")
	t := &TrafficTracker{path: path, root: path, boot: strings.TrimSpace(string(boot))}
	t.loadErr = readJSON(path, &t.rec)
	return t
}

// Keep the original ledger for the first identifiable SIM. Other SIMs get independent files.
func (t *TrafficTracker) selectSIM(sim string) error {
	if sim == "" || t.rec.SIM == sim {
		return t.loadErr
	}
	if t.loadErr != nil {
		return t.loadErr
	}
	if t.rec.SIM != "" {
		if err := t.flushLocked(); err != nil {
			return err
		}
		var next TrafficRecord
		path := t.root
		if err := readJSON(path, &next); err != nil {
			return err
		}
		if next.SIM != sim {
			path = t.root + "." + digest(sim)[:20]
			next = TrafficRecord{}
			if err := readJSON(path, &next); err != nil {
				return err
			}
		}
		t.path = path
		t.rec = next
	}
	t.rec.SIM = sim
	return t.flushLocked()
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

func (t *TrafficTracker) flushLocked() error {
	if t.loadErr != nil {
		return t.loadErr
	}
	if err := persistJSON(t.path, t.rec); err != nil {
		return err
	}
	t.dirtyBytes = 0
	t.lastFlush = time.Now()
	return nil
}
func (t *TrafficTracker) Flush()                      { t.mu.Lock(); defer t.mu.Unlock(); _ = t.flushLocked() }
func (t *TrafficTracker) ResetMonthly() TrafficRecord { rec, _ := t.reset(); return rec }
func (t *TrafficTracker) reset() (TrafficRecord, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	old := t.rec
	t.rec.Month = time.Now().Format("2006-01")
	t.rec.RxBytes = 0
	t.rec.TxBytes = 0
	t.rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
	if err := t.flushLocked(); err != nil {
		t.rec = old
		return old, err
	}
	return t.copyLocked(), nil
}
func (t *TrafficTracker) read() TrafficRecord {
	t.mu.Lock()
	defer t.mu.Unlock()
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

func (t *TrafficTracker) Update(rx, tx uint64, force bool) TrafficRecord {
	rec, _ := t.sample("", rx, tx, force)
	return rec
}

func (t *TrafficTracker) sample(sim string, rx, tx uint64, force bool) (TrafficRecord, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	now := time.Now()
	if now.Year() < 2025 {
		return t.copyLocked(), fmt.Errorf("等待对时")
	}
	if err := t.selectSIM(sim); err != nil {
		return t.copyLocked(), err
	}
	r := &t.rec
	month := now.Format("2006-01")
	fresh := r.Month == "" && !r.Baseline
	if r.Month > month {
		return t.copyLocked(), fmt.Errorf("时间早于存档月份")
	}
	if r.Month != month {
		r.Month = month
		r.RxBytes = 0
		r.TxBytes = 0
		force = true
	}
	var drx, dtx uint64
	if fresh || (r.Baseline && r.Boot != t.boot) {
		drx, dtx = rx, tx
	} else if r.Baseline {
		drx, dtx = rx, tx
		if rx >= r.LastRx {
			drx -= r.LastRx
		}
		if tx >= r.LastTx {
			dtx -= r.LastTx
		}
	} else {
		force = true
	}
	r.Baseline = true
	r.LastRx = rx
	r.LastTx = tx
	r.Boot = t.boot
	r.RxBytes += drx
	r.TxBytes += dtx
	t.addDailyLocked(now.Format("2006-01-02"), drx, dtx)
	r.UpdatedAt = now.UTC().Format(time.RFC3339)
	t.dirtyBytes += drx + dtx
	if force || (t.dirtyBytes >= 1<<20 && time.Since(t.lastFlush) >= 30*time.Second) || (t.dirtyBytes > 0 && time.Since(t.lastFlush) >= 2*time.Minute) {
		if err := t.flushLocked(); err != nil {
			return t.copyLocked(), err
		}
	}
	return t.copyLocked(), nil
}
