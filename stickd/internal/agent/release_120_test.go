package agent

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func statusOf(r PreflightReport, id string) string {
	for _, it := range r.Items {
		if it.ID == id {
			return it.Status
		}
	}
	return "missing"
}

func TestPreflightReadyStick(t *testing.T) {
	yes := true
	st := StatusSnapshot{ModemState: "connected", RegistrationState: "home", ICCID: "8986", OperatorName: "CT",
		DataEnabled: true, CellularReachable: &yes, WGConfigured: true, WGActive: true, HomeReachable: &yes,
		APN: "ctnet", Temperature: ptr(41.0), TrafficSource: "qmi"}
	cfg := AgentConfig{WebPIN: "246810"}
	f := preflightFacts{NTPSynced: &yes, HotspotKeyMgmt: "wpa-psk", FreeBytes: 4 << 30}
	r := Preflight(st, cfg, 0, f, time.Date(2026, 12, 15, 0, 0, 0, 0, time.UTC))
	if !r.Ready {
		t.Fatal("expected ready", r.Items)
	}
	for _, it := range r.Items {
		if it.Status != "ok" {
			t.Errorf("%s: %s %s", it.ID, it.Status, it.Detail)
		}
	}
}

func TestPreflightBlocksOnRealProblems(t *testing.T) {
	st := StatusSnapshot{ModemState: "registered", RegistrationState: "roaming", ICCID: "8986", DataRoaming: true, SSHWeakPasswordWarn: true,
		ArchiveError: "归档或清理未完成，将重试"}
	f := preflightFacts{HotspotKeyMgmt: "none", FreeBytes: 100 << 20, FailedDelivery: 2}
	r := Preflight(st, AgentConfig{WebPIN: "1234"}, 1, f, time.Date(2026, 12, 15, 0, 0, 0, 0, time.UTC))
	if r.Ready {
		t.Fatal("not ready expected")
	}
	want := map[string]string{"trial": "fail", "clock": "warn", "roaming": "warn", "hotspot": "fail", "access": "warn", "sms": "fail", "storage": "fail", "home": "ok"}
	for id, status := range want {
		if got := statusOf(r, id); got != status {
			t.Errorf("%s: %s want %s", id, got, status)
		}
	}
	if statusOf(Preflight(StatusSnapshot{ModemState: "failed"}, AgentConfig{}, 0, preflightFacts{FreeBytes: -1}, time.Unix(0, 0)), "clock") != "fail" {
		t.Error("1970 clock must fail")
	}
}

func TestPreflightEndpointNeedsCredential(t *testing.T) {
	s, _ := credentialServer(t)
	s.feed = &snapshotFeed{ready: make(chan struct{})}
	close(s.feed.ready)
	var commands []string
	s.Controller = NewController(reviewRunner(func(_ context.Context, n string, a ...string) (string, error) {
		commands = append(commands, n)
		return "", nil
	}), nil)
	h := s.pinAuthMiddleware(http.HandlerFunc(s.handlePreflight))
	get := func(in string, token string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, "/api/v1/preflight", nil)
		r.RemoteAddr = "192.168.68.20:1"
		r = r.WithContext(context.WithValue(r.Context(), ingressContext{}, in))
		if token != "" {
			r.Header.Set("X-MySticks-Token", token)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	if w := get("usb0", ""); w.Code != 401 {
		t.Fatal("USB without credential", w.Code)
	}
	w := get("usb0", s.Config.Get().DeviceToken)
	var rep PreflightReport
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &rep) != nil || len(rep.Items) < 12 {
		t.Fatal(w.Code, w.Body.String())
	}
	for _, n := range commands {
		if n != "timedatectl" && n != "nmcli" {
			t.Fatal("preflight ran a non-read command", n)
		}
	}
}
