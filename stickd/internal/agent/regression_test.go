package agent

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestProbeUsesUnderlayOnlyOnCellular(t *testing.T) {
	var calls []string
	c := NewController(reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		calls = append(calls, n+" "+strings.Join(args, " "))
		return "", nil
	}), nil)
	for _, iface := range []string{"wwan0", "home"} {
		c.probe(context.Background(), iface, "1.1.1.1")
	}
	if len(calls) != 2 || !strings.Contains(calls[0], "-m 51820 ") || !strings.Contains(calls[0], "-I wwan0 ") || strings.Contains(calls[1], "-m ") || !strings.Contains(calls[1], "-I home ") {
		t.Fatal(calls)
	}
}

func TestWebhookDeletedDuringDelivery(t *testing.T) {
	store := NewSMSStore(t.TempDir() + "/archive.json")
	first := true
	endpoint := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if first {
			first = false
			if err := store.remove(r.Header.Get("Idempotency-Key"), ""); err != nil {
				t.Error(err)
			}
		}
		w.WriteHeader(204)
	}))
	defer endpoint.Close()
	cfg := AgentConfig{WebhookURL: endpoint.URL}
	_, err := store.merge([]LiveSMSItem{{ID: "1", Text: "one", State: "received"}, {ID: "2", Text: "two", State: "received"}}, "sim", cfg)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() {
		for i := 0; i < 2; i++ {
			if err := store.deliver(context.Background(), cfg); err != nil {
				done <- err
				return
			}
			store.stats()
		}
		done <- nil
	}()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("delete during delivery hung delivery or status")
	}
	if got := store.List(); len(got) != 1 || got[0].Delivery != "sent" {
		t.Fatalf("remaining delivery: %+v", got)
	}
}

func TestTrialRestoresDownUSB(t *testing.T) {
	var linked, activated bool
	c := NewController(reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		cmd := n + " " + strings.Join(args, " ")
		switch {
		case strings.Contains(cmd, "dev status"):
			return "usb0:unavailable", nil
		case cmd == "ip link set usb0 up":
			linked = true
		case strings.HasSuffix(cmd, "con up usb"):
			if !linked {
				return "unavailable", errors.New("down")
			}
			activated = true
		}
		return "", nil
	}), nil)
	c.trial.path = t.TempDir() + "/trial.json"
	c.trial.state = &previousNetwork{USB: true, ChangedWiFi: true, WLAN: "previous-ap"}
	c.trial.deadline.Store(1)
	if err := c.trial.finish(c, false); err != nil || !activated || c.trial.until() != 0 {
		t.Fatalf("rollback error %v, activated %t, deadline %d", err, activated, c.trial.until())
	}
}

func TestSharedDNSProfiles(t *testing.T) {
	const ap = "wlan0:connected:WIFI:wifi-id"
	const usb = "usb0:connected:usb:usb-id"
	for _, tc := range []struct {
		name, state, mode, want string
		rollback, failUSB       bool
	}{
		{"ap only", ap, "ap\nshared", "wlan0", false, false},
		{"hybrid", usb + "\n" + ap, "ap\nshared", "usb0 wlan0", false, false},
		{"independent failures", usb + "\n" + ap, "ap\nshared", "usb0 wlan0", false, true},
		{"rollback", usb + "\n" + ap, "ap\nshared", "wlan0", true, false},
		{"station", usb + "\nwlan0:connected:Cafe:client-id", "", "usb0", false, false},
		{"station named WIFI", ap, "infrastructure\nauto", "", false, false},
		{"idle", "usb0:disconnected:--:--\nwlan0:unavailable:--:--", "", "", false, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var up []string
			c := NewController(reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
				cmd := strings.Join(args, " ")
				switch {
				case strings.HasSuffix(cmd, "dev status"):
					return tc.state, nil
				case strings.HasSuffix(cmd, "show uuid wifi-id"):
					return tc.mode, nil
				case strings.Contains(cmd, "con up uuid "):
					dev := args[len(args)-1]
					up = append(up, dev)
					if dev == "usb0" && tc.failUSB {
						return "", errors.New("test")
					}
				default:
					t.Errorf("unexpected %s %s", n, cmd)
				}
				return "", nil
			}), nil)
			if err := c.reloadSharedDNS(context.Background(), !tc.rollback); (err != nil) != tc.failUSB || strings.Join(up, " ") != tc.want {
				t.Fatalf("up=%v, err=%v", up, err)
			}
		})
	}
}

func TestQMIError37(t *testing.T) {
	failed := errors.New("exit status 1")
	if !dmsUIMUnavailable("QMI protocol error (37): 'UimUninitialized'", failed) || !dmsUIMUnavailable("not-present", nil) ||
		dmsUIMUnavailable("network timeout", failed) || dmsUIMUnavailable("not-present", failed) || dmsUIMUnavailable("initialized", nil) {
		t.Fatal("QMI detection")
	}
}

func TestUnavailablePingIsNotAnOutage(t *testing.T) {
	c := NewController(reviewRunner(func(context.Context, string, ...string) (string, error) {
		return "warning: failed to set mark: SO_MARK", errors.New("unsupported")
	}), nil)
	if c.cellularProbe(context.Background(), true) != nil {
		t.Fatal("unsupported marking counted as a failure")
	}
}

func TestGuardWakesAsSoonAsBearerReady(t *testing.T) {
	seen := make(chan bool, 1)
	run := reviewRunner(func(ctx context.Context, n string, args ...string) (string, error) {
		if n == "ping" {
			seen <- true
		}
		return "", nil
	})
	f := &snapshotFeed{bearerReady: make(chan struct{}, 1), value: StatusSnapshot{Sequence: 1, DataEnabled: true, ModemState: "connected", CollectedAt: time.Now()}}
	s := Server{Controller: NewController(run, nil), feed: f}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go s.guard(ctx)
	f.bearerReady <- struct{}{}
	select {
	case <-seen:
	case <-time.After(time.Second):
		t.Fatal("waited for the 20s guard tick")
	}
}

func TestTrialAllowsIndependentActions(t *testing.T) {
	c := NewController(nil, nil)
	s := Server{Controller: c}
	handler := s.commandGate(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	for _, deadline := range []int64{1, time.Now().Unix() + 90} {
		c.trial.deadline.Store(deadline)
		for path, want := range map[string]int{"sms/send": 204, "system/leds": 204, "voice/hangup": 204, "network/trial": 204, "modem/reset": 409, "modem/data": 409, "work-mode": 409, "unknown": 409} {
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest("POST", "/api/v1/"+path, nil))
			if w.Code != want {
				t.Errorf("%s: got %d", path, w.Code)
			}
		}
	}
}

func TestTrialAdjustmentKeepsRollbackAndDeadline(t *testing.T) {
	c := NewController(nil, nil)
	x := &previousNetwork{ChangedWiFi: true, USB: true, WG: []byte("original")}
	c.trial.path = t.TempDir() + "/trial"
	c.trial.state = x
	c.trial.editToken = "client"
	end := time.Now().Unix() + 45
	c.trial.deadline.Store(end)
	apply := func() error {
		var saved previousNetwork
		if err := readJSON(c.trial.path, &saved); err != nil || !saved.ChangedWiFi || !saved.ChangedWG || !saved.USB || string(saved.WG) != "original" {
			t.Fatal("incomplete undo record")
		}
		return nil
	}
	change := previousNetwork{ChangedWG: true}
	if c.adjustTrial("other", change, apply) == nil {
		t.Fatal("foreign trial modified")
	}
	if err := c.adjustTrial("client", change, apply); err != nil || c.trial.state != x || c.trial.until() != end {
		t.Fatal("timer or pointer changed", err)
	}
	c.trial.deadline.Store(1)
	if c.adjustTrial("client", change, apply) == nil {
		t.Fatal("expired trial modified")
	}
}

func TestHotspotIPAndCertificateFollowAP(t *testing.T) {
	dir := t.TempDir()
	st := StatusSnapshot{WiFiRole: "ap", WiFiIP: "10.42.0.1"}
	original, err := hotspotPair(dir, hotspotIP(st), nil)
	if err != nil {
		t.Fatal(err)
	}
	if cert, err := hotspotPair(dir, hotspotIP(st), nil); err != nil || fingerprint(cert) != fingerprint(original) {
		t.Fatal("reissued unchanged cert on restart")
	}
	st.WiFiIP = "192.168.33.1"
	changed, err := hotspotPair(dir, hotspotIP(st), original)
	if err != nil || changed.Leaf.VerifyHostname(st.WiFiIP) != nil || changed.Leaf.VerifyHostname("10.42.0.1") == nil || fingerprint(original) == fingerprint(changed) ||
		string(original.Leaf.RawSubjectPublicKeyInfo) != string(changed.Leaf.RawSubjectPublicKeyInfo) {
		t.Fatal("rotation did not preserve private key or update IP", err)
	}
	st.WiFiRole = "sta"
	if hotspotIP(st) != nil {
		t.Fatal("station accepted")
	}
	st.WiFiRole = "ap"
	for _, ip := range []string{"—", "127.0.0.1", "1.2.3.4", "fc00::1"} {
		st.WiFiIP = ip
		if hotspotIP(st) != nil {
			t.Fatalf("accepted invalid IP %s", ip)
		}
	}
}

func TestCustomHotspotStillRequiresPIN(t *testing.T) {
	s := Server{Config: NewConfigStore(t.TempDir() + "/config"), feed: &snapshotFeed{}}
	h := s.pinAuthMiddleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	r := httptest.NewRequest("GET", "/api/v1/status", nil)
	r.RemoteAddr = "192.168.33.2:4096"
	r = r.WithContext(context.WithValue(r.Context(), apContext{}, true))
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 401 {
		t.Fatal("new subnet bypassed PIN", w.Code)
	}
	r.Header.Set("X-MySticks-PIN", s.Config.Get().WebPIN)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 204 {
		t.Fatal("valid PIN rejected", w.Code)
	}
}

func TestHotspotGatewayValidation(t *testing.T) {
	for _, invalid := range []string{"invalid", "10.33.1.1/16", "10.33.1.2/24", "10.33.1.1/24", "172.16.32.1/24", "8.8.8.1/24"} {
		if validateGateway(invalid, "10.33.1.1/24", "172.16.0.0/16") == nil {
			t.Error(invalid)
		}
	}
	if err := validateGateway("10.44.0.1/24", "192.168.1.0/24"); err != nil {
		t.Fatal(err)
	}
}

func TestHotspotGatewayRollback(t *testing.T) {
	var addresses []string
	run := reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		cmd := strings.Join(args, " ")
		switch {
		case strings.Contains(cmd, "GENERAL.CON-UUID"):
			return "ap-uuid", nil
		case strings.Contains(cmd, "802-11-wireless.mode"):
			return "ap\nshared", nil
		case strings.Contains(cmd, "show usb"):
			return "10.3.0.1/24", nil
		case strings.Contains(cmd, "modify uuid ap-uuid ipv4.addresses"):
			addresses = append(addresses, args[len(args)-1])
		}
		return "", nil
	})
	c := NewController(run, nil)
	c.trial.path = t.TempDir() + "/pending"
	s := Server{Controller: c}
	request := func(remote, body string, want int) {
		r := httptest.NewRequest("POST", "/api/v1/network/trial", strings.NewReader(body))
		r.RemoteAddr = remote
		w := httptest.NewRecorder()
		s.handleTrial(w, r)
		if w.Code != want {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	const change = `{"action":"start","hotspot_gateway":"10.44.0.1/24"}`
	request("10.42.0.5:12", change, 403)
	request("127.0.0.1:12", change, 200)
	request("127.0.0.1:12", `{"action":"rollback"}`, 200)
	if len(addresses) != 2 || addresses[0] != "10.44.0.1/24" || addresses[1] != "" || c.trial.until() != 0 {
		t.Fatal("auto-address not restored", addresses)
	}
}

func TestFreshGlobalHandshakeProtectsCellular(t *testing.T) {
	now := time.Now()
	st := StatusSnapshot{DataEnabled: true, WGActive: true, WGEgressMode: "global", WGHandshake: now.Unix() - 20}
	if !recentGlobalHandshake(st, now) || recentGlobalHandshake(st, now.Add(3*time.Minute)) {
		t.Fatal("handshake age")
	}
	st.WiFiRole = "sta"
	if recentGlobalHandshake(st, now) {
		t.Fatal("station traffic is not evidence of a working cellular uplink")
	}
}

func TestFailedUSBKeepsHotspotUntilRetry(t *testing.T) {
	fail, stopped := true, false
	run := reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		cmd := n + " " + strings.Join(args, " ")
		if cmd == "ip link set usb0 up" && fail {
			return "", errors.New("no link")
		}
		if strings.Contains(cmd, "disconnect wlan0") {
			stopped = true
		}
		return "", nil
	})
	c := NewController(run, nil)
	c.trial.path = t.TempDir() + "/trial"
	c.trial.state = &previousNetwork{ChangedWiFi: true, USB: true}
	if err := c.trial.finish(c, false); err == nil || stopped || c.trial.until() != 1 {
		t.Fatal("lost recovery access")
	}
	fail = false
	if err := c.trial.finish(c, false); err != nil || !stopped || c.trial.until() != 0 {
		t.Fatal("recovery failed", err)
	}
}

func TestReloadDoesNotSkipAlreadyActiveUSB(t *testing.T) {
	var up, bounced int
	c := NewController(reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		cmd := n + " " + strings.Join(args, " ")
		switch {
		case strings.HasSuffix(cmd, "dev status"):
			return "usb0:connected", nil
		case strings.HasSuffix(cmd, "con down usb"), cmd == "ip link set usb0 down", cmd == "ip link set usb0 up":
			bounced++
		case strings.HasSuffix(cmd, "con up usb"):
			up++
		default:
			t.Errorf("unexpected %s", cmd)
		}
		return "", nil
	}), nil)
	if c.ensureUSBUp(context.Background()) != nil || up != 0 || bounced != 0 {
		t.Fatal("unnecessary restart")
	}
	if c.activateUSB(context.Background(), true) != nil || up != 1 || bounced != 3 {
		t.Fatal("DNS/carrier reload skipped")
	}
}

func TestTrialHTTPAdjustOnlyFromInitiatingClient(t *testing.T) {
	run := reviewRunner(func(_ context.Context, n string, args ...string) (string, error) {
		cmd := strings.Join(args, " ")
		switch {
		case strings.Contains(cmd, "GENERAL.CON-UUID"):
			return "ap-uuid", nil
		case strings.Contains(cmd, "dev status"):
			return "usb0:connected\nwlan0:connected:WIFI", nil
		}
		return "", nil
	})
	c := NewController(run, nil)
	c.trial.path = t.TempDir() + "/pending"
	s := Server{Controller: c}
	handler := s.commandGate(http.HandlerFunc(s.handleTrial))
	post := func(body string, want int) {
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest("POST", "/api/v1/network/trial", strings.NewReader(body)))
		if w.Code != want {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	post(`{"action":"start","work":"hybrid","edit_token":"initiating-client"}`, 200)
	deadline := c.trial.until()
	post(`{"action":"adjust","work":"usb_direct","edit_token":"unrelated-client"}`, 409)
	post(`{"action":"adjust","route":"full","edit_token":"initiating-client"}`, 400)
	post(`{"action":"adjust","work":"usb_direct","edit_token":"initiating-client"}`, 200)
	if c.trial.until() != deadline {
		t.Fatal("deadline changed")
	}
	post(`{"action":"rollback"}`, 200)
	if c.trial.until() != 0 || c.trial.editToken != "" {
		t.Fatal("stale edit token or deadline")
	}
}

func TestRejectEmptyMessageBeforeCreatingOperation(t *testing.T) {
	s := Server{}
	w := httptest.NewRecorder()
	r := httptest.NewRequest("POST", "/api/v1/sms/send", strings.NewReader(`{"number":"","text":"draft"}`))
	r.Header.Set("Idempotency-Key", "test")
	s.handleSendSMS(w, r)
	if w.Code != 400 || !strings.Contains(w.Body.String(), "不能为空") {
		t.Fatal(w.Code, w.Body.String())
	}
}
