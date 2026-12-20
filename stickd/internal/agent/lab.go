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
	"syscall"
	"time"
)

const (
	usbDriveImagePath     = "/var/lib/mysticks/usb-drive.img"
	defaultUSBDriveSizeMB = 512
	minRootFreeHeadroomMB = 1024
	hidDevicePath         = "/dev/hidg0"
)

// Composite USB HID report descriptor (single IN endpoint):
//   - Report ID 1: 3-button relative mouse (5 bytes: [0x01, buttons, dx, dy, wheel])
//   - Report ID 2: Standard 6-key rollover keyboard (9 bytes: [0x02, mod, 0x00, k1..k6])
var hidCompositeReportDesc = []byte{
	// --- Report ID 1: Mouse ---
	0x05, 0x01, // Usage Page (Generic Desktop)
	0x09, 0x02, // Usage (Mouse)
	0xA1, 0x01, // Collection (Application)
	0x85, 0x01, //   Report ID (1)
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

	// --- Report ID 2: Keyboard ---
	0x05, 0x01, // Usage Page (Generic Desktop)
	0x09, 0x06, // Usage (Keyboard)
	0xA1, 0x01, // Collection (Application)
	0x85, 0x02, //   Report ID (2)
	0x05, 0x07, //   Usage Page (Keyboard/Keypad)
	0x19, 0xE0, //   Usage Minimum (Left Control)
	0x29, 0xE7, //   Usage Maximum (Right GUI)
	0x15, 0x00, //   Logical Minimum (0)
	0x25, 0x01, //   Logical Maximum (1)
	0x75, 0x01, //   Report Size (1)
	0x95, 0x08, //   Report Count (8)
	0x81, 0x02, //   Input (Data, Variable, Absolute) - Modifier byte
	0x95, 0x01, //   Report Count (1)
	0x75, 0x08, //   Report Size (8)
	0x81, 0x01, //   Input (Constant) - Reserved byte
	0x95, 0x06, //   Report Count (6)
	0x75, 0x08, //   Report Size (8)
	0x15, 0x00, //   Logical Minimum (0)
	0x25, 0x65, //   Logical Maximum (101)
	0x05, 0x07, //   Usage Page (Keyboard/Keypad)
	0x19, 0x00, //   Usage Minimum (0)
	0x29, 0x65, //   Usage Maximum (101)
	0x81, 0x00, //   Input (Data, Array) - 6 keycodes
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
		return fmt.Errorf("未检测到虚拟 HID 设备 %s，请先开启「USB 虚拟 HID 键鼠」", hidDevicePath)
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
		return fmt.Errorf("无法打开 %s（请先开启 USB 虚拟 HID 键鼠）: %w", path, err)
	}
	defer f.Close()
	// Report ID 1 (Mouse): nudge +1px X, pause briefly, then -1px X so cursor returns to exact origin.
	if _, err := f.Write([]byte{0x01, 0x00, 0x01, 0x00, 0x00}); err != nil {
		return fmt.Errorf("写入 HID 报告失败: %w", err)
	}
	time.Sleep(45 * time.Millisecond)
	if _, err := f.Write([]byte{0x01, 0x00, 0xFF, 0x00, 0x00}); err != nil {
		return fmt.Errorf("写入 HID 回位报告失败: %w", err)
	}
	return nil
}

// asciiToHIDKey maps printable ASCII + Enter/Tab to USB HID Usage ID & modifier byte (0x02 = Left Shift).
func asciiToHIDKey(r rune) (mod byte, code byte, ok bool) {
	const shift byte = 0x02
	switch {
	case r >= 'a' && r <= 'z':
		return 0, byte(0x04 + (r - 'a')), true
	case r >= 'A' && r <= 'Z':
		return shift, byte(0x04 + (r - 'A')), true
	case r >= '1' && r <= '9':
		return 0, byte(0x1E + (r - '1')), true
	case r == '0':
		return 0, 0x27, true
	}
	table := map[rune][2]byte{
		'\n': {0, 0x28}, '\r': {0, 0x28}, '\t': {0, 0x2B}, ' ': {0, 0x2C},
		'-': {0, 0x2D}, '_': {shift, 0x2D},
		'=': {0, 0x2E}, '+': {shift, 0x2E},
		'[': {0, 0x2F}, '{': {shift, 0x2F},
		']': {0, 0x30}, '}': {shift, 0x30},
		'\\': {0, 0x31}, '|': {shift, 0x31},
		';': {0, 0x33}, ':': {shift, 0x33},
		'\'': {0, 0x34}, '"': {shift, 0x34},
		'`': {0, 0x35}, '~': {shift, 0x35},
		',': {0, 0x36}, '<': {shift, 0x36},
		'.': {0, 0x37}, '>': {shift, 0x37},
		'/': {0, 0x38}, '?': {shift, 0x38},
		'!': {shift, 0x1E}, '@': {shift, 0x1F}, '#': {shift, 0x20},
		'$': {shift, 0x21}, '%': {shift, 0x22}, '^': {shift, 0x23},
		'&': {shift, 0x24}, '*': {shift, 0x25}, '(': {shift, 0x26}, ')': {shift, 0x27},
	}
	if pair, found := table[r]; found {
		return pair[0], pair[1], true
	}
	return 0, 0, false
}

func writeHIDKeyboardText(path, text string, pressEnter bool) (int, error) {
	if len(text) == 0 && !pressEnter {
		return 0, fmt.Errorf("输入内容不能为空")
	}
	if len(text) > 512 {
		return 0, fmt.Errorf("单次键入上限 512 字符")
	}
	type stroke struct{ mod, code byte }
	strokes := make([]stroke, 0, len(text)+1)
	for _, r := range text {
		mod, code, ok := asciiToHIDKey(r)
		if !ok {
			return 0, fmt.Errorf("仅支持标准 ASCII 字符、换行与制表符（不支持 %q）", r)
		}
		strokes = append(strokes, stroke{mod, code})
	}
	if pressEnter {
		strokes = append(strokes, stroke{0, 0x28})
	}
	f, err := os.OpenFile(path, os.O_WRONLY, 0)
	if err != nil {
		return 0, fmt.Errorf("无法打开 %s（请先开启 USB 虚拟 HID 键鼠）: %w", path, err)
	}
	defer f.Close()
	release := []byte{0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00}
	for _, s := range strokes {
		press := []byte{0x02, s.mod, 0x00, s.code, 0x00, 0x00, 0x00, 0x00, 0x00}
		if _, err := f.Write(press); err != nil {
			return 0, fmt.Errorf("发送按键失败: %w", err)
		}
		time.Sleep(14 * time.Millisecond)
		if _, err := f.Write(release); err != nil {
			return 0, fmt.Errorf("释放按键失败: %w", err)
		}
		time.Sleep(14 * time.Millisecond)
	}
	return len(strokes), nil
}

func readUSBLabGadgetState() (hidActive, massActive, massRO, acmActive bool) {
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
	if _, err := os.Stat("/sys/kernel/config/usb_gadget/g1/configs/c1.1/acm.usb0"); err == nil {
		acmActive = true
	}
	return
}

func validUSBDriveSizeMB(sizeMB int) int {
	switch sizeMB {
	case 128, 512, 1024, 2048:
		return sizeMB
	default:
		return defaultUSBDriveSizeMB
	}
}

func readUSBDriveStats(path string) (sizeMB, usedMB int) {
	st, err := os.Stat(path)
	if err != nil {
		return 0, 0
	}
	sizeMB = int(st.Size() / (1024 * 1024))
	if sys, ok := st.Sys().(*syscall.Stat_t); ok {
		usedBytes := uint64(sys.Blocks) * 512
		usedMB = int((usedBytes + 1024*1024 - 1) / (1024 * 1024))
		if usedMB > sizeMB {
			usedMB = sizeMB
		}
	}
	return sizeMB, usedMB
}

func checkDiskFreeHeadroom(dir string, extraNeededBytes uint64) error {
	var st syscall.Statfs_t
	if err := syscall.Statfs(dir, &st); err != nil {
		return nil // Non-fatal if statfs unavailable in sandboxed tests
	}
	avail := uint64(st.Bavail) * uint64(st.Bsize)
	minKeep := uint64(minRootFreeHeadroomMB) * 1024 * 1024
	if avail < minKeep+extraNeededBytes {
		return fmt.Errorf("设备存储余量不足（当前可用 %d MB，需至少保留 %d MB 系统安全空间）",
			avail/(1024*1024), minRootFreeHeadroomMB)
	}
	return nil
}

// ensureFAT32Image creates a standards-compliant sparse FAT32 disk image (128/512/1024/2048 MiB)
// containing volume label OPENSTICK and README.TXT without external mkfs.vfat binaries.
// Because it uses os.Truncate, only ~32-256 KiB of physical eMMC blocks are written until files are copied in.
func ensureFAT32Image(path string, sizeMB int, forceRecreate bool) error {
	sizeMB = validUSBDriveSizeMB(sizeMB)
	totalBytes := int64(sizeMB) * 1024 * 1024
	if !forceRecreate {
		if st, err := os.Stat(path); err == nil && st.Size() == totalBytes {
			return nil
		}
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	// Enforce at least 1 GiB free headroom on rootfs for the sparse metadata + breathing room.
	if err := checkDiskFreeHeadroom(dir, 16*1024*1024); err != nil {
		return err
	}

	const (
		bytesPerSector  = 512
		reservedSectors = 32
		numFATs         = 2
	)
	// FAT32 strictly requires >= 65525 data clusters.
	// 128 MiB -> 2 sectors/cluster (1 KiB, ~130k clusters); >= 512 MiB -> 8 sectors/cluster (4 KiB, >= 130k clusters).
	sectorsPerCluster := 8
	if sizeMB <= 256 {
		sectorsPerCluster = 2
	}
	totalSectors := uint32(totalBytes / bytesPerSector)
	var sectorsPerFAT uint32
	for i := 0; i < 4; i++ {
		dataSectors := totalSectors - reservedSectors - numFATs*sectorsPerFAT
		clusters := dataSectors / uint32(sectorsPerCluster)
		sectorsPerFAT = ((clusters+2)*4 + bytesPerSector - 1) / bytesPerSector
	}
	dataSectors := totalSectors - reservedSectors - numFATs*sectorsPerFAT
	totalClusters := dataSectors / uint32(sectorsPerCluster)
	if totalClusters < 65525 {
		return fmt.Errorf("FAT32 簇数计算异常 (%d < 65525)", totalClusters)
	}

	f, err := os.Create(path + ".tmp")
	if err != nil {
		return err
	}
	defer func() {
		_ = f.Close()
		_ = os.Remove(path + ".tmp")
	}()
	if err := f.Truncate(totalBytes); err != nil {
		return err
	}

	// 1. FAT32 Boot Sector (Sector 0) + Backup Boot Sector (Sector 6)
	boot := make([]byte, bytesPerSector)
	boot[0], boot[1], boot[2] = 0xEB, 0x58, 0x90
	copy(boot[3:11], "MSDOS5.0")
	binary.LittleEndian.PutUint16(boot[11:13], bytesPerSector)
	boot[13] = byte(sectorsPerCluster)
	binary.LittleEndian.PutUint16(boot[14:16], reservedSectors)
	boot[16] = numFATs
	binary.LittleEndian.PutUint16(boot[17:19], 0) // RootEntryCount = 0 for FAT32
	binary.LittleEndian.PutUint16(boot[19:21], 0) // TotalSectors16 = 0 for FAT32
	boot[21] = 0xF8                               // Media descriptor (fixed/removable disk)
	binary.LittleEndian.PutUint16(boot[22:24], 0) // FATSize16 = 0 for FAT32
	binary.LittleEndian.PutUint16(boot[24:26], 63)
	binary.LittleEndian.PutUint16(boot[26:28], 255)
	binary.LittleEndian.PutUint32(boot[28:32], 0)
	binary.LittleEndian.PutUint32(boot[32:36], totalSectors)
	binary.LittleEndian.PutUint32(boot[36:40], sectorsPerFAT)
	binary.LittleEndian.PutUint16(boot[40:42], 0) // ExtFlags
	binary.LittleEndian.PutUint16(boot[42:44], 0) // FSVersion 0.0
	binary.LittleEndian.PutUint32(boot[44:48], 2) // RootCluster = 2
	binary.LittleEndian.PutUint16(boot[48:50], 1) // FSInfo sector = 1
	binary.LittleEndian.PutUint16(boot[50:52], 6) // BackupBootSector = 6
	boot[64] = 0x80
	boot[66] = 0x29
	binary.LittleEndian.PutUint32(boot[67:71], uint32(time.Now().Unix()))
	copy(boot[71:82], "OPENSTICK  ")
	copy(boot[82:90], "FAT32   ")
	boot[510], boot[511] = 0x55, 0xAA

	if _, err := f.WriteAt(boot, 0); err != nil {
		return err
	}
	if _, err := f.WriteAt(boot, 6*bytesPerSector); err != nil {
		return err
	}

	// 2. FSInfo Sector (Sector 1 & Backup Sector 7)
	fsi := make([]byte, bytesPerSector)
	binary.LittleEndian.PutUint32(fsi[0:4], 0x41615252)
	binary.LittleEndian.PutUint32(fsi[484:488], 0x61417272)
	binary.LittleEndian.PutUint32(fsi[488:492], totalClusters-2) // Clusters 2 (root) & 3 (README) used
	binary.LittleEndian.PutUint32(fsi[492:496], 4)               // Next free cluster hint
	binary.LittleEndian.PutUint32(fsi[508:512], 0xAA550000)
	if _, err := f.WriteAt(fsi, 1*bytesPerSector); err != nil {
		return err
	}
	if _, err := f.WriteAt(fsi, 7*bytesPerSector); err != nil {
		return err
	}

	// 3. FAT1 and FAT2 first sector
	fat := make([]byte, bytesPerSector)
	binary.LittleEndian.PutUint32(fat[0:4], 0x0FFFFFF8)   // Media type
	binary.LittleEndian.PutUint32(fat[4:8], 0x0FFFFFFF)   // Clean shutdown
	binary.LittleEndian.PutUint32(fat[8:12], 0x0FFFFFFF)  // Cluster 2: Root Dir EOC
	binary.LittleEndian.PutUint32(fat[12:16], 0x0FFFFFFF) // Cluster 3: README.TXT EOC
	fat1Off := int64(reservedSectors) * bytesPerSector
	fat2Off := int64(reservedSectors+sectorsPerFAT) * bytesPerSector
	if _, err := f.WriteAt(fat, fat1Off); err != nil {
		return err
	}
	if _, err := f.WriteAt(fat, fat2Off); err != nil {
		return err
	}

	// 4. Data Region: Cluster 2 (Root Directory) + Cluster 3 (README.TXT)
	readme := fmt.Sprintf("OpenStick Emergency USB Drive (%d MiB Sparse FAT32)\r\n"+
		"Managed by MySticks / stickd over Linux USB Composite Gadget (usb_f_mass_storage).\r\n"+
		"Switch Read-Only / Read-Write or resize inside MySticks -> Device -> Hardware Lab.\r\n", sizeMB)
	clusterSize := int64(sectorsPerCluster) * bytesPerSector
	dataStartOff := int64(reservedSectors+numFATs*sectorsPerFAT) * bytesPerSector

	rootDir := make([]byte, bytesPerSector)
	// Entry 0: Volume Label
	copy(rootDir[0:11], "OPENSTICK  ")
	rootDir[11] = 0x08
	// Entry 1: README.TXT (First cluster = 3)
	copy(rootDir[32:43], "README  TXT")
	rootDir[43] = 0x20
	binary.LittleEndian.PutUint16(rootDir[52:54], 0) // Cluster High = 0
	binary.LittleEndian.PutUint16(rootDir[58:60], 3) // Cluster Low = 3
	binary.LittleEndian.PutUint32(rootDir[60:64], uint32(len(readme)))
	if _, err := f.WriteAt(rootDir, dataStartOff); err != nil {
		return err
	}
	if _, err := f.WriteAt([]byte(readme), dataStartOff+clusterSize); err != nil {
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

func (c *Controller) SetUSBLabGadget(ctx context.Context, enableHID, enableMassStorage, massStorageRO bool, sizeMB int, enableACM bool) error {
	if !enableHID {
		_ = c.jiggler.set(false)
	}
	if sizeMB <= 0 {
		sizeMB = validUSBDriveSizeMB(c.labConfig().USBDriveSizeMB)
	} else {
		sizeMB = validUSBDriveSizeMB(sizeMB)
		_ = c.updateLabConfig(func(lc *LabConfig) { lc.USBDriveSizeMB = sizeMB })
	}
	if enableMassStorage {
		if err := ensureFAT32Image(usbDriveImagePath, sizeMB, false); err != nil {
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

	// Write composite Mouse+Keyboard HID report descriptor to /run/mysticks/hid-composite.bin
	hidDescPath := "/run/mysticks/hid-composite.bin"
	if enableHID {
		if err := writeAtomic(hidDescPath, hidCompositeReportDesc, 0o600); err != nil {
			return err
		}
	}

	var extraSetup strings.Builder
	if enableHID {
		extraSetup.WriteString(fmt.Sprintf(`modprobe usb_f_hid 2>/dev/null || true
mkdir -p "$G/functions/hid.usb0"
echo 0 > "$G/functions/hid.usb0/protocol"
echo 0 > "$G/functions/hid.usb0/subclass"
echo 9 > "$G/functions/hid.usb0/report_length"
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
	acmPost := "systemctl stop serial-getty@ttyGS0.service 2>/dev/null || true"
	if enableACM {
		extraSetup.WriteString(`modprobe usb_f_acm 2>/dev/null || true
mkdir -p "$G/functions/acm.usb0"
ln -s "$G/functions/acm.usb0" "$G/configs/c1.1/acm.usb0"
`)
		acmPost = "systemctl start serial-getty@ttyGS0.service 2>/dev/null || true"
	}

	script := fmt.Sprintf(`#!/bin/sh
set -u
exec >/run/mysticks/usb-switch.log 2>&1
G=/sys/kernel/config/usb_gadget/g1
UDC=$(ls /sys/class/udc | head -n 1)
sleep 0.4
systemctl stop serial-getty@ttyGS0.service 2>/dev/null || true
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
for d in "$G/functions"/rndis.* "$G/functions"/ecm.* "$G/functions"/ncm.* "$G/functions"/hid.* "$G/functions"/mass_storage.* "$G/functions"/acm.*; do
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
%s
sleep 1.5
nmcli -c no con up usb || true
`, netMod, osDescUse, devClass, devSubClass, devProto, pid, funcDir, devMAC, funcDir, hostMAC, funcDir, funcDir, funcDir, extraSetup.String(), acmPost)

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
	for _, line := range strings.Split(locRaw, "\n") {
		if strings.Contains(line, "Lock type:") {
			rep.LocEngineLock = extractQuoted(line)
		}
	}

	section := "none" // "intra" | "inter"
	curInterEARFCN := 0
	var cur *CellNeighbor
	flush := func() {
		if cur == nil {
			return
		}
		if cur.PCI > 0 || cur.RSRP != 0 {
			if section == "intra" && rep.ServingPCI > 0 && cur.PCI == rep.ServingPCI {
				cur.Scope = "serving"
			}
			rep.Neighbors = append(rep.Neighbors, *cur)
		}
		cur = nil
	}

	for _, line := range strings.Split(raw, "\n") {
		t := strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(t, "Intrafrequency LTE Info"):
			flush()
			section = "intra"
		case strings.HasPrefix(t, "Interfrequency LTE Info"):
			flush()
			section = "inter"
		case strings.HasPrefix(t, "PLMN:"):
			rep.PLMN = extractQuoted(t)
		case strings.HasPrefix(t, "Tracking Area Code:"):
			rep.TAC = extractQuoted(t)
		case strings.HasPrefix(t, "Global Cell ID:"):
			rep.GlobalCellID = extractQuoted(t)
		case strings.HasPrefix(t, "EUTRA Absolute RF Channel Number:"):
			val := extractQuoted(t)
			if fields := strings.Fields(val); len(fields) > 0 {
				if n, err := strconv.Atoi(fields[0]); err == nil {
					if section == "intra" {
						rep.EARFCN = n
						if idx := strings.Index(val, "("); idx >= 0 {
							rep.Band = strings.TrimSuffix(strings.TrimSpace(val[idx+1:]), ")")
						}
					} else if section == "inter" {
						curInterEARFCN = n
					}
				}
			}
		case strings.HasPrefix(t, "Serving Cell ID:"):
			if n, err := strconv.Atoi(extractQuoted(t)); err == nil {
				rep.ServingPCI = n
			}
		case strings.HasPrefix(t, "Cell [") && strings.HasSuffix(t, "]:"):
			flush()
			scope := "intra"
			earfcn := rep.EARFCN
			if section == "inter" {
				scope = "inter"
				earfcn = curInterEARFCN
			}
			cur = &CellNeighbor{Scope: scope, EARFCN: earfcn}
		case cur != nil && strings.HasPrefix(t, "Physical Cell ID:"):
			if n, err := strconv.Atoi(extractQuoted(t)); err == nil {
				cur.PCI = n
			}
		case cur != nil && strings.HasPrefix(t, "RSRP:"):
			cur.RSRP = parseLeadingFloat(extractQuoted(t))
		case cur != nil && strings.HasPrefix(t, "RSRQ:"):
			cur.RSRQ = parseLeadingFloat(extractQuoted(t))
		case cur != nil && strings.HasPrefix(t, "RSSI:"):
			cur.RSSI = parseLeadingFloat(extractQuoted(t))
		}
	}
	flush()
	return rep
}

func parseLeadingFloat(s string) float64 {
	fields := strings.Fields(s)
	if len(fields) == 0 {
		return 0
	}
	v, _ := strconv.ParseFloat(fields[0], 64)
	return v
}

func extractQuoted(s string) string {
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
		HID               bool  `json:"hid"`
		MassStorage       bool  `json:"mass_storage"`
		MassStorageRO     *bool `json:"mass_storage_ro"`
		MassStorageSizeMB int   `json:"mass_storage_size_mb"`
		ACM               bool  `json:"acm"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	ro := true
	if req.MassStorageRO != nil {
		ro = *req.MassStorageRO
	}
	if err := s.Controller.SetUSBLabGadget(r.Context(), req.HID, req.MassStorage, ro, req.MassStorageSizeMB, req.ACM); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":                   true,
		"hid":                  req.HID,
		"mass_storage":         req.MassStorage,
		"mass_storage_ro":      ro,
		"mass_storage_size_mb": validUSBDriveSizeMB(req.MassStorageSizeMB),
		"acm":                  req.ACM,
	})
}

func (s *Server) handleLabUSBDriveRebuild(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		SizeMB int `json:"size_mb"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	sizeMB := validUSBDriveSizeMB(req.SizeMB)
	hidActive, massActive, massRO, acmActive := readUSBLabGadgetState()
	if massActive {
		writeError(w, http.StatusConflict, "请先关闭「USB 应急 U 盘」开关（并在访达推出磁盘）后再重建或调整容量")
		return
	}
	if err := ensureFAT32Image(usbDriveImagePath, sizeMB, true); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	_ = s.Controller.updateLabConfig(func(lc *LabConfig) { lc.USBDriveSizeMB = sizeMB })
	s.Controller.timeline.add(fmt.Sprintf("硬件实验箱：已重建 %d MB FAT32 应急 U 盘镜像", sizeMB))
	_ = hidActive
	_ = massRO
	_ = acmActive
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "size_mb": sizeMB})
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

func (s *Server) handleLabHIDType(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Text       string `json:"text"`
		PressEnter bool   `json:"press_enter"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	n, err := writeHIDKeyboardText(hidDevicePath, req.Text, req.PressEnter)
	if err != nil {
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	s.Controller.timeline.add(fmt.Sprintf("硬件实验箱：已通过 USB 虚拟键盘键入 %d 次按键", n))
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "keys": n})
}
