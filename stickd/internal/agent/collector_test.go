package agent

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestSplitNMCLITerse(t *testing.T) {
	cases := []struct {
		name string
		line string
		want []string
	}{
		{
			name: "plain chinese ssid",
			line: " :88:6:WPA2:客厅的WiFi",
			want: []string{" ", "88", "6", "WPA2", "客厅的WiFi"},
		},
		{
			name: "escaped colon and backslash in ssid",
			line: `*:74:11:WPA1 WPA2:My\:Home\\Net`,
			want: []string{"*", "74", "11", "WPA1 WPA2", `My:Home\Net`},
		},
		{
			name: "unescaped colon inside final ssid field",
			line: " :62:1:WPA2:Cafe:5G:Guest",
			want: []string{" ", "62", "1", "WPA2", "Cafe:5G:Guest"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := SplitNMCLITerse(tc.line, 5)
			if len(got) != len(tc.want) {
				t.Fatalf("len=%d want %d (%v)", len(got), len(tc.want), got)
			}
			for i := range got {
				if got[i] != tc.want[i] {
					t.Errorf("field[%d]=%q want %q", i, got[i], tc.want[i])
				}
			}
		})
	}
}

func TestParseScannedWiFi(t *testing.T) {
	raw := strings.Join([]string{
		" :65:5:WPA2:LabRouter-24G",
		` :82:11:WPA2:家里\:主路由`,
		" :70:6::OpenCafe",
		" :70:6:WPA2:--",
		"garbage line",
		" :40:11:WPA2:LabRouter-24G", // duplicate, lower signal
	}, "\n")

	nets := ParseScannedWiFi(raw)
	if len(nets) != 3 {
		t.Fatalf("got %d networks, want 3: %+v", len(nets), nets)
	}
	if nets[0].SSID != "家里:主路由" || nets[0].Signal != 82 {
		t.Errorf("unexpected top network: %+v", nets[0])
	}
	if nets[1].SSID != "OpenCafe" || nets[1].Security != "开放" {
		t.Errorf("unexpected second network: %+v", nets[1])
	}
	if nets[2].SSID != "LabRouter-24G" || nets[2].Signal != 65 {
		t.Errorf("unexpected third network: %+v", nets[2])
	}
}

func TestOption121RoundTrip(t *testing.T) {
	splitConf := BuildOption121Config([]string{"192.168.10.0/24", "100.64.0.0/10"}, "split")
	if !strings.Contains(splitConf, "dhcp-option=usb0,3\n") {
		t.Fatalf("split mode must suppress default gateway option 3:\n%s", splitConf)
	}
	if strings.Contains(splitConf, "0.0.0.0/0") {
		t.Fatalf("split mode must NOT contain 0.0.0.0/0:\n%s", splitConf)
	}
	subnets, mode := ParseOption121Config(splitConf)
	if mode != "split" || len(subnets) != 2 || subnets[0] != "192.168.10.0/24" || subnets[1] != "100.64.0.0/10" {
		t.Fatalf("roundtrip mismatch: mode=%q subnets=%v", mode, subnets)
	}

	fullConf := BuildOption121Config([]string{"192.168.10.0/24"}, "full")
	if !strings.Contains(fullConf, ",0.0.0.0/0,192.168.68.1") {
		t.Fatalf("full mode must include RFC 3442 default route:\n%s", fullConf)
	}
	subnets2, mode2 := ParseOption121Config(fullConf)
	if mode2 != "full" || len(subnets2) != 1 || subnets2[0] != "192.168.10.0/24" {
		t.Fatalf("full roundtrip mismatch: mode=%q subnets=%v", mode2, subnets2)
	}
}

func TestSIMGPIOAndUSBProtocolHelpers(t *testing.T) {
	if got := ParseSIMGPIOState("1", "0"); got != 1 {
		t.Errorf("expected slot 1 for external, got %d", got)
	}
	if got := ParseSIMGPIOState("0", "1"); got != 2 {
		t.Errorf("expected slot 2 for onboard MFF2, got %d", got)
	}
	if got := DetectUSBProtocol([]string{"ffs.adb", "ncm.usb0"}); got != "CDC NCM" {
		t.Errorf("expected CDC NCM, got %q", got)
	}
	if got := DetectUSBProtocol([]string{"ffs.adb", "rndis.rndis.1"}); got != "RNDIS" {
		t.Errorf("expected RNDIS, got %q", got)
	}
	if got := ExtractLabel("wifi-1917"); got != "1917" {
		t.Errorf("expected 1917, got %q", got)
	}
}

func TestHTTPHealthEndpointAndAccessControl(t *testing.T) {
	srv := &Server{
		Collector:  NewCollector(nil),
		Controller: NewController(nil, nil),
		StartedAt:  time.Now().Add(-5 * time.Second),
		SOCKS5Port: 10808,
	}

	// Local loopback request must succeed
	req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	req.RemoteAddr = "127.0.0.1:54321"
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status=%d want 200", rec.Code)
	}
	var resp HealthResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("invalid json: %v", err)
	}
	if resp.Status != "ok" || resp.AgentVersion != AgentVersion || len(resp.Capabilities) == 0 {
		t.Fatalf("unexpected health response: %+v", resp)
	}

	// Wi-Fi hotspot client must be allowed to load embedded Web UI
	webReq := httptest.NewRequest(http.MethodGet, "/", nil)
	webReq.RemoteAddr = "10.42.0.23:55112"
	webRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(webRec, webReq)
	if webRec.Code != http.StatusOK || !strings.Contains(webRec.Body.String(), "MySticks") {
		t.Fatalf("expected embedded web UI for 10.42.0.23, got status=%d", webRec.Code)
	}

	// Cellular / external IP must be blocked with 403 Forbidden
	extReq := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	extReq.RemoteAddr = "100.64.18.42:44321"
	extRec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(extRec, extReq)
	if extRec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for cellular IP, got %d", extRec.Code)
	}
}

func TestPowerSourceAndClientIPRules(t *testing.T) {
	if got := ClassifyPowerSource("configured"); got != "usb_host" {
		t.Errorf("expected usb_host, got %q", got)
	}
	for _, st := range []string{"not attached", "powered", "suspended"} {
		if got := ClassifyPowerSource(st); got != "power_bank" {
			t.Errorf("state %q: expected power_bank, got %q", st, got)
		}
	}
	for _, addr := range []string{"127.0.0.1:1234", "[::1]:1234", "10.42.0.15:9999", "192.168.68.21:8080"} {
		if !IsAllowedLocalClient(addr) {
			t.Errorf("expected allowed for %q", addr)
		}
	}
	for _, addr := range []string{"100.64.1.2:1234", "8.8.8.8:80", "192.168.1.10:1234"} {
		if IsAllowedLocalClient(addr) {
			t.Errorf("expected denied for %q", addr)
		}
	}
}

func TestPINAuthMiddlewareOnHotspotVsLoopback(t *testing.T) {
	cfgPath := t.TempDir() + "/config.json"
	cfg := NewConfigStore(cfgPath)
	if err := cfg.Update(func(c *AgentConfig) { c.WebPIN = "246810" }); err != nil {
		t.Fatal(err)
	}
	srv := &Server{
		Collector:  NewCollector(nil),
		Controller: NewController(nil, nil),
		Config:     cfg,
		StartedAt:  time.Now(),
		SOCKS5Port: 10808,
	}

	// Hotspot guest calling /api/v1/sms/archive without PIN -> 401
	req1 := httptest.NewRequest(http.MethodGet, "/api/v1/sms/archive", nil)
	req1.RemoteAddr = "10.42.0.25:44444"
	rec1 := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec1, req1)
	if rec1.Code != http.StatusUnauthorized {
		t.Fatalf("hotspot guest without PIN expected 401, got %d", rec1.Code)
	}

	// Hotspot client with valid PIN -> 200
	req2 := httptest.NewRequest(http.MethodGet, "/api/v1/sms/archive", nil)
	req2.RemoteAddr = "10.42.0.25:44444"
	req2.Header.Set("X-MySticks-PIN", "246810")
	rec2 := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("hotspot client with valid PIN expected 200, got %d", rec2.Code)
	}

	// Loopback (MySticks.app via ADB forward) without PIN -> 200
	req3 := httptest.NewRequest(http.MethodGet, "/api/v1/sms/archive", nil)
	req3.RemoteAddr = "127.0.0.1:44444"
	rec3 := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec3, req3)
	if rec3.Code != http.StatusOK {
		t.Fatalf("loopback expected 200, got %d", rec3.Code)
	}
}

func TestSplitDNSOption121AndSMSAndTrafficPersistence(t *testing.T) {
	conf := BuildOption121AndDNSConfig([]string{"192.168.10.0/24"}, "split", "192.168.10.1", []string{"home.arpa", ".lan"})
	srv, domains := ParseSplitDNSConfig(conf)
	if srv != "192.168.10.1" || len(domains) != 2 || domains[0] != "home.arpa" || domains[1] != "lan" {
		t.Fatalf("split-dns roundtrip failed: srv=%q domains=%v", srv, domains)
	}

	if got := ExtractOTP("【验证】您的验证码是 739104，5分钟内有效"); got != "739104" {
		t.Fatalf("ExtractOTP=%q want 739104", got)
	}
	if got := ExtractOTP("本月已用流量 14620 MB"); got != "" {
		t.Fatalf("expected empty OTP for non-OTP text, got %q", got)
	}

	smsPath := t.TempDir() + "/sms.json"
	st := NewSMSStore(smsPath)
	newly := st.MergeLive([]LiveSMSItem{{ID: "1", Number: "1069", Text: "验证码 123456", Timestamp: "t1", State: "received"}})
	if len(newly) != 1 || newly[0].OTP != "123456" {
		t.Fatalf("unexpected merge result: %+v", newly)
	}
	// Duplicate must not be returned again
	if dup := st.MergeLive([]LiveSMSItem{{ID: "1", Number: "1069", Text: "验证码 123456", Timestamp: "t1", State: "received"}}); len(dup) != 0 {
		t.Fatalf("expected 0 duplicates, got %d", len(dup))
	}
	// Reload from disk must retain archived SMS
	st2 := NewSMSStore(smsPath)
	if len(st2.List()) != 1 {
		t.Fatalf("expected 1 persisted SMS after reload, got %d", len(st2.List()))
	}

	// Traffic tracker persists across counter resets & reloads
	trPath := t.TempDir() + "/traffic.json"
	tr := NewTrafficTracker(trPath)
	_ = tr.Update(1000, 500, false)
	rec := tr.Update(2500, 900, true)
	if rec.RxBytes != 1500 || rec.TxBytes != 400 {
		t.Fatalf("traffic delta wrong: %+v", rec)
	}
	// Simulate interface counter reset (wwan0 restarted -> smaller raw counter)
	rec2 := tr.Update(300, 100, true)
	if rec2.RxBytes != 1800 || rec2.TxBytes != 500 {
		t.Fatalf("traffic after counter reset wrong: %+v", rec2)
	}
}
