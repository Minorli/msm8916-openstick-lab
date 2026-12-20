package agent

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseCellLocationInfo(t *testing.T) {
	sample := `[/dev/wwan0qmi0] Successfully got cell location info
Intrafrequency LTE Info
	UE In Idle: 'no'
	PLMN: '46001'
	Tracking Area Code: '52009'
	Global Cell ID: '212927283'
	EUTRA Absolute RF Channel Number: '1550' (E-UTRA band 3: 1800+)
	Serving Cell ID: '298'
	Cell [0]:
		Physical Cell ID: '298'
		RSRQ: '-15.7' dB
		RSRP: '-109.4' dBm
		RSSI: '-74.7' dBm
	Cell [1]:
		Physical Cell ID: '333'
		RSRQ: '-18.5' dB
		RSRP: '-114.1' dBm
		RSSI: '-86.4' dBm
Interfrequency LTE Info
	UE In Idle: 'no'
	Frequency [0]:
		EUTRA Absolute RF Channel Number: '1750' (E-UTRA band 3: 1800+)
		Cell [0]:
			Physical Cell ID: '412'
			RSRQ: '-12.1' dB
			RSRP: '-101.0' dBm
			RSSI: '-72.0' dBm
`
	rep := ParseCellLocationInfo(sample, "Successfully retrieved engine lock: none")
	if rep.PLMN != "46001" || rep.TAC != "52009" || rep.GlobalCellID != "212927283" || rep.EARFCN != 1550 || rep.ServingPCI != 298 {
		t.Fatalf("unexpected header fields: %+v", rep)
	}
	if rep.LocEngineLock != "none" {
		t.Fatalf("expected loc_engine_lock=none, got %q", rep.LocEngineLock)
	}
	if len(rep.Neighbors) != 3 {
		t.Fatalf("expected 3 cells, got %d: %+v", len(rep.Neighbors), rep.Neighbors)
	}
	if rep.Neighbors[0].Scope != "serving" || rep.Neighbors[0].PCI != 298 || rep.Neighbors[0].RSRP != -109.4 {
		t.Fatalf("unexpected serving cell: %+v", rep.Neighbors[0])
	}
	if rep.Neighbors[2].Scope != "inter" || rep.Neighbors[2].EARFCN != 1750 || rep.Neighbors[2].PCI != 412 {
		t.Fatalf("unexpected inter-freq cell: %+v", rep.Neighbors[2])
	}
}

func TestEnsureFAT16ImageCreatesValidBootSectorAndReadme(t *testing.T) {
	img := filepath.Join(t.TempDir(), "usb-drive.img")
	if err := ensureFAT16Image(img); err != nil {
		t.Fatalf("ensureFAT16Image failed: %v", err)
	}
	raw, err := os.ReadFile(img)
	if err != nil {
		t.Fatalf("read image failed: %v", err)
	}
	if len(raw) != usbDriveSizeBytes {
		t.Fatalf("expected size %d, got %d", usbDriveSizeBytes, len(raw))
	}
	if raw[510] != 0x55 || raw[511] != 0xAA {
		t.Fatalf("missing FAT boot signature 0x55AA")
	}
	if string(raw[43:54]) != "OPENSTICK  " || string(raw[54:62]) != "FAT16   " {
		t.Fatalf("unexpected volume/fs labels: %q / %q", string(raw[43:54]), string(raw[54:62]))
	}
	if !strings.Contains(string(raw), "OpenStick Emergency USB Drive") {
		t.Fatalf("expected README.TXT payload in FAT16 image")
	}
}

func TestLabRoutesAreMacOnly(t *testing.T) {
	for _, p := range []string{"/api/v1/lab/cell-location", "/api/v1/lab/usb-gadget", "/api/v1/lab/hid/jiggle", "/api/v1/lab/hid/jiggler"} {
		pol := policyFor(p)
		if !pol.MacOnly {
			t.Errorf("%s must be MacOnly", p)
		}
	}
	if !policyFor("/api/v1/lab/cell-location").Read {
		t.Error("cell-location must allow GET")
	}
	if policyFor("/api/v1/lab/usb-gadget").Read {
		t.Error("usb-gadget must not allow GET")
	}
}
