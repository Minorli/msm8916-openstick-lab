package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
)

func (c *Collector) currentSIM(ctx context.Context) string {
	sim, _ := c.currentSession(ctx)
	return sim
}

// currentSession returns the SIM key and the ModemManager modem object path.
// The path changes when ModemManager restarts, which also renumbers messages.
func (c *Collector) currentSession(ctx context.Context) (sim, modem string) {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "-K")
	if err != nil {
		return "", ""
	}
	var st StatusSnapshot
	path := parseModemKV(out, &st)
	if path == "" || st.ModemState == "failed" {
		return "", ""
	}
	for _, line := range nonEmptyLines(out) {
		if k, v, ok := strings.Cut(line, ":"); ok && strings.TrimSpace(k) == "modem.dbus-path" {
			modem = strings.TrimSpace(v)
		}
	}
	raw, err := c.Runner.Run(ctx, "mmcli", "-i", path, "-K")
	if err != nil {
		return "", ""
	}
	ParseMMCLISIMKV(raw, &st)
	if st.ICCID == "" {
		return "", ""
	}
	return digest("sim", st.ICCID)[:20], modem
}

// A modem object path is transient. Never delete a different message that reused it.
func (c *Collector) deleteVerified(ctx context.Context, ctrl *Controller, item ArchivedSMS) error {
	if item.SIM == "" || item.ID == "" || c.currentSIM(ctx) != item.SIM {
		return fmt.Errorf("SIM 已变化或不在线")
	}
	out, err := c.Runner.Run(ctx, "mmcli", "--sms="+item.ID, "-J")
	if err != nil {
		return err
	}
	live, ok := ParseMMCLISMSJSON(item.ID, out)
	if !ok || smsKey(item.SIM, live.Number, live.Timestamp, live.Text, live.State) != item.Key {
		return fmt.Errorf("短信已变化")
	}
	return ctrl.DeleteModemSMS(ctx, item.ID)
}

// archiveOnce reads without the command lock, so a full inbox never delays user
// commands. Only slot cleanup, which deletes from the modem, takes the lock.
func (c *Collector) archiveOnce(ctx context.Context, ctrl *Controller, cfg AgentConfig, s *SMSStore) error {
	if ctrl.Config != nil {
		cfg = ctrl.policy()
	}
	if err := s.migrate(); err != nil {
		return err
	}
	if cfg.AirplaneMode {
		return nil
	}
	sim, modem := c.currentSession(ctx)
	if sim == "" {
		return nil
	}
	owner := ""
	if modem != "" {
		owner = modem + "|" + sim
	}
	live := c.collectSMS(ctx, owner)
	if len(live) == 0 || sim != c.currentSIM(ctx) {
		return nil
	}
	if _, err := s.merge(live, sim, cfg); err != nil {
		return err
	}
	if !cfg.AutoCleanSIMSlots || len(live) < 15 {
		return nil
	}
	ctrl.ops.Lock()
	defer ctrl.ops.Unlock()
	if ctrl.policy().AirplaneMode || ctrl.trial.until() != 0 {
		return nil
	}
	saved := map[string]ArchivedSMS{}
	for _, it := range s.List() {
		saved[it.Key] = it
	}
	var eligible []ArchivedSMS
	for _, msg := range live {
		if msg.State != "received" {
			continue
		}
		if _, err := time.Parse(time.RFC3339, msg.Timestamp); err != nil {
			continue
		}
		it, ok := saved[smsKey(sim, msg.Number, msg.Timestamp, msg.Text, msg.State)]
		if ok && it.ID == msg.ID {
			eligible = append(eligible, it)
		}
	}
	sort.Slice(eligible, func(i, j int) bool { return stamp(eligible[i]).Before(stamp(eligible[j])) })
	// Limit modem occupancy and leave the newest five untouched.
	for i := 0; i < 3 && i < len(eligible)-5; i++ {
		if err := c.deleteVerified(ctx, ctrl, eligible[i]); err != nil {
			return err
		}
		s.mu.Lock()
		next := append([]ArchivedSMS(nil), s.items...)
		for j := range next {
			if next[j].Key == eligible[i].Key {
				next[j].ID = ""
			}
		}
		err := s.commit(next)
		s.mu.Unlock()
		if err != nil {
			return err
		}
	}
	return nil
}

func stamp(m ArchivedSMS) time.Time {
	if t, err := time.Parse(time.RFC3339, m.Timestamp); err == nil {
		return t
	}
	t, _ := time.Parse(time.RFC3339, m.SavedAt)
	return t
}
func (s *SMSStore) deliver(ctx context.Context, cfg AgentConfig) error {
	if cfg.WebhookURL == "" {
		return nil
	}
	now := time.Now()
	for _, original := range s.List() {
		item := original
		if item.Delivery != "pending" || item.RetryAt > now.Unix() {
			continue
		}
		if item.Destination != digest(cfg.WebhookKind, cfg.WebhookURL) || !matchesFilter(cfg.WebhookFilter, item) {
			item.Delivery = "cancelled"
		} else if item.OTP != "" && (now.Sub(stamp(item)) > 5*time.Minute || stamp(item).After(now.Add(time.Minute))) {
			item.Delivery = "expired"
		} else {
			item.Attempts++
			if err := ForwardWebhook(ctx, cfg, item); err == nil {
				item.Delivery = "sent"
			} else if item.Attempts >= 5 {
				item.Delivery = "failed"
			} else {
				item.RetryAt = now.Add((1 << item.Attempts) * 10 * time.Second).Unix()
			}
		}
		// At most one attempt per tick. The message may have been removed during HTTP.
		return s.recordDelivery(original, item)
	}
	return nil
}

func (s *SMSStore) recordDelivery(before, after ArchivedSMS) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i, current := range s.items {
		if current.Key != before.Key || current.Destination != before.Destination ||
			current.Delivery != "pending" || current.Attempts != before.Attempts || current.SavedAt != before.SavedAt {
			continue
		}
		next := append([]ArchivedSMS(nil), s.items...)
		next[i].Delivery = after.Delivery
		next[i].RetryAt = after.RetryAt
		next[i].Attempts = after.Attempts
		return s.commit(next)
	}
	return nil
}

func (s *SMSStore) find(key string) (ArchivedSMS, bool) {
	for _, m := range s.List() {
		if m.Key == key {
			return m, true
		}
	}
	return ArchivedSMS{}, false
}

// definiteError marks a failure that happened before anything was sent, so a
// retry with the same operation key is safe.
type definiteError struct{ error }

func definite(err error) error {
	if err == nil {
		return nil
	}
	return definiteError{err}
}

type operation struct {
	ID          string `json:"id"`
	Fingerprint string `json:"fingerprint"`
	Result      string `json:"result"`
}

func (s *Server) once(key, kind string, args any, fn func() (string, error)) (string, error) {
	if key == "" || len(key) > 128 {
		return "", fmt.Errorf("缺少操作编号，请更新客户端")
	}
	b, _ := json.Marshal(args)
	hash := digest(kind, string(b))
	path := "/opt/mysticks/data/operations.json"
	if s.SMS != nil {
		path = s.SMS.path + ".operations"
	}
	var recent []operation
	if err := readJSON(path, &recent); err != nil {
		return "", err
	}
	for _, op := range recent {
		if op.ID == key {
			if op.Fingerprint != hash {
				return "", fmt.Errorf("操作编号冲突")
			}
			if op.Result == "" {
				return "", fmt.Errorf("结果待确认，请勿重复提交")
			}
			return op.Result, nil
		}
	}
	if len(recent) >= 128 {
		recent = recent[len(recent)-127:]
	}
	recent = append(recent, operation{ID: key, Fingerprint: hash})
	if err := persistJSON(path, recent); err != nil {
		return "", err
	}
	result, err := fn()
	var sure definiteError
	if errors.As(err, &sure) {
		// Nothing reached the network. Free the key and report the real cause.
		recent = recent[:len(recent)-1]
		if e := persistJSON(path, recent); e != nil {
			return "", definite(errors.Join(sure.error, e))
		}
		return "", sure
	}
	if err != nil {
		return "", fmt.Errorf("结果待确认，请检查设备记录，勿重复提交")
	}
	recent[len(recent)-1].Result = strings.TrimSpace(result)
	if err = persistJSON(path, recent); err != nil {
		return "", fmt.Errorf("执行后存储异常，请核对设备记录")
	}
	return result, nil
}
