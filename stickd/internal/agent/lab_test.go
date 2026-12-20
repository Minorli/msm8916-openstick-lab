package agent

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestParseCellLocationInfo(t *testing.T) {
	cellSample := `
[/dev/wwan0qmi0] Successfully got cell location info
Intrafrequency LTE Info
	UE In Idle: 'no'
	PLMN: '46001'
	Tracking Area Code: '12345'
	Global Cell ID: '6789012'
	EUTRA Absolute RF Channel Number: '1650 (E-UTRA band 3: 1800+)'
	Serving Cell ID: '128'
	Cell [0]:
		Physical Cell ID: '128'
		RSRQ: '-9.1 dB'
		RSRP: '-92.4 dBm'
		RSSI: '-65.0 dBm'
	Cell [1]:
		Physical Cell ID: '204'
		RSRQ: '-12.3 dB'
		RSRP: '-104.2 dBm'
		RSSI: '-74.5 dBm'
Interfrequency LTE Info
	Frequency [0]:
		EUTRA Absolute RF Channel Number: '100 (E-UTRA band 1: 2100)'
		Cell [0]:
			Physical Cell ID: '311'
			RSRQ: '-11.5 dB'
			RSRP: '-101.8 dBm'
			RSSI: '-72.0 dBm'
`
	locSample := `[/dev/wwan0qmi0] Successfully got engine lock
	Lock type: 'none'`

	rep := ParseCellLocationInfo(cellSample, locSample)
	if rep.PLMN != "46001" || rep.TAC != "12345" || rep.GlobalCellID != "6789012" {
		t.Fatalf("unexpected identity: %+v", rep)
	}
	if rep.EARFCN != 1650 || rep.ServingPCI != 128 || !strings.Contains(rep.Band, "band 3") {
		t.Fatalf("unexpected serving radio: %+v", rep)
	}
	if rep.LocEngineLock != "none" {
		t.Fatalf("unexpected loc lock: %q", rep.LocEngineLock)
	}
	if len(rep.Neighbors) != 3 {
		t.Fatalf("expected 3 cells, got %d: %+v", len(rep.Neighbors), rep.Neighbors)
	}
	if rep.Neighbors[0].Scope != "serving" || rep.Neighbors[1].Scope != "intra" || rep.Neighbors[2].Scope != "inter" {
		t.Fatalf("unexpected scopes: %+v", rep.Neighbors)
	}
	if rep.Neighbors[2].EARFCN != 100 {
		t.Fatalf("expected inter-freq EARFCN 100, got %d", rep.Neighbors[2].EARFCN)
	}
}

func TestEnsureFAT32ImageSizesAndBootSector(t *testing.T) {
	for _, sizeMB := range []int{128, 512} {
		dir := t.TempDir()
		img := filepath.Join(dir, "drive.img")
		if err := ensureFAT32Image(img, sizeMB, true); err != nil {
			t.Fatalf("ensureFAT32Image(%d) failed: %v", sizeMB, err)
		}
		info, err := os.Stat(img)
		if err != nil {
			t.Fatalf("stat failed: %v", err)
		}
		wantSize := int64(sizeMB) * 1024 * 1024
		if info.Size() != wantSize {
			t.Fatalf("size = %d, want %d", info.Size(), wantSize)
		}
		f, err := os.Open(img)
		if err != nil {
			t.Fatal(err)
		}
		boot := make([]byte, 512)
		if _, err := f.ReadAt(boot, 0); err != nil {
			t.Fatal(err)
		}
		if boot[510] != 0x55 || boot[511] != 0xAA {
			t.Fatalf("missing boot signature for %dMB", sizeMB)
		}
		if string(boot[82:90]) != "FAT32   " {
			t.Fatalf("expected FAT32 magic, got %q", string(boot[82:90]))
		}
		if string(boot[71:82]) != "OPENSTICK  " {
			t.Fatalf("expected OPENSTICK label, got %q", string(boot[71:82]))
		}
		fsi := make([]byte, 512)
		if _, err := f.ReadAt(fsi, 512); err != nil {
			t.Fatal(err)
		}
		if binary.LittleEndian.Uint32(fsi[0:4]) != 0x41615252 || binary.LittleEndian.Uint32(fsi[508:512]) != 0xAA550000 {
			t.Fatalf("invalid FSInfo sector for %dMB", sizeMB)
		}
		sectorsPerCluster := int64(boot[13])
		reserved := int64(binary.LittleEndian.Uint16(boot[14:16]))
		sectorsPerFAT := int64(binary.LittleEndian.Uint32(boot[36:40]))
		dataStart := (reserved + 2*sectorsPerFAT) * 512
		readmeBuf := make([]byte, 128)
		if _, err := f.ReadAt(readmeBuf, dataStart+sectorsPerCluster*512); err != nil {
			t.Fatal(err)
		}
		_ = f.Close()
		if !strings.Contains(string(readmeBuf), "Sparse FAT32") {
			t.Fatalf("README content missing: %q", string(readmeBuf))
		}
		gotSize, gotUsed := readUSBDriveStats(img)
		if gotSize != sizeMB || gotUsed > 16 {
			t.Fatalf("sparse stats unexpected: size=%d used=%d", gotSize, gotUsed)
		}
	}
}

func TestASCIIToHIDKeyMapping(t *testing.T) {
	if mod, code, ok := asciiToHIDKey('a'); !ok || mod != 0 || code != 0x04 {
		t.Fatalf("unexpected mapping for 'a': %x %x %v", mod, code, ok)
	}
	if mod, code, ok := asciiToHIDKey('A'); !ok || mod != 0x02 || code != 0x04 {
		t.Fatalf("unexpected mapping for 'A': %x %x %v", mod, code, ok)
	}
	if mod, code, ok := asciiToHIDKey('\n'); !ok || mod != 0 || code != 0x28 {
		t.Fatalf("unexpected mapping for Enter: %x %x %v", mod, code, ok)
	}
	if _, _, ok := asciiToHIDKey('中'); ok {
		t.Fatal("non-ASCII rune should be rejected")
	}
}

func TestBuildNFTLabRulesetAndMACNormalization(t *testing.T) {
	if m, err := NormalizeMAC("AA:BB:CC:DD:EE:FF"); err != nil || m != "aa:bb:cc:dd:ee:ff" {
		t.Fatalf("NormalizeMAC failed: %q %v", m, err)
	}
	if _, err := NormalizeMAC("not-a-mac"); err == nil {
		t.Fatal("invalid MAC should fail")
	}
	empty := BuildNFTLabRuleset(LabConfig{})
	if strings.Contains(empty, "table inet mysticks_lab {") {
		t.Fatalf("empty config should only delete table, got:\n%s", empty)
	}
	full := BuildNFTLabRuleset(LabConfig{
		TTLFixValue:      65,
		HotspotLimitMbps: 5,
		BlockedMACs:      []string{"AA:BB:CC:DD:EE:FF"},
	})
	for _, want := range []string{
		`oifname "wwan0" ip ttl set 65`,
		`oifname "wwan0" ip6 hoplimit set 65`,
		`iifname "wlan0" ether saddr aa:bb:cc:dd:ee:ff drop`,
		`iifname "wlan0" limit rate over 625 kbytes/second`,
		`oifname "wlan0" limit rate over 625 kbytes/second`,
	} {
		if !strings.Contains(full, want) {
			t.Fatalf("ruleset missing %q:\n%s", want, full)
		}
	}
}

func TestParseIWStationDump(t *testing.T) {
	raw := `Station aa:bb:cc:dd:ee:11 (on wlan0)
	inactive time:	120 ms
	rx bytes:	123456
	tx bytes:	987654
	signal:  	-52 [-52] dBm
Station aa:bb:cc:dd:ee:22 (on wlan0)
	rx bytes:	1000
	tx bytes:	2000
	signal:  	-71 dBm
`
	m := ParseIWStationDump(raw)
	if len(m) != 2 {
		t.Fatalf("expected 2 stations, got %d", len(m))
	}
	if s := m["aa:bb:cc:dd:ee:11"]; s.SignalRSSI != -52 || s.RxBytes != 123456 || s.TxBytes != 987654 {
		t.Fatalf("unexpected station 1: %+v", s)
	}
}

func TestSMSCommandWhitelistAndDedup(t *testing.T) {
	dir := t.TempDir()
	mgr := &smsCommandManager{path: filepath.Join(dir, "sms-cmd.json")}
	if err := mgr.update(true, []string{"13800138000"}, "#", []string{"old-key"}); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	// Stale pre-seeded key must never run
	if _, _, ok := mgr.tryClaim(ArchivedSMS{Key: "old-key", Number: "+8613800138000", Text: "#status", State: "received", Timestamp: now.Format(time.RFC3339)}, now); ok {
		t.Fatal("pre-seeded key must not execute")
	}
	// Non-whitelisted sender must be silently ignored
	if _, _, ok := mgr.tryClaim(ArchivedSMS{Key: "k1", Number: "13900000000", Text: "#status", State: "received", Timestamp: now.Format(time.RFC3339)}, now); ok {
		t.Fatal("non-whitelisted sender must not execute")
	}
	// Stale >10m message must be ignored
	if _, _, ok := mgr.tryClaim(ArchivedSMS{Key: "k2", Number: "+8613800138000", Text: "#status", State: "received", Timestamp: now.Add(-15 * time.Minute).Format(time.RFC3339)}, now); ok {
		t.Fatal("stale SMS must not execute")
	}
	// Valid whitelisted Chinese command with +86 prefix succeeds once
	cmd, arg, ok := mgr.tryClaim(ArchivedSMS{Key: "k3", Number: "+8613800138000", Text: "#热点开", State: "received", Timestamp: now.Format(time.RFC3339)}, now)
	if !ok || cmd != "wifi" || arg != "on" {
		t.Fatalf("expected wifi/on, got %q %q %v", cmd, arg, ok)
	}
	// Duplicate key rejected
	if _, _, ok := mgr.tryClaim(ArchivedSMS{Key: "k3", Number: "+8613800138000", Text: "#热点开", State: "received", Timestamp: now.Format(time.RFC3339)}, now.Add(30*time.Second)); ok {
		t.Fatal("duplicate key must not execute twice")
	}
}

func TestDropzoneUploadListDownloadDeleteAndSanitize(t *testing.T) {
	if _, err := SanitizeDropName("../etc/passwd"); err == nil {
		t.Fatal("path traversal must be rejected")
	}
	if _, err := SanitizeDropName(".hidden"); err == nil {
		t.Fatal("dotfile must be rejected")
	}

	dir := t.TempDir()
	srv := &Server{
		Controller:  NewController(nil, nil),
		Config:      NewConfigStore(filepath.Join(dir, "cfg.json")),
		DropzoneDir: filepath.Join(dir, "drop"),
	}
	h := srv.Handler()

	// Upload over loopback
	payload := []byte("hello-openstick-dropzone")
	req := httptest.NewRequest(http.MethodPost, "/api/v1/files/upload?name=test.txt", bytes.NewReader(payload))
	req.RemoteAddr = "127.0.0.1:50000"
	req.Header.Set("Content-Type", "application/octet-stream")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("upload status=%d body=%s", rec.Code, rec.Body.String())
	}

	// List
	req = httptest.NewRequest(http.MethodGet, "/api/v1/files", nil)
	req.RemoteAddr = "127.0.0.1:50000"
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("list status=%d", rec.Code)
	}
	var list DropzoneList
	if err := json.Unmarshal(rec.Body.Bytes(), &list); err != nil || len(list.Files) != 1 || list.Files[0].Name != "test.txt" {
		t.Fatalf("unexpected list: %+v err=%v", list, err)
	}

	// Download
	req = httptest.NewRequest(http.MethodGet, "/api/v1/files/download?name=test.txt", nil)
	req.RemoteAddr = "127.0.0.1:50000"
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || rec.Body.String() != string(payload) {
		t.Fatalf("download status=%d body=%q", rec.Code, rec.Body.String())
	}

	// Delete
	req = httptest.NewRequest(http.MethodPost, "/api/v1/files/delete", strings.NewReader(`{"name":"test.txt"}`))
	req.RemoteAddr = "127.0.0.1:50000"
	req.Header.Set("Content-Type", "application/json")
	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("delete status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestLabRoutesAreMacOnly(t *testing.T) {
	for _, p := range []string{
		"/api/v1/lab/cell-location",
		"/api/v1/lab/usb-gadget",
		"/api/v1/lab/usb-drive/rebuild",
		"/api/v1/lab/hid/jiggle",
		"/api/v1/lab/hid/jiggler",
		"/api/v1/lab/hid/type",
		"/api/v1/lab/ttl",
		"/api/v1/lab/hotspot-guard",
		"/api/v1/lab/smart-heal",
		"/api/v1/lab/sms-commands",
	} {
		pol := policyFor(p)
		if !pol.MacOnly {
			t.Errorf("%s must enforce MacOnly", p)
		}
	}
	if !policyFor("/api/v1/files/upload").RawBody {
		t.Error("/api/v1/files/upload must set RawBody=true")
	}
}
