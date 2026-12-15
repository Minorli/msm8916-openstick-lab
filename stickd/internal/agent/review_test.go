package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type reviewRunner func(context.Context, string, ...string) (string, error)

func (r reviewRunner) Run(ctx context.Context, name string, args ...string) (string, error) {
	return r(ctx, name, args...)
}

func TestReviewSMSIDReuse(t *testing.T) {
	path := t.TempDir() + "/sms.json"
	store := NewSMSStore(path)
	store.MergeLive([]LiveSMSItem{{ID: "4", Number: "A", Text: "a", Timestamp: "t1"}, {ID: "4", Number: "B", Text: "b", Timestamp: "t2"}})
	first := store.List()[0]
	store.Delete(first.Key, first.ID)
	if got := len(NewSMSStore(path).List()); got != 1 {
		t.Errorf("delete one of two with reused ID: expected 1 left, got %d", got)
	}
}

func TestReviewSMSDeleteFailure(t *testing.T) {
	store := NewSMSStore(t.TempDir() + "/sms.json")
	store.MergeLive([]LiveSMSItem{{ID: "9", Number: "fixture", Text: "sample"}})
	run := reviewRunner(func(context.Context, string, ...string) (string, error) { return "", errors.New("modem unavailable") })
	srv := Server{Collector: NewCollector(run), Controller: NewController(run, nil), SMS: store}
	wr := httptest.NewRecorder()
	srv.handleDeleteSMS(wr, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"id":"9","key":"`+store.List()[0].Key+`"}`)))
	if wr.Code == 200 {
		t.Errorf("modem delete failed, response=%d, archive remaining=%d", wr.Code, len(store.List()))
	}
}

func TestReviewTrafficResetRestart(t *testing.T) {
	path := t.TempDir() + "/traffic.json"
	tr := NewTrafficTracker(path)
	tr.Update(1000, 0, true)
	tr.ResetMonthly()
	got := NewTrafficTracker(path).Update(1000, 0, true).RxBytes
	if got != 0 {
		t.Errorf("same counter after reset + restart: expected 0, got %d", got)
	}
}

func TestReviewRadioAfterDisable(t *testing.T) {
	var calls []string
	run := reviewRunner(func(ctx context.Context, n string, a ...string) (string, error) {
		calls = append(calls, n+" "+strings.Join(a, " "))
		return "", nil
	})
	c := NewController(run, nil)
	if err := c.SetCellularData(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	if err := c.SetRadioPolicy(context.Background(), "4g", nil); err != nil {
		t.Fatal(err)
	}
	for _, s := range calls {
		if strings.Contains(s, "con up modem") {
			t.Errorf("userDisabledData=%v but received %s", c.UserDisabledData, s)
		}
	}
}

func TestReviewWGOtherInterface(t *testing.T) {
	run := reviewRunner(func(ctx context.Context, n string, a ...string) (string, error) {
		if n == "wg" {
			return "other", nil
		}
		return "", nil
	})
	_, _, active := WireGuardState(context.Background(), run)
	if active {
		t.Errorf("only other reported; home classified as active")
	}
}

func TestReviewWGPeers(t *testing.T) {
	sample := "[Interface]\n[Peer]\nPublicKey = A\nPresharedKey = first\nAllowedIPs = 10.1.0.0/24\n[Peer]\nPublicKey = B\nPresharedKey = second\nAllowedIPs = 10.2.0.0/24"
	merged := MergeWireGuardSecrets(RedactWireGuardConfig(sample), sample)
	if merged != sample {
		t.Errorf("two peers: first key preserved=%v, second value occurs %d times", strings.Contains(merged, "= first"), strings.Count(merged, "= second"))
	}
	global, _ := RewriteWireGuardAllowedIPs(sample, "global", nil)
	home, _ := RewriteWireGuardAllowedIPs(global, "home", nil)
	if !strings.Contains(home, "10.1.0.0/24") {
		t.Errorf("first home prefix lost after round trip")
	}
}

func TestReviewCollectCost(t *testing.T) {
	for _, size := range []int{0, 15, 40} {
		count := 0
		run := reviewRunner(func(ctx context.Context, n string, a ...string) (string, error) {
			count++
			line := strings.Join(a, " ")
			switch {
			case n == "tailscale":
				return "", errors.New("not installed")
			case n == "mmcli" && line == "-m any -K":
				return "modem.generic.state : connected\nmodem.generic.sim : /SIM/1", nil
			case strings.Contains(line, "--messaging-list-sms"):
				t.Fatal("status may not list SMS")
				list := ""
				for i := 0; i < size; i++ {
					list += fmt.Sprintf("/SMS/%d ", i)
				}
				return list, nil
			case strings.Contains(line, "--sms="):
				return `{"sms":{"content":{"number":"fixture","text":"sample"}}}`, nil
			case n == "wg":
				return "home", nil
			}
			return "", nil
		})
		c := NewCollector(run)
		c.Collect(context.Background(), false, 10808)
		count = 0
		st := c.Collect(context.Background(), false, 10808)
		if len(st.SMSItems) != 0 {
			t.Fatal("invalid SMS fixture")
		}
		t.Logf("SMS=%d, warm Collect runner calls=%d", size, count)
	}
}

func TestReviewConcurrentCellular(t *testing.T) {
	run := reviewRunner(func(context.Context, string, ...string) (string, error) { return "", nil })
	ctrl := NewController(run, nil)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for _, target := range []bool{true, false} {
		wg.Add(1)
		go func(on bool) { defer wg.Done(); <-start; _ = ctrl.SetCellularData(context.Background(), on) }(target)
	}
	close(start)
	wg.Wait()
}

type statusTransport int

func (s statusTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return &http.Response{StatusCode: int(s), Body: http.NoBody, Request: req}, nil
}
func TestReviewWebhookError(t *testing.T) {
	old := http.DefaultTransport
	defer func() { http.DefaultTransport = old }()
	http.DefaultTransport = statusTransport(503)
	for _, kind := range []string{"bark", "json"} {
		if err := ForwardWebhook(context.Background(), AgentConfig{WebhookURL: "https://fixture.invalid", WebhookKind: kind}, ArchivedSMS{Text: "sample"}); err == nil {
			t.Errorf("Webhook kind %s returned nil for 503", kind)
		}
	}
}
func TestReviewOffCommandFailure(t *testing.T) {
	run := reviewRunner(func(context.Context, string, ...string) (string, error) { return "", errors.New("action rejected") })
	c := NewController(run, nil)
	if err := c.SetCellularData(context.Background(), false); err == nil {
		t.Errorf("failed data-off command reported success")
	}
	if err := c.SetAirplane(context.Background(), true); err == nil {
		t.Errorf("failed airplane-on commands reported success")
	}
}

func TestArchiveAndClear(t *testing.T) {
	var deletes []string
	changed := false
	sim := "one"
	run := reviewRunner(func(ctx context.Context, n string, a ...string) (string, error) {
		line := strings.Join(a, " ")
		switch {
		case line == "-m any -K":
			return "modem.generic.state: connected\nmodem.generic.sim: /SIM/1", nil
		case strings.HasPrefix(line, "-i "):
			return "sim.properties.iccid: " + sim, nil
		case strings.Contains(line, "--messaging-list-sms"):
			var out string
			for i := 14; i >= 0; i-- {
				out += fmt.Sprintf("/SMS/%d ", i)
			}
			return out, nil
		case strings.HasPrefix(line, "--sms="):
			i, _ := strconv.Atoi(strings.TrimPrefix(a[0], "--sms="))
			return fmt.Sprintf(`{"sms":{"content":{"number":"fixture","text":"test %v"},"properties":{"state":"received","timestamp":"2026-11-12T03:%02d:00Z"}}}`, changed, i), nil
		case strings.Contains(line, "--messaging-delete-sms"):
			deletes = append(deletes, line)
		}
		return "", nil
	})
	cfg := AgentConfig{AutoCleanSIMSlots: true}
	coll := NewCollector(run)
	ctrl := NewController(run, nil)
	ctx := context.Background()
	root := t.TempDir()
	store := NewSMSStore(root + "/bad/sms.json")
	if err := os.WriteFile(root+"/bad", []byte("broken"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := coll.archiveOnce(ctx, ctrl, cfg, store); err == nil || len(deletes) != 0 || len(store.List()) != 0 {
		t.Fatal("wrote or deleted with storage unavailable")
	}
	store = NewSMSStore(root + "/sms.json")
	if err := coll.archiveOnce(ctx, ctrl, cfg, store); err != nil {
		t.Fatal(err)
	}
	if len(deletes) != 3 || !strings.HasSuffix(deletes[0], "=0") || len(NewSMSStore(store.path).List()) != 15 {
		t.Fatalf("incorrect deletion order %v", deletes)
	}
	msg := store.List()[0]
	changed = true
	if coll.deleteVerified(ctx, ctrl, msg) == nil {
		t.Fatal("deleted reused slot")
	}
	changed = false
	sim = "two"
	if coll.deleteVerified(ctx, ctrl, msg) == nil {
		t.Fatal("deleted across SIMs")
	}
}
func TestVaultMigrationAndTamper(t *testing.T) {
	path := t.TempDir() + "/sms.json"
	if err := persistJSON(path, []ArchivedSMS{{Key: "a|b|secret", Text: "secret"}}); err != nil {
		t.Fatal(err)
	}
	store := NewSMSStore(path)
	if err := store.migrate(); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(path)
	if strings.Contains(string(raw), "secret") || len(NewSMSStore(path).List()) != 1 {
		t.Fatal("vault migration")
	}
	raw[len(raw)-1] ^= 1
	if err := os.WriteFile(path, raw, 0600); err != nil {
		t.Fatal(err)
	}
	if err := NewSMSStore(path).migrate(); err == nil {
		t.Fatal("accepted damaged archive")
	}
}
func TestArchiveOrder(t *testing.T) {
	store := NewSMSStore(t.TempDir() + "/sms.json")
	for i := 0; i < 21; i++ {
		store.MergeLive([]LiveSMSItem{{ID: fmt.Sprint(i), Timestamp: time.Unix(int64(i), 0).UTC().Format(time.RFC3339)}})
	}
	srv := Server{SMS: store}
	w := httptest.NewRecorder()
	srv.handleSMSArchive(w, httptest.NewRequest("GET", "/", nil))
	var got struct{ Items []ArchivedSMS }
	if json.Unmarshal(w.Body.Bytes(), &got) != nil || len(got.Items) != 21 || got.Items[0].ID != "20" {
		t.Fatal("newest SMS missing")
	}
}
func TestOnceAcrossRestarts(t *testing.T) {
	path := t.TempDir() + "/sms.json"
	calls := 0
	perform := func() (string, error) { calls++; return "7", nil }
	for i := 0; i < 2; i++ {
		srv := Server{SMS: NewSMSStore(path)}
		if result, e := srv.once("token", "send", "same", perform); e != nil || result != "7" {
			t.Fatal(result, e)
		}
		if _, e := srv.once("token", "send", "different", perform); e == nil {
			t.Fatal("reused token")
		}
	}
	srv := Server{SMS: NewSMSStore(path)}
	_, _ = srv.once("lost", "call", "test", func() (string, error) { return "", context.DeadlineExceeded })
	if _, e := srv.once("lost", "call", "test", perform); e == nil || calls != 1 {
		t.Fatal("uncertain outcome repeated")
	}
}
func TestSIMAccounting(t *testing.T) {
	path := t.TempDir() + "/traffic.json"
	tr := NewTrafficTracker(path)
	for _, sample := range []struct {
		sim      string
		rx, want uint64
	}{{"a", 1000, 1000}, {"a", 1100, 1100}, {"b", 250, 250}, {"a", 1200, 1200}} {
		r, err := tr.sample(sample.sim, sample.rx, 0, true)
		if err != nil || r.RxBytes != sample.want {
			t.Fatal(r, err)
		}
	}
}
func TestRouteValidation(t *testing.T) {
	for _, network := range []string{"invalid", "0.0.0.0/0", "10.1.1.1/24", "10.0.0.0/8\nother"} {
		if validateRoutes([]string{network}, "split", "", nil) == nil {
			t.Fatal(network)
		}
	}
}
func TestStoredDisable(t *testing.T) {
	path := t.TempDir() + "/policy"
	c := NewController(reviewRunner(func(context.Context, string, ...string) (string, error) { return "", nil }), nil)
	c.Config = NewConfigStore(path)
	if err := c.SetCellularData(context.Background(), false); err != nil {
		t.Fatal(err)
	}
	if !NewConfigStore(path).Get().UserDisabledData {
		t.Fatal("lost opt-out")
	}
}

func TestTrialTimeoutAndRecovery(t *testing.T) {
	root := t.TempDir()
	c := NewController(reviewRunner(func(context.Context, string, ...string) (string, error) { return "", nil }), nil)
	c.Config = NewConfigStore(root + "/config.json")
	c.trial.path = root + "/pending.json"
	c.trial.duration = 30 * time.Millisecond
	begin := func() {
		c.ops.Lock()
		defer c.ops.Unlock()
		if err := c.tryNetwork(context.Background(), previousNetwork{}, func() error {
			return c.applyPlan(context.Background(), NetworkPlan{Standalone: "inbox"})
		}); err != nil {
			t.Fatal(err)
		}
		if c.policy().Standalone != "inbox" {
			t.Fatal("plan not applied")
		}
	}
	begin()
	deadline := time.Now().Add(2 * time.Second)
	for c.trial.until() != 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if c.trial.until() != 0 || c.policy().Standalone != "" {
		t.Fatal("timeout did not roll back")
	}
	c.trial.duration = time.Minute
	begin()
	c.trial.timer.Stop()
	afterRestart := TrialManager{path: c.trial.path}
	if err := afterRestart.recover(c); err != nil || c.policy().Standalone != "" {
		t.Fatal("restart recovery", err)
	}
	c.trial = TrialManager{path: root + "/pending.json"}
	begin()
	if err := c.trial.finish(c, true); err != nil || c.policy().Standalone != "inbox" {
		t.Fatal("confirm", err)
	}
	if _, err := os.Stat(c.trial.path); !os.IsNotExist(err) {
		t.Fatal("left pending file")
	}
}

func TestTrialApplyFailure(t *testing.T) {
	c := NewController(reviewRunner(func(context.Context, string, ...string) (string, error) { return "", nil }), nil)
	root := t.TempDir()
	c.Config = NewConfigStore(root + "/config.json")
	c.trial.path = root + "/pending.json"
	err := c.tryNetwork(context.Background(), previousNetwork{}, func() error {
		if e := c.changePolicy(func(p *AgentConfig) { p.Standalone = "sta" }); e != nil {
			t.Fatal(e)
		}
		return errors.New("fixture")
	})
	if err == nil || c.trial.until() != 0 || c.policy().Standalone != "" {
		t.Fatal("partial apply not reverted")
	}
}

func TestStandbyNoDHCPRoutes(t *testing.T) {
	data := BuildOption121AndDNSConfigWithGateway([]string{"172.16.0.0/16"}, "reserve", "", nil, "10.167.9.1")
	nets, mode := ParseOption121Config(data)
	if mode != "reserve" || len(nets) != 1 || strings.Contains(data, ",121,") || !strings.Contains(data, "usb0,3") {
		t.Fatal(data)
	}
}

func TestGateRequiresDeviceAndOrigin(t *testing.T) {
	srv := Server{feed: &snapshotFeed{}}
	for _, tc := range []struct {
		device, origin string
		code           int
	}{{"", "", 409}, {"wrong", "", 409}, {"wrong", "https://other.invalid", 403}} {
		r := httptest.NewRequest("POST", "http://127.0.0.1:17917/api/v1/modem/data", strings.NewReader("{}"))
		r.RemoteAddr = "127.0.0.1:3000"
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Origin", tc.origin)
		r.Header.Set("X-MySticks-Device", tc.device)
		w := httptest.NewRecorder()
		srv.Handler().ServeHTTP(w, r)
		if w.Code != tc.code {
			t.Fatal(w.Code)
		}
	}
}

func TestDisallowNewWGScript(t *testing.T) {
	_, err := NewController(nil, nil).prepareWireGuard("[Interface]\nPostUp = invalid\n[Peer]\nPublicKey = example")
	if err == nil {
		t.Fatal("accepted imported script")
	}
}

func TestWebhookFilters(t *testing.T) {
	m := ArchivedSMS{Number: "10010", Text: "Balance"}
	if !matchesFilter("from=10010", m) || matchesFilter("otp", m) || !matchesFilter("otp,BALANCE", m) || matchesFilter("from=100", m) {
		t.Fatal("filter")
	}
	m.OTP = "123456"
	if !matchesFilter("otp", m) {
		t.Fatal("missed OTP")
	}
}

func TestSensorUnits(t *testing.T) {
	path := t.TempDir() + "/temp"
	if readSensor(path, 1000, -40, 150) != nil {
		t.Fatal("missing sensor")
	}
	if e := os.WriteFile(path, []byte("42000\n"), 0600); e != nil {
		t.Fatal(e)
	}
	v := readSensor(path, 1000, -40, 150)
	if v == nil || *v != 42 {
		t.Fatal(v)
	}
}
