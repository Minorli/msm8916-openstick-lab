package agent

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestButtonDetectorGestures(t *testing.T) {
	got := make(chan buttonGesture, 4)
	det := newButtonDetector(60*time.Millisecond, func(g buttonGesture) { got <- g })
	defer det.stop()

	t0 := time.Now()
	// Bounce (<30ms) ignored
	det.handleEdge(true, t0)
	det.handleEdge(false, t0.Add(10*time.Millisecond))
	select {
	case g := <-got:
		t.Fatalf("unexpected gesture on bounce: %v", g)
	case <-time.After(90 * time.Millisecond):
	}

	// Single short press
	t1 := time.Now()
	det.handleEdge(true, t1)
	det.handleEdge(false, t1.Add(120*time.Millisecond))
	select {
	case g := <-got:
		if g != gestureShort {
			t.Fatalf("expected gestureShort, got %v", g)
		}
	case <-time.After(300 * time.Millisecond):
		t.Fatal("timed out waiting for gestureShort")
	}

	// Double short press within window
	t2 := time.Now()
	det.handleEdge(true, t2)
	det.handleEdge(false, t2.Add(80*time.Millisecond))
	det.handleEdge(true, t2.Add(100*time.Millisecond))
	det.handleEdge(false, t2.Add(180*time.Millisecond))
	select {
	case g := <-got:
		if g != gestureDouble {
			t.Fatalf("expected gestureDouble, got %v", g)
		}
	case <-time.After(300 * time.Millisecond):
		t.Fatal("timed out waiting for gestureDouble")
	}

	// Long press (>=2.5s) fires immediately on release
	t3 := time.Now()
	det.handleEdge(true, t3)
	det.handleEdge(false, t3.Add(3*time.Second))
	select {
	case g := <-got:
		if g != gestureLong {
			t.Fatalf("expected gestureLong, got %v", g)
		}
	case <-time.After(100 * time.Millisecond):
		t.Fatal("timed out waiting for gestureLong")
	}
}

func TestThermalZonesAndWatchdogReaders(t *testing.T) {
	root := t.TempDir()
	zones := []struct{ dir, typ, temp string }{
		{"thermal_zone0", "modem-thermal", "51200"},
		{"thermal_zone1", "camera-thermal", "44000"},
		{"thermal_zone2", "gpu-thermal", "46100"},
		{"thermal_zone3", "cpu2-3-thermal", "45000"},
		{"thermal_zone4", "cpu0-1-thermal", "48500"},
		{"thermal_zone5", "pm8916-thermal", "45376"},
	}
	for _, z := range zones {
		d := filepath.Join(root, z.dir)
		_ = os.MkdirAll(d, 0o755)
		_ = os.WriteFile(filepath.Join(d, "type"), []byte(z.typ+"\n"), 0o644)
		_ = os.WriteFile(filepath.Join(d, "temp"), []byte(z.temp+"\n"), 0o644)
	}
	maxTemp, m := readThermalZones(filepath.Join(root, "thermal_zone*"))
	if maxTemp == nil || *maxTemp != 51.2 {
		t.Fatalf("expected max temp 51.2, got %v", maxTemp)
	}
	if m["modem"] != 51.2 || m["cpu"] != 48.5 || m["gpu"] != 46.1 || m["pmic"] != 45.4 {
		t.Fatalf("unexpected zones map: %+v", m)
	}
	if _, hasCam := m["camera"]; hasCam {
		t.Fatalf("camera dummy zone should not clutter thermal map: %+v", m)
	}

	wdt := filepath.Join(root, "watchdog0")
	_ = os.MkdirAll(wdt, 0o755)
	_ = os.WriteFile(filepath.Join(wdt, "state"), []byte("active\n"), 0o644)
	_ = os.WriteFile(filepath.Join(wdt, "timeout"), []byte("30\n"), 0o644)
	active, timeout := readWatchdogStatus(wdt)
	if !active || timeout != 30 {
		t.Fatalf("expected watchdog active=true timeout=30, got active=%v timeout=%d", active, timeout)
	}
}

func TestPersistUSBGadgetBootScript(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "linux-usb-gadget")
	_ = os.WriteFile(path, []byte("#!/bin/sh\ngc -a rndis\n"), 0o755)

	if err := persistUSBGadgetBootScript(path, "CDC NCM", "openstick-1679", "02:19:17:00:16:79", "02:19:17:00:16:7a"); err != nil {
		t.Fatalf("persist CDC NCM failed: %v", err)
	}
	if _, err := os.Stat(path + ".orig"); err != nil {
		t.Fatalf("expected original script backup at %s.orig", path)
	}
	got, _ := os.ReadFile(path)
	s := string(got)
	for _, want := range []string{"ncm.usb0", "openstick-1679", "02:19:17:00:16:79", "usb_f_ncm", "ffs.adb"} {
		if !containsStr(s, want) {
			t.Fatalf("persisted NCM script missing %q", want)
		}
	}
}

func TestSoftReplugUSBScript(t *testing.T) {
	s := buildSoftReplugUSBScript()
	for _, want := range []string{
		`nmcli -c no con down usb`,
		`echo "" > "$G/UDC"`,
		`pkill -x adbd`,
		`sleep 2.0`,
		`mount -t functionfs adb /dev/usb-ffs/adb`,
		`adbd -D &`,
		`echo "$UDC" > "$G/UDC"`,
		`nmcli -c no con up usb`,
	} {
		if !containsStr(s, want) {
			t.Fatalf("soft replug script missing required step %q", want)
		}
	}
}

func TestActivateUSBBouncesCarrierOnReload(t *testing.T) {
	var calls []string
	ctrl := &Controller{
		Runner: funcRunner(func(name string, args ...string) (string, error) {
			cmd := name + " " + joinArgs(args)
			calls = append(calls, cmd)
			if containsStr(cmd, "dev status") {
				return "usb0:connected:usb\n", nil
			}
			return "", nil
		}),
	}
	if err := ctrl.activateUSB(context.Background(), true); err != nil {
		t.Fatalf("activateUSB(reload=true) failed: %v", err)
	}
	var sawDownCon, sawLinkDown, sawLinkUp, sawUpCon bool
	for _, c := range calls {
		switch c {
		case "nmcli -c no con down usb":
			sawDownCon = true
		case "ip link set usb0 down":
			sawLinkDown = true
		case "ip link set usb0 up":
			sawLinkUp = true
		case "nmcli -c no con up usb":
			sawUpCon = true
		}
	}
	if !sawDownCon || !sawLinkDown || !sawLinkUp || !sawUpCon {
		t.Fatalf("expected full usb0 carrier bounce on reload, got calls=%v", calls)
	}
}

func TestSetHotspotPowerDownAndTxPower(t *testing.T) {
	var calls []string
	ctrl := &Controller{
		Runner: funcRunner(func(name string, args ...string) (string, error) {
			calls = append(calls, name+" "+joinArgs(args))
			return "", nil
		}),
	}
	if err := ctrl.SetHotspotEnabled(context.Background(), false); err != nil {
		t.Fatalf("disable hotspot failed: %v", err)
	}
	if err := ctrl.SetHotspotEnabled(context.Background(), true); err != nil {
		t.Fatalf("enable hotspot failed: %v", err)
	}
	var sawRadioOff, sawRadioOn, sawTxPower bool
	for _, c := range calls {
		if containsStr(c, "radio wifi off") {
			sawRadioOff = true
		}
		if containsStr(c, "radio wifi on") {
			sawRadioOn = true
		}
		if containsStr(c, "set txpower fixed 1400") {
			sawTxPower = true
		}
	}
	if !sawRadioOff || !sawRadioOn || !sawTxPower {
		t.Fatalf("expected radio off + radio on + 14dBm txpower, got calls=%v", calls)
	}
}

func TestReconcileInitialWiFiPower(t *testing.T) {
	var calls []string
	ctrl := &Controller{
		Runner: funcRunner(func(name string, args ...string) (string, error) {
			cmd := name + " " + joinArgs(args)
			calls = append(calls, cmd)
			if containsStr(cmd, "dev status") {
				return "wlan0:disconnected:--\n", nil
			}
			return "", nil
		}),
	}
	reconcileInitialWiFiPower(context.Background(), ctrl, "usb_host")
	var sawOff bool
	for _, c := range calls {
		if containsStr(c, "radio wifi off") {
			sawOff = true
		}
	}
	if !sawOff {
		t.Fatalf("expected idle usb_host wlan0 to power down wifi radio, calls=%v", calls)
	}

	calls = nil
	ctrl.Runner = funcRunner(func(name string, args ...string) (string, error) {
		cmd := name + " " + joinArgs(args)
		calls = append(calls, cmd)
		if containsStr(cmd, "dev status") {
			return "wlan0:connected:WIFI\n", nil
		}
		return "", nil
	})
	reconcileInitialWiFiPower(context.Background(), ctrl, "power_bank")
	var sawTx bool
	for _, c := range calls {
		if containsStr(c, "set txpower fixed 1400") {
			sawTx = true
		}
	}
	if !sawTx {
		t.Fatalf("expected active WIFI AP to cap txpower to 14 dBm, calls=%v", calls)
	}
}

func TestHandleStatusBackgroundDoesNotResetViewed(t *testing.T) {
	feed := &snapshotFeed{
		ready:   make(chan struct{}),
		refresh: make(chan struct{}, 1),
		value:   StatusSnapshot{Sequence: 1},
	}
	close(feed.ready)
	srv := &Server{
		Controller: &Controller{},
		SMS:        NewSMSStore(filepath.Join(t.TempDir(), "sms.json")),
		feed:       feed,
	}

	// Background poll (?bg=1) must NOT advance lastViewed so stickd stays in 15s idle tier.
	reqBG := httptest.NewRequest(http.MethodGet, "/api/v1/status?bg=1", nil)
	reqBG.RemoteAddr = "127.0.0.1:54321"
	recBG := httptest.NewRecorder()
	srv.handleStatus(recBG, reqBG)
	if recBG.Code != http.StatusOK {
		t.Fatalf("expected 200 on bg poll, got %d", recBG.Code)
	}
	if !feed.lastViewed().Equal(time.Unix(0, 0)) {
		t.Fatalf("expected bg=1 poll to leave lastViewed untouched, got %v", feed.lastViewed())
	}

	// Foreground poll MUST advance lastViewed and trigger an immediate refresh nudge from idle.
	reqFG := httptest.NewRequest(http.MethodGet, "/api/v1/status", nil)
	reqFG.RemoteAddr = "127.0.0.1:54322"
	recFG := httptest.NewRecorder()
	srv.handleStatus(recFG, reqFG)
	if recFG.Code != http.StatusOK {
		t.Fatalf("expected 200 on fg poll, got %d", recFG.Code)
	}
	if time.Since(feed.lastViewed()) > 5*time.Second {
		t.Fatalf("expected fg poll to update lastViewed, got %v", feed.lastViewed())
	}
	select {
	case <-feed.refresh:
	default:
		t.Fatal("expected fg wake from idle to nudge feed.refresh")
	}
}

func TestConnectWiFiSTARescansAndRestoresAPOnFailure(t *testing.T) {
	var calls []string
	ctrl := &Controller{
		Runner: funcRunner(func(name string, args ...string) (string, error) {
			cmd := name + " " + joinArgs(args)
			calls = append(calls, cmd)
			if containsStr(cmd, "dev status") {
				return "wlan0:connected:WIFI\n", nil
			}
			if containsStr(cmd, "dev wifi list") {
				return "HomeNet\n", nil
			}
			if containsStr(cmd, "con up HomeNet") {
				return "Error: Secrets were required, but not provided.", os.ErrPermission
			}
			return "", nil
		}),
	}
	err := ctrl.ConnectWiFiSTA(context.Background(), "HomeNet", "badpass")
	if err == nil {
		t.Fatal("expected error on badpass")
	}
	if !containsStr(err.Error(), "Wi-Fi 密码错误") {
		t.Fatalf("expected friendly Chinese password error, got: %v", err)
	}
	var sawDown, sawRescan, sawAdd, sawRestore bool
	for _, c := range calls {
		if containsStr(c, "con down WIFI") {
			sawDown = true
		}
		if containsStr(c, "--rescan yes") {
			sawRescan = true
		}
		if containsStr(c, "con add type wifi") && containsStr(c, "wifi-sec.key-mgmt wpa-psk") {
			sawAdd = true
		}
		if containsStr(c, "con up WIFI") {
			sawRestore = true
		}
	}
	if !sawDown || !sawRescan || !sawAdd || !sawRestore {
		t.Fatalf("expected down+rescan+add+restore, got calls=%v", calls)
	}
}

type funcRunner func(name string, args ...string) (string, error)

func (f funcRunner) Run(_ context.Context, name string, args ...string) (string, error) {
	return f(name, args...)
}

func containsStr(s, sub string) bool {
	return len(sub) == 0 || (len(s) >= len(sub) && indexStr(s, sub) >= 0)
}

func indexStr(s, sub string) int {
	for i := 0; i <= len(s)-len(sub); i++ {
		if s[i:i+len(sub)] == sub {
			return i
		}
	}
	return -1
}

func joinArgs(args []string) string {
	out := ""
	for i, a := range args {
		if i > 0 {
			out += " "
		}
		out += a
	}
	return out
}
