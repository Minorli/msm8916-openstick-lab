package agent

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	usbDriveImagePath = "/var/lib/mysticks/usb-drive.img"
	usbDriveSizeBytes = 16 * 1024 * 1024 // 16 MiB FAT16 emergency disk
	hidDevicePath     = "/dev/hidg0"
)

// Standard 3-button relative USB HID mouse report descriptor (4-byte reports: [buttons, dx, dy, wheel]).
var hidMouseReportDesc = []byte{
	0x05, 0x01, // Usage Page (Generic Desktop)
	0x09, 0x02, // Usage (Mouse)
	0xA1, 0x01, // Collection (Application)
	0x09, 0x01, //   Usage (Pointer)
	0xA1, 0x00, //   Collection (Physical)
	0x05, 0x09, //     Usage Page (Buttons)
	0x19, 0x01, //     Usage Minimum (1)
	0x29, 0x03, //     Usage Maximum (3)
	0x15, 0x00, //     Logical Minimum (0)
	0x25, 0x01, //     Logical Maximum (1)
	0x95, 0x03, //     Report Count (3)
	0x75, 0x01, //     Report Size (1)
	0x81, 0x02, //     Input (Data, Variable, Absolute)
	0x95, 0x01, //     Report Count (1)
	0x75, 0x05, //     Report Size (5)
	0x81, 0x01, //     Input (Constant)
	0x05, 0x01, //     Usage Page (Generic Desktop)
	0x09, 0x30, //     Usage (X)
	0x09, 0x31, //     Usage (Y)
	0x09, 0x38, //     Usage (Wheel)
	0x15, 0x81, //     Logical Minimum (-127)
	0x25, 0x7F, //     Logical Maximum (127)
	0x75, 0x08, //     Report Size (8)
	0x95, 0x03, //     Report Count (3)
	0x81, 0x06, //     Input (Data, Variable, Relative)
	0xC0, //   End Collection
	0xC0, // End Collection
}

type hidJiggler struct {
	mu     sync.Mutex
	active bool
	cancel context.CancelFunc
}

func (j *hidJiggler) isActive() bool {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.active
}

func (j *hidJiggler) set(enabled bool) error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if !enabled {
		if j.cancel != nil {
			j.cancel()
			j.cancel = nil
		}
		j.active = false
		return nil
	}
	if _, err := os.Stat(hidDevicePath); err != nil {
		return fmt.Errorf("未检测到虚拟鼠标设备 %s，请先开启「USB 虚拟 HID 鼠标」", hidDevicePath)
	}
	if j.active {
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	j.cancel = cancel
	j.active = true
	go func() {
		ticker := time.NewTicker(45 * time.Second)
		defer ticker.Stop()
		for {
			if err := writeHIDJiggle(hidDevicePath); err != nil {
				log.Printf("[lab-hid] jiggler stopped (%v)", err)
				j.mu.Lock()
				j.active = false
				j.cancel = nil
				j.mu.Unlock()
				return
			}
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}()
	return nil
}

func writeHIDJiggle(path string) error {
	f, err := os.OpenFile(path, os.O_WRONLY, 0)
	if err != nil {
		return fmt.Errorf("无法打开 %s（请先开启 USB 虚拟 HID 鼠标）: %w", path, err)
	}
	defer f.Close()
	// Nudge +1px X, pause briefly, then -1px X so cursor returns to its exact origin.
	if _, err := f.Write([]byte{0x00, 0x01, 0x00, 0x00}); err != nil {
		return fmt.Errorf("写入 HID 报告失败: %w", err)
	}
	time.Sleep(45 * time.Millisecond)
	if _, err := f.Write([]byte{0x00, 0xFF, 0x00, 0x00}); err != nil {
		return fmt.Errorf("写入 HID 回位报告失败: %w", err)
	}
	return nil
}

func readUSBLabGadgetState() (hidActive, massActive, massRO bool) {
	if _, err := os.Stat("/sys/kernel/config/usb_gadget/g1/configs/c1.1/hid.usb0"); err == nil {
		hidActive = true
	}
	if _, err := os.Stat("/sys/kernel/config/usb_gadget/g1/configs/c1.1/mass_storage.usb0"); err == nil {
		massActive = true
		if raw, err := os.ReadFile("/sys/kernel/config/usb_gadget/g1/functions/mass_storage.usb0/lun.0/ro"); err == nil {
			massRO = strings.TrimSpace(string(raw)) != "0"
		} else {
			massRO = true
		}
	}
	return
}

// ensureFAT16Image creates a minimal, standards-compliant 16 MiB FAT16 disk image
// containing README.TXT without requiring external mkfs.vfat / dosfstools binaries.
func ensureFAT16Image(path string) error {
	if st, err := os.Stat(path); err == nil && st.Size() >= 4*1024*1024 {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	f, err := os.Create(path + ".tmp")
	if err != nil {
		return err
	}
	defer func() {
		_ = f.Close()
		_ = os.Remove(path + ".tmp")
	}()
	if err := f.Truncate(usbDriveSizeBytes); err != nil {
		return err
	}

	const (
		bytesPerSector  = 512
		sectorsPerClust = 4 // 2 KiB cluster
		reservedSectors = 1
		numFATs         = 2
		rootEntries     = 512 // 32 sectors
		totalSectors    = usbDriveSizeBytes / bytesPerSector
		sectorsPerFAT   = 32 // 32 * 256 = 8192 clusters (covers 32768/4 = 8192)
	)

	// 1. FAT16 Boot Sector (sector 0)
	boot := make([]byte, bytesPerSector)
	boot[0], boot[1], boot[2] = 0xEB, 0x3C, 0x90
	copy(boot[3:11], "MYSTICKS")
	binary.LittleEndian.PutUint16(boot[11:13], bytesPerSector)
	boot[13] = sectorsPerClust
	binary.LittleEndian.PutUint16(boot[14:16], reservedSectors)
	boot[16] = numFATs
	binary.LittleEndian.PutUint16(boot[17:19], rootEntries)
	binary.LittleEndian.PutUint16(boot[19:21], totalSectors)
	boot[21] = 0xF8 // fixed/removable media
	binary.LittleEndian.PutUint16(boot[22:24], sectorsPerFAT)
	binary.LittleEndian.PutUint16(boot[24:26], 63)
	binary.LittleEndian.PutUint16(boot[26:28], 255)
	boot[36] = 0x80
	boot[38] = 0x29
	binary.LittleEndian.PutUint32(boot[39:43], 0x19171679)
	copy(boot[43:54], "OPENSTICK  ")
	copy(boot[54:62], "FAT16   ")
	boot[510], boot[511] = 0x55, 0xAA
	if _, err := f.WriteAt(boot, 0); err != nil {
		return err
	}

	// 2. FAT1 & FAT2 (cluster 0/1 reserved, cluster 2 = EOF for README.TXT)
	fat := make([]byte, bytesPerSector)
	binary.LittleEndian.PutUint16(fat[0:2], 0xFFF8)
	binary.LittleEndian.PutUint16(fat[2:4], 0xFFFF)
	binary.LittleEndian.PutUint16(fat[4:6], 0xFFFF)
	if _, err := f.WriteAt(fat, reservedSectors*bytesPerSector); err != nil {
		return err
	}
	if _, err := f.WriteAt(fat, (reservedSectors+sectorsPerFAT)*bytesPerSector); err != nil {
		return err
	}

	// 3. Root Directory (volume label + README.TXT)
	readme := "OpenStick Emergency USB Drive (MySticks v" + AgentVersion + ")\r\n" +
		"Managed by stickd over Linux USB Composite Gadget (usb_f_mass_storage).\r\n" +
		"Switch between Read-Only and Read-Write mode inside MySticks -> Device -> Hardware Lab.\r\n"
	rootOff := int64(reservedSectors+numFATs*sectorsPerFAT) * bytesPerSector
	dir := make([]byte, bytesPerSector)
	// Entry 0: Volume Label
	copy(dir[0:11], "OPENSTICK  ")
	dir[11] = 0x08
	// Entry 1: README.TXT
	copy(dir[32:43], "README  TXT")
	dir[43] = 0x20
	binary.LittleEndian.PutUint16(dir[58:60], 2) // first cluster = 2
	binary.LittleEndian.PutUint32(dir[60:64], uint32(len(readme)))
	if _, err := f.WriteAt(dir, rootOff); err != nil {
		return err
	}

	// 4. Data Cluster 2 (README.TXT contents)
	rootDirSectors := (rootEntries * 32) / bytesPerSector
	dataOff := int64(reservedSectors+numFATs*sectorsPerFAT+rootDirSectors) * bytesPerSector
	if _, err := f.WriteAt([]byte(readme), dataOff); err != nil {
		return err
	}
	if err := f.Sync(); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(path+".tmp", path)
}

func (c *Controller) SetUSBLabGadget(ctx context.Context, enableHID, enableMassStorage, massStorageRO bool) error {
	if !enableHID {
		_ = c.jiggler.set(false)
	}
	if enableMassStorage {
		if err := ensureFAT16Image(usbDriveImagePath); err != nil {
			return fmt.Errorf("准备应急 U 盘镜像失败: %w", err)
		}
	}

	// Detect currently active USB network protocol so we keep it intact.
	mode := "CDC NCM"
	if matches, err := filepath.Glob("/sys/kernel/config/usb_gadget/g1/configs/c1.1/*"); err == nil {
		var funcs []string
		for _, m := range matches {
			if target, err := os.Readlink(m); err == nil {
				funcs = append(funcs, filepath.Base(target))
			}
		}
		if detected := DetectUSBProtocol(funcs); detected == "CDC NCM" || detected == "CDC ECM" || detected == "RNDIS" {
			mode = detected
		}
	}

	var funcDir, devClass, devSubClass, devProto, pid, osDescUse, netMod string
	switch mode {
	case "CDC NCM":
		funcDir, devClass, devSubClass, devProto, pid, osDescUse, netMod = "ncm.usb0", "0xef", "0x02", "0x01", "0xd002", "0", "usb_f_ncm"
	case "CDC ECM":
		funcDir, devClass, devSubClass, devProto, pid, osDescUse, netMod = "ecm.usb0", "0xef", "0x02", "0x01", "0xd003", "0", "usb_f_ecm"
	default:
		funcDir, devClass, devSubClass, devProto, pid, osDescUse, netMod = "rndis.rndis.1", "0x00", "0x00", "0x00", "0xd001", "1", "usb_f_rndis"
	}

	hostName, _ := os.Hostname()
	devMAC, hostMAC := USBMACs(ExtractLabel(hostName), boardID())

	// Write raw HID mouse report descriptor to /run/mysticks/hid-mouse.bin for the switch script.
	hidDescPath := "/run/mysticks/hid-mouse.bin"
	if enableHID {
		if err := writeAtomic(hidDescPath, hidMouseReportDesc, 0o600); err != nil {
			return err
		}
	}

	var extraSetup strings.Builder
	if enableHID {
		extraSetup.WriteString(fmt.Sprintf(`modprobe usb_f_hid 2>/dev/null || true
mkdir -p "$G/functions/hid.usb0"
echo 2 > "$G/functions/hid.usb0/protocol"
echo 1 > "$G/functions/hid.usb0/subclass"
echo 4 > "$G/functions/hid.usb0/report_length"
cat "%s" > "$G/functions/hid.usb0/report_desc"
ln -s "$G/functions/hid.usb0" "$G/configs/c1.1/hid.usb0"
`, hidDescPath))
	}
	if enableMassStorage {
		roFlag := "1"
		if !massStorageRO {
			roFlag = "0"
		}
		extraSetup.WriteString(fmt.Sprintf(`modprobe usb_f_mass_storage 2>/dev/null || true
mkdir -p "$G/functions/mass_storage.usb0/lun.0"
echo 1 > "$G/functions/mass_storage.usb0/lun.0/removable" 2>/dev/null || true
echo %s > "$G/functions/mass_storage.usb0/lun.0/ro"
echo "%s" > "$G/functions/mass_storage.usb0/lun.0/file"
ln -s "$G/functions/mass_storage.usb0" "$G/configs/c1.1/mass_storage.usb0"
`, roFlag, usbDriveImagePath))
	}

	script := fmt.Sprintf(`#!/bin/sh
set -u
exec >/run/mysticks/usb-switch.log 2>&1
G=/sys/kernel/config/usb_gadget/g1
UDC=$(ls /sys/class/udc | head -n 1)
sleep 0.4
echo "" > "$G/UDC" || true
pkill -x adbd || true
sleep 0.5
for l in "$G/configs/c1.1"/*; do
    [ -L "$l" ] || continue
    target=$(basename "$(readlink "$l")")
    case "$target" in
        ffs.*) ;;
        *) rm -f "$l" ;;
    esac
done
for d in "$G/functions"/rndis.* "$G/functions"/ecm.* "$G/functions"/ncm.* "$G/functions"/hid.* "$G/functions"/mass_storage.*; do
    if [ -d "$d" ]; then
        [ -f "$d/lun.0/file" ] && echo "" > "$d/lun.0/file" 2>/dev/null || true
        rmdir "$d" 2>/dev/null || true
    fi
done
modprobe %s 2>/dev/null || true
echo %s > "$G/os_desc/use" 2>/dev/null || true
echo %s > "$G/bDeviceClass" || true
echo %s > "$G/bDeviceSubClass" || true
echo %s > "$G/bDeviceProtocol" || true
echo %s > "$G/idProduct" || true
mkdir -p "$G/functions/%s"
echo "%s" > "$G/functions/%s/dev_addr" || true
echo "%s" > "$G/functions/%s/host_addr" || true
ln -s "$G/functions/%s" "$G/configs/c1.1/%s"
%s
umount /dev/usb-ffs/adb || true
mkdir -p /dev/usb-ffs/adb
mount -t functionfs adb /dev/usb-ffs/adb
adbd -D &
i=0
while [ ! -e /dev/usb-ffs/adb/ep1 ] && [ "$i" -lt 30 ]; do
    sleep 0.2
    i=$((i + 1))
done
if ! echo "$UDC" > "$G/UDC"; then
    pkill -x adbd || true
    umount /dev/usb-ffs/adb || true
    /usr/sbin/linux-usb-gadget setup || true
fi
sleep 1.5
nmcli -c no con up usb || true
`, netMod, osDescUse, devClass, devSubClass, devProto, pid, funcDir, devMAC, funcDir, hostMAC, funcDir, funcDir, funcDir, extraSetup.String())

	if err := writeAtomic(usbSwitchScript, []byte(script), 0o700); err != nil {
		return err
	}
	unit := fmt.Sprintf("mysticks-usb-switch-%d", time.Now().UnixNano())
	_, err := c.Runner.Run(ctx, "systemd-run", "-p", "KillMode=none", "--unit="+unit, "--collect", "/bin/sh", usbSwitchScript)
	return err
}

type CellNeighbor struct {
	PCI    int     `json:"pci"`
	EARFCN int     `json:"earfcn,omitempty"`
	RSRP   float64 `json:"rsrp"`
	RSRQ   float64 `json:"rsrq"`
	RSSI   float64 `json:"rssi"`
	Scope  string  `json:"scope"` // "serving" | "intra" | "inter"
}

type CellLocationReport struct {
	CheckedAt     int64          `json:"checked_at"`
	PLMN          string         `json:"plmn"`
	TAC           string         `json:"tac"`
	GlobalCellID  string         `json:"global_cell_id"`
	EARFCN        int            `json:"earfcn"`
	Band          string         `json:"band"`
	ServingPCI    int            `json:"serving_pci"`
	LocEngineLock string         `json:"loc_engine_lock"`
	Neighbors     []CellNeighbor `json:"neighbors"`
}

func ParseCellLocationInfo(raw, locRaw string) CellLocationReport {
	rep := CellLocationReport{
		CheckedAt: time.Now().Unix(),
		Neighbors: []CellNeighbor{},
	}
	if strings.Contains(locRaw, "engine lock:") {
		for _, line := range nonEmptyLines(locRaw) {
			if idx := strings.Index(line, "engine lock:"); idx >= 0 {
				rep.LocEngineLock = strings.TrimSpace(line[idx+len("engine lock:"):])
			}
		}
	}

	section := ""
	currentEARFCN := 0
	var cur *CellNeighbor
	flush := func() {
		if cur == nil {
			return
		}
		if cur.PCI == rep.ServingPCI && section == "intra" {
			cur.Scope = "serving"
		}
		rep.Neighbors = append(rep.Neighbors, *cur)
		cur = nil
	}

	for _, rawLine := range strings.Split(raw, "\n") {
		line := strings.TrimSpace(rawLine)
		switch {
		case strings.HasPrefix(line, "Intrafrequency LTE Info"):
			flush()
			section = "intra"
		case strings.HasPrefix(line, "Interfrequency LTE Info"):
			flush()
			section = "inter"
		case strings.HasPrefix(line, "PLMN:"):
			rep.PLMN = stripSingleQuotes(afterColon(line))
		case strings.HasPrefix(line, "Tracking Area Code:"):
			rep.TAC = stripSingleQuotes(afterColon(line))
		case strings.HasPrefix(line, "Global Cell ID:"):
			rep.GlobalCellID = stripSingleQuotes(afterColon(line))
		case strings.HasPrefix(line, "EUTRA Absolute RF Channel Number:"):
			val := afterColon(line)
			if q := firstQuoted(val); q != "" {
				if n, err := strconv.Atoi(q); err == nil {
					currentEARFCN = n
					if section == "intra" && rep.EARFCN == 0 {
						rep.EARFCN = n
					}
				}
			}
			if lp := strings.Index(val, "("); lp >= 0 {
				if rp := strings.Index(val[lp:], ")"); rp > 1 && section == "intra" && rep.Band == "" {
					rep.Band = strings.TrimSpace(val[lp+1 : lp+rp])
				}
			}
		case strings.HasPrefix(line, "Serving Cell ID:"):
			if n, err := strconv.Atoi(stripSingleQuotes(afterColon(line))); err == nil {
				rep.ServingPCI = n
			}
		case strings.HasPrefix(line, "Cell ["):
			flush()
			scope := section
			if scope == "" {
				scope = "intra"
			}
			cur = &CellNeighbor{EARFCN: currentEARFCN, Scope: scope}
		case cur != nil && strings.HasPrefix(line, "Physical Cell ID:"):
			cur.PCI, _ = strconv.Atoi(stripSingleQuotes(afterColon(line)))
		case cur != nil && strings.HasPrefix(line, "RSRP:"):
			cur.RSRP, _ = strconv.ParseFloat(firstQuoted(afterColon(line)), 64)
		case cur != nil && strings.HasPrefix(line, "RSRQ:"):
			cur.RSRQ, _ = strconv.ParseFloat(firstQuoted(afterColon(line)), 64)
		case cur != nil && strings.HasPrefix(line, "RSSI:"):
			cur.RSSI, _ = strconv.ParseFloat(firstQuoted(afterColon(line)), 64)
		}
	}
	flush()
	return rep
}

func afterColon(line string) string {
	if i := strings.Index(line, ":"); i >= 0 {
		return strings.TrimSpace(line[i+1:])
	}
	return ""
}

func stripSingleQuotes(s string) string {
	return strings.Trim(strings.TrimSpace(s), "'")
}

func firstQuoted(s string) string {
	i := strings.Index(s, "'")
	if i < 0 {
		return ""
	}
	j := strings.Index(s[i+1:], "'")
	if j < 0 {
		return ""
	}
	return s[i+1 : i+1+j]
}

func (c *Controller) GetCellLocation(ctx context.Context) (CellLocationReport, error) {
	cellRaw, err := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--nas-get-cell-location-info")
	if err != nil {
		return CellLocationReport{}, fmt.Errorf("基站邻区探测失败: %s", strings.TrimSpace(cellRaw))
	}
	locRaw, _ := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--loc-get-engine-lock")
	return ParseCellLocationInfo(cellRaw, locRaw), nil
}

// --- HTTP Handlers (all MacOnly) ---

func (s *Server) handleLabCellLocation(w http.ResponseWriter, r *http.Request) {
	rep, err := s.Controller.GetCellLocation(r.Context())
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, rep)
}

func (s *Server) handleLabUSBGadget(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		HID           bool `json:"hid"`
		MassStorage   bool `json:"mass_storage"`
		MassStorageRO *bool `json:"mass_storage_ro"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	ro := true
	if req.MassStorageRO != nil {
		ro = *req.MassStorageRO
	}
	if err := s.Controller.SetUSBLabGadget(r.Context(), req.HID, req.MassStorage, ro); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "hid": req.HID, "mass_storage": req.MassStorage, "mass_storage_ro": ro})
}

func (s *Server) handleLabHIDJiggle(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	if err := writeHIDJiggle(hidDevicePath); err != nil {
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	s.Controller.timeline.add("硬件实验箱：已触发 USB 虚拟鼠标微移")
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleLabHIDJiggler(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.jiggler.set(req.Enabled); err != nil {
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	if req.Enabled {
		s.Controller.timeline.add("硬件实验箱：已开启自动防锁屏（45s 微移）")
	} else {
		s.Controller.timeline.add("硬件实验箱：已关闭自动防锁屏")
	}
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "enabled": req.Enabled})
}
