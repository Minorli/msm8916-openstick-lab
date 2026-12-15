package agent

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"
)

func credentialServer(t *testing.T) (*Server, http.Handler) {
	t.Helper()
	cfg := NewConfigStore(t.TempDir() + "/config.json")
	if err := cfg.Update(func(c *AgentConfig) { c.WebPIN = "246810" }); err != nil {
		t.Fatal(err)
	}
	if len(cfg.Get().DeviceToken) != 64 {
		t.Fatal("device token not generated")
	}
	s := &Server{Collector: NewCollector(nil), Controller: NewController(nil, nil), Config: cfg, StartedAt: time.Now()}
	return s, s.Handler()
}

func call(h http.Handler, remote string, headers map[string]string) int {
	r := httptest.NewRequest(http.MethodGet, "/api/v1/sms/archive", nil)
	r.RemoteAddr = remote
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Code
}

// A travel router on the USB side forwards every Wi-Fi client from one usb0 address.
func TestUSBNetworkNeedsCredential(t *testing.T) {
	s, h := credentialServer(t)
	token := s.Config.Get().DeviceToken
	cases := []struct {
		remote  string
		headers map[string]string
		want    int
	}{
		{"192.168.68.20:4000", nil, 401},
		{"192.168.68.20:4000", map[string]string{"X-MySticks-Token": "wrong"}, 401},
		{"192.168.68.20:4000", map[string]string{"X-MySticks-Token": token}, 200},
		{"192.168.68.20:4000", map[string]string{"X-MySticks-PIN": "246810"}, 200},
		{"10.42.0.9:4000", map[string]string{"X-MySticks-Token": token}, 200},
		{"127.0.0.1:4000", nil, 200},
	}
	for _, c := range cases {
		if got := call(h, c.remote, c.headers); got != c.want {
			t.Errorf("%s %v: got %d want %d", c.remote, c.headers, got, c.want)
		}
	}
}

func TestPINBudgetIsSharedAcrossAddresses(t *testing.T) {
	_, h := credentialServer(t)
	for i := 0; i < pinGlobalFree; i++ {
		ip := "10.42.0." + strconv.Itoa(10+i)
		if got := call(h, ip+":1", map[string]string{"X-MySticks-PIN": fmt.Sprintf("%06d", i)}); got != 401 {
			t.Fatalf("guess %d: got %d", i, got)
		}
	}
	if got := call(h, "10.42.0.200:1", map[string]string{"X-MySticks-PIN": "000000"}); got != 429 {
		t.Fatalf("fresh address after global budget: got %d want 429", got)
	}
}

func TestPINLimiterPerClientAndDecay(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	l := &pinLimiter{now: func() time.Time { return now }}
	for i := 0; i < pinPerClientLimit; i++ {
		l.fail("a")
	}
	if l.blocked("a") == 0 || l.blocked("b") != 0 {
		t.Fatal("per-client limit")
	}
	now = now.Add(61 * time.Second)
	if l.blocked("a") != 0 {
		t.Fatal("per-client lock did not expire")
	}
	for i := 0; i < 30; i++ {
		l.fail("x")
	}
	if wait := l.blocked("c"); wait <= 0 || wait > time.Hour {
		t.Fatal("global lock", wait)
	}
}

func smsRunner(count int, calls *int) reviewRunner {
	return reviewRunner(func(ctx context.Context, n string, a ...string) (string, error) {
		*calls++
		line := strings.Join(a, " ")
		switch {
		case line == "-m any -K":
			return "modem.dbus-path: /org/freedesktop/ModemManager1/Modem/0\nmodem.generic.state: registered\nmodem.generic.sim: /SIM/1", nil
		case strings.HasPrefix(line, "-i "):
			return "sim.properties.iccid: 8986", nil
		case strings.Contains(line, "--messaging-list-sms"):
			var out strings.Builder
			for i := 0; i < count; i++ {
				fmt.Fprintf(&out, "/org/freedesktop/ModemManager1/SMS/%d\n", i)
			}
			return out.String(), nil
		case strings.HasPrefix(line, "--sms="):
			i, _ := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(line, "--sms="), " -J"))
			return fmt.Sprintf(`{"sms":{"content":{"number":"10086","text":"msg %d"},"properties":{"state":"received","timestamp":"2026-12-01T03:%02d:00Z"}}}`, i, i%60), nil
		}
		return "", nil
	})
}

func TestArchiveReadsWholeInboxAndCachesIt(t *testing.T) {
	calls := 0
	run := smsRunner(45, &calls)
	coll, ctrl := NewCollector(run), NewController(run, nil)
	store := NewSMSStore(t.TempDir() + "/sms.json")
	if err := coll.archiveOnce(context.Background(), ctrl, AgentConfig{}, store); err != nil {
		t.Fatal(err)
	}
	if got := len(store.List()); got != 45 {
		t.Fatalf("archived %d of 45", got)
	}
	calls = 0
	if err := coll.archiveOnce(context.Background(), ctrl, AgentConfig{}, store); err != nil {
		t.Fatal(err)
	}
	if calls > 6 {
		t.Fatalf("unchanged inbox cost %d commands", calls)
	}
}

func TestArchiveReadDoesNotHoldCommandLock(t *testing.T) {
	calls := 0
	run := smsRunner(3, &calls)
	coll, ctrl := NewCollector(run), NewController(run, nil)
	store := NewSMSStore(t.TempDir() + "/sms.json")
	ctrl.ops.Lock()
	defer ctrl.ops.Unlock()
	done := make(chan error, 1)
	go func() { done <- coll.archiveOnce(context.Background(), ctrl, AgentConfig{}, store) }()
	select {
	case err := <-done:
		if err != nil || len(store.List()) != 3 {
			t.Fatal(err, len(store.List()))
		}
	case <-time.After(2 * time.Second):
		t.Fatal("archive read waited for a user command")
	}
}

func TestDefiniteFailureFreesOperationKey(t *testing.T) {
	s := &Server{SMS: NewSMSStore(t.TempDir() + "/sms.json")}
	_, err := s.once("k1", "sms", "a", func() (string, error) { return "", definite(fmt.Errorf("号码格式无效")) })
	if err == nil || !strings.Contains(err.Error(), "号码格式无效") {
		t.Fatal(err)
	}
	if id, err := s.once("k1", "sms", "a", func() (string, error) { return "7", nil }); err != nil || id != "7" {
		t.Fatal("key stayed burned", err)
	}
	_, err = s.once("k2", "sms", "b", func() (string, error) { return "", fmt.Errorf("send timed out") })
	if _, again := s.once("k2", "sms", "b", func() (string, error) { return "8", nil }); err == nil || again == nil {
		t.Fatal("uncertain send must not be retried")
	}
}

func TestSMSInputKeepsTextAndChecksNumber(t *testing.T) {
	for _, bad := range []string{"abc def", "", "12", "1234,5"} {
		if _, err := NormalizePhoneNumber(bad); err == nil {
			t.Error("accepted", bad)
		}
	}
	if n, err := NormalizePhoneNumber(" +86 138-0013-8000 "); err != nil || n != "+8613800138000" {
		t.Fatal(n, err)
	}
	props, err := smsProperties("10086", "it's ok, really")
	if err != nil || props != `text="it's ok, really",number='10086'` {
		t.Fatal(props, err)
	}
	if _, err := smsProperties("10086", `both ' and "`); err == nil {
		t.Fatal("ambiguous quoting accepted")
	}
	var sent string
	run := reviewRunner(func(_ context.Context, _ string, a ...string) (string, error) {
		sent = strings.Join(a, " ")
		return "/org/freedesktop/ModemManager1/SMS/7", nil
	})
	if _, err := NewController(run, nil).SendSMS(context.Background(), "abc", "hi"); err == nil || sent != "" {
		t.Fatal("invalid number reached the modem")
	}
}

func TestHotspotPasswordRules(t *testing.T) {
	for _, bad := range []string{"1234567", strings.Repeat("z", 64), "密码密码密码密码"} {
		if ValidateHotspot("Trip", bad) == nil {
			t.Error("accepted", bad)
		}
	}
	for _, good := range []string{"", "12345678", strings.Repeat("ab", 32)} {
		if err := ValidateHotspot("Trip", good); err != nil {
			t.Error(good, err)
		}
	}
	if ValidateHotspot(strings.Repeat("s", 33), "") == nil {
		t.Error("long SSID")
	}
}

func TestEUICCConfirmationCode(t *testing.T) {
	if _, err := EUICCDownloadArgs("LPA:1$smdp.example.com$MATCH$$1", ""); err == nil {
		t.Fatal("flag accepted as confirmation code")
	}
	args, err := EUICCDownloadArgs("LPA:1$smdp.example.com$MATCH$$1", "8421")
	if err != nil || strings.Join(args, " ") != "profile download -s smdp.example.com -m MATCH -c 8421" {
		t.Fatal(args, err)
	}
	args, err = EUICCDownloadArgs("LPA:1$smdp.example.com$MATCH", "")
	if err != nil || len(args) != 6 {
		t.Fatal(args, err)
	}
	for _, bad := range []string{"LPA:1$-x$M", "LPA:1$host$-m", "LPA:1$a b$M"} {
		if _, err := EUICCDownloadArgs(bad, ""); err == nil {
			t.Error("accepted", bad)
		}
	}
}

func TestWebhookTransportRules(t *testing.T) {
	for _, bad := range []string{"http://push.example.com/x", "ftp://x", "https://u:p@example.com", "https://"} {
		if ValidateWebhook(bad, "json") == nil {
			t.Error("accepted", bad)
		}
	}
	if ValidateWebhook("https://api.day.app/key", "telegram") == nil {
		t.Error("unsupported kind accepted")
	}
	for _, good := range []string{"", "https://api.day.app/key", "http://192.168.1.5:8080/hook"} {
		if err := ValidateWebhook(good, "bark"); err != nil {
			t.Error(good, err)
		}
	}
}

func TestUSBMACsArePerBoard(t *testing.T) {
	if d, h := USBMACs("1917", ""); d != "02:19:17:00:19:17" || h != "02:19:17:00:19:18" {
		t.Fatal("1917 address changed")
	}
	a1, a2 := USBMACs("openstick", digest("board", "A"))
	b1, _ := USBMACs("openstick", digest("board", "B"))
	if a1 == b1 || a1 == a2 || !strings.HasPrefix(a1, "02:") {
		t.Fatal(a1, a2, b1)
	}
}

func TestSSHDRootPasswordParsing(t *testing.T) {
	if !SSHDAllowsRootPassword("port 22\npermitrootlogin yes\npasswordauthentication yes\n") {
		t.Fatal("missed")
	}
	if SSHDAllowsRootPassword("permitrootlogin prohibit-password\npasswordauthentication yes\n") {
		t.Fatal("key-only root flagged")
	}
}

func TestGlobalEgressDisablesCellularIPv6(t *testing.T) {
	conf := "[Interface]\nPrivateKey = k\n[Peer]\nPublicKey = p\nAllowedIPs = 192.168.10.0/24\n"
	global, _ := RewriteWireGuardAllowedIPs(conf, "global", nil)
	if !strings.Contains(global, "net.ipv6.conf.wwan0.disable_ipv6=1") || !strings.Contains(global, "disable_ipv6=0") {
		t.Fatal(global)
	}
	home, _ := RewriteWireGuardAllowedIPs(global, "home", nil)
	if strings.Contains(home, "disable_ipv6") {
		t.Fatal("home mode kept the IPv6 switch")
	}
}
