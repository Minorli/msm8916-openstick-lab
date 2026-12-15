package agent

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func ptr[T any](v T) *T { return &v }

func TestPreflightSupplementaryItems(t *testing.T) {
	now := time.Date(2026, 12, 15, 0, 0, 0, 0, time.UTC)
	f := preflightFacts{HotspotKeyMgmt: "wpa-psk", FreeBytes: 4 << 30}
	cases := []struct {
		st   StatusSnapshot
		cfg  AgentConfig
		id   string
		want string
	}{
		{StatusSnapshot{ModemState: "registered", APN: "未配置"}, AgentConfig{}, "apn", "warn"},
		{StatusSnapshot{ModemState: "registered", APN: "未配置"}, AgentConfig{UserDisabledData: true}, "apn", "ok"},
		{StatusSnapshot{ModemState: "connected", APN: "未配置", DataEnabled: true}, AgentConfig{}, "apn", "ok"},
		{StatusSnapshot{Temperature: ptr(80.0)}, AgentConfig{}, "power", "warn"},
		{StatusSnapshot{PowerSource: "power_bank", Voltage: ptr(4.4), Temperature: ptr(40.0)}, AgentConfig{}, "power", "warn"},
		{StatusSnapshot{PowerSource: "usb_host", Voltage: ptr(4.4)}, AgentConfig{}, "power", "ok"},
		{StatusSnapshot{}, AgentConfig{}, "power", "unknown"},
		{StatusSnapshot{TrafficWarning: "等待 SIM 或基带计数，估算不入账"}, AgentConfig{}, "traffic", "warn"},
	}
	for i, c := range cases {
		if got := statusOf(Preflight(c.st, c.cfg, 0, f, now), c.id); got != c.want {
			t.Errorf("case %d %s: %s want %s", i, c.id, got, c.want)
		}
	}
}

func TestDeviceTokenRotation(t *testing.T) {
	s, h := credentialServer(t)
	old := s.Config.Get().DeviceToken
	post := func(remote string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodPost, "/api/v1/auth/token", strings.NewReader("{}"))
		r.RemoteAddr = remote
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("X-MySticks-Token", old)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	// Only the paired Mac over the ADB loopback may rotate, even with a valid token.
	if w := post("192.168.68.20:5000"); w.Code != http.StatusForbidden {
		t.Fatal("USB client rotated the token", w.Code, w.Body.String())
	}
	w := post("127.0.0.1:5000")
	var resp struct{ Token string }
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &resp) != nil || len(resp.Token) != 64 || resp.Token == old {
		t.Fatal("rotation failed", w.Code, w.Body.String())
	}
	if s.Config.Get().DeviceToken != resp.Token {
		t.Fatal("new token not persisted")
	}
	if code := call(h, "192.168.68.20:5000", map[string]string{"X-MySticks-Token": old}); code != http.StatusUnauthorized {
		t.Fatal("old token still accepted", code)
	}
	if code := call(h, "192.168.68.20:5000", map[string]string{"X-MySticks-Token": resp.Token}); code != http.StatusOK {
		t.Fatal("new token rejected", code)
	}
}
