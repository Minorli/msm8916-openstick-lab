package agent

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func TestEveryRouteIsRegisteredOnce(t *testing.T) {
	mux := (&Server{}).routes()
	seen := map[string]bool{}
	for _, rt := range routeTable {
		if seen[rt.path] {
			t.Fatal("duplicate route", rt.path)
		}
		seen[rt.path] = true
		if _, pattern := mux.Handler(httptest.NewRequest("GET", rt.path, nil)); pattern != rt.path {
			t.Errorf("%s served by %q", rt.path, pattern)
		}
		if rt.policy.NoLock && !rt.policy.Public {
			t.Errorf("%s skips the device check but needs a credential", rt.path)
		}
		if rt.policy.PlanOnly && rt.policy.DuringTrial {
			t.Errorf("%s: a plan-only setting cannot change during a trial", rt.path)
		}
	}
}

// The policies were moved from hand-written lists in 1.3.0-a. Routes added
// later (auth/token in 1.3.0-c) are pinned by their own tests. This pins the
// table to those lists so the move changes no behavior.
func TestRoutePolicyMatchesPreTableLists(t *testing.T) {
	in := func(path string, list ...string) bool {
		for _, p := range list {
			if p == path {
				return true
			}
		}
		return false
	}
	for _, rt := range routeTable {
		p, path := rt.policy, rt.path
		if !strings.HasPrefix(path, "/api/") || path == "/api/v1/auth/token" || strings.HasPrefix(path, "/api/v1/lab/") || strings.HasPrefix(path, "/api/v1/files") {
			continue
		}
		want := routePolicy{
			Read: in(path, "/api/v1/status", "/api/v1/preflight", "/api/v1/version", "/api/v1/sms/archive", "/api/v1/auth/pin",
				"/api/v1/sms/webhook", "/api/v1/vpn/wireguard", "/api/v1/euicc/info", "/api/v1/diagnostics", "/api/v1/logs"),
			MacOnly: in(path, "/api/v1/vpn/wireguard", "/api/v1/auth/pin", "/api/v1/logs", "/api/v1/sms/webhook", "/api/v1/usb/protocol") ||
				strings.HasPrefix(path, "/api/v1/euicc/"),
			PlanOnly: in(path, "/api/v1/vpn/wireguard", "/api/v1/work-mode", "/api/v1/wifi/connect", "/api/v1/routes/home", "/api/v1/wifi/hotspot"),
			DuringTrial: in(path, "/api/v1/network/trial", "/api/v1/system/leds", "/api/v1/traffic/reset", "/api/v1/sms/send", "/api/v1/sms/delete",
				"/api/v1/sms/webhook", "/api/v1/voice/hangup", "/api/v1/voice/accept", "/api/v1/voice/dtmf", "/api/v1/voice/clear"),
			Public: in(path, "/api/v1/auth/verify", "/api/v1/version"),
			NoLock: path == "/api/v1/auth/verify",
		}
		if p != want {
			t.Errorf("%s: %+v want %+v", path, p, want)
		}
	}
	if !policyFor("/api/v1/euicc/new-command").MacOnly || policyFor("/api/v1/unknown").Read {
		t.Error("unknown paths must keep the restrictive defaults")
	}
}

func TestWebConsoleIsOneSelfContainedPage(t *testing.T) {
	page := string(embeddedWebUI)
	for _, external := range []string{`src="app.js"`, `href="app.css"`, "<script src=", `rel="stylesheet"`} {
		if strings.Contains(page, external) {
			t.Fatal("served page still references", external)
		}
	}
	if strings.Count(page, "<script>") != 1 || strings.Count(page, "<style>") != 1 || !strings.Contains(page, "function runPreflight") {
		t.Fatal("console assets were not inlined")
	}
	if !strings.Contains(page, "function toggleLang") || !strings.Contains(page, "LAN Dropzone") || !strings.Contains(page, "零流量快传") {
		t.Fatal("console must include bilingual EN/ZH support")
	}
}
