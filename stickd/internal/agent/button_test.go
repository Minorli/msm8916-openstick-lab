package agent

import (
	"context"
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
		`sleep 1.5`,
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
