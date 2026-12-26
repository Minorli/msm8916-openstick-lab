package agent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net"
	"os"
	"strings"
	"time"
)

// DetectUSBGatewayIP returns the stick's configured usb0 IPv4 gateway address
// (checking NetworkManager's `usb` profile first so pending IP changes apply immediately,
// then live `usb0` interface, falling back to 192.168.68.1).
func (c *Controller) DetectUSBGatewayIP(ctx context.Context) string {
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "ipv4.addresses", "con", "show", "usb"); err == nil {
		for _, line := range nonEmptyLines(out) {
			parts := SplitNMCLITerse(line, 2)
			if len(parts) == 2 && parts[0] == "ipv4.addresses" {
				raw := strings.TrimSpace(strings.SplitN(parts[1], ",", 2)[0])
				ipStr := strings.TrimSpace(strings.SplitN(raw, "/", 2)[0])
				if ip := net.ParseIP(ipStr); ip != nil && ip.To4() != nil {
					return ip.String()
				}
			}
		}
	}
	if iface, err := net.InterfaceByName("usb0"); err == nil {
		if addrs, err := iface.Addrs(); err == nil {
			for _, a := range addrs {
				if ipNet, ok := a.(*net.IPNet); ok && ipNet.IP.To4() != nil {
					return ipNet.IP.String()
				}
			}
		}
	}
	return "192.168.68.1"
}

func (c *Controller) SwitchUSBProtocol(ctx context.Context, mode string) error {
	var funcDir, devClass, devSubClass, devProto, pid string
	switch mode {
	case "CDC NCM":
		funcDir, devClass, devSubClass, devProto, pid = "ncm.usb0", "0xef", "0x02", "0x01", "0xd002"
	case "CDC ECM":
		funcDir, devClass, devSubClass, devProto, pid = "ecm.usb0", "0xef", "0x02", "0x01", "0xd003"
	case "RNDIS":
		funcDir, devClass, devSubClass, devProto, pid = "rndis.rndis.1", "0x00", "0x00", "0x00", "0xd001"
	case "仅 ADB 调试":
		return fmt.Errorf("当前硬件不支持安全切换仅 ADB")
	default:
		return fmt.Errorf("不支持的 USB 协议: %s", mode)
	}

	// Ensure safe split-mode Option 121 exists before NCM/ECM comes up so Mac Wi-Fi is never stolen.
	if mode == "CDC NCM" || mode == "CDC ECM" {
		if _, err := os.Stat(Option121ConfPath); os.IsNotExist(err) {
			if err := writeAtomic(Option121ConfPath, []byte(BuildOption121Config(nil, "split")), 0o644); err != nil {
				return err
			}
		}
	}

	hostName, _ := os.Hostname()
	devMAC, hostMAC := USBMACs(ExtractLabel(hostName), boardID())
	osDescUse := "0"
	if mode == "RNDIS" {
		osDescUse = "1"
	}

	createNet := "# ADB only"
	if funcDir != "" {
		createNet = fmt.Sprintf(`mkdir -p "$G/functions/%s"
echo "%s" > "$G/functions/%s/dev_addr" || true
echo "%s" > "$G/functions/%s/host_addr" || true
ln -s "$G/functions/%s" "$G/configs/c1.1/%s"`, funcDir, devMAC, funcDir, hostMAC, funcDir, funcDir, funcDir)
	}

	upUSB := "# no usb0 in ADB-only mode"
	if funcDir != "" {
		upUSB = "sleep 1.5\nnmcli -c no con up usb || true"
	}

	script := fmt.Sprintf(`#!/bin/sh
set -u
exec >/run/mysticks/usb-switch.log 2>&1
G=/sys/kernel/config/usb_gadget/g1
UDC=$(ls /sys/class/udc | head -n 1)
sleep 0.5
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
for d in "$G/functions"/rndis.* "$G/functions"/ecm.* "$G/functions"/ncm.*; do
    [ -d "$d" ] && rmdir "$d" || true
done
echo %s > "$G/os_desc/use" 2>/dev/null || true
echo %s > "$G/bDeviceClass" || true
echo %s > "$G/bDeviceSubClass" || true
echo %s > "$G/bDeviceProtocol" || true
echo %s > "$G/idProduct" || true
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
`, osDescUse, devClass, devSubClass, devProto, pid, createNet, upUSB)

	// Persist the selected USB protocol to /usr/sbin/linux-usb-gadget so it survives reboots.
	if _, err := os.Stat(bootUSBGadgetScript); err == nil {
		serial := readCurrentUSBSerial(hostName)
		_ = persistUSBGadgetBootScript(bootUSBGadgetScript, mode, serial, devMAC, hostMAC)
	}

	// A root-owned directory, not shared /tmp: systemd runs this file as root.
	if err := writeAtomic(usbSwitchScript, []byte(script), 0o700); err != nil {
		return err
	}
	// Use a unique transient unit name because adbd -D stays inside the previous unit's cgroup until replaced.
	// Invoke via /bin/sh because Debian 13 mounts /run with noexec (direct exec fails with 203/EXEC).
	unit := fmt.Sprintf("mysticks-usb-switch-%d", time.Now().UnixNano())
	_, err := c.Runner.Run(ctx, "systemd-run", "-p", "KillMode=none", "--unit="+unit, "--collect", "/bin/sh", usbSwitchScript)
	return err
}

const (
	usbSwitchScript     = "/run/mysticks/usb-switch.sh"
	usbReplugScript     = "/run/mysticks/usb-replug.sh"
	bootUSBGadgetScript = "/usr/sbin/linux-usb-gadget"
)

func buildSoftReplugUSBScript() string {
	return `#!/bin/sh
set -u
exec >/run/mysticks/usb-replug.log 2>&1
G=/sys/kernel/config/usb_gadget/g1
UDC=$(ls /sys/class/udc | head -n 1)
sleep 0.5
nmcli -c no con down usb || true
echo "" > "$G/UDC" || true
pkill -x adbd || true
sleep 2.0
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
`
}

// SoftReplugUSB performs a 1.5s software USB Gadget UDC detach/rebind (preserving all active
// composite USB functions and cleanly restarting functionfs + adbd + NetworkManager usb profile).
// Used when leaving Full 4G -> Split so macOS & Clash/VPN TUN proxies cleanly evict the USB NIC
// from default-interface bindings and rebind to Wi-Fi without physically unplugging the stick.
func (c *Controller) SoftReplugUSB(ctx context.Context) error {
	if err := writeAtomic(usbReplugScript, []byte(buildSoftReplugUSBScript()), 0o700); err != nil {
		return err
	}
	unit := fmt.Sprintf("mysticks-usb-replug-%d", time.Now().UnixNano())
	_, err := c.Runner.Run(ctx, "systemd-run", "-p", "KillMode=none", "--unit="+unit, "--collect", "/bin/sh", usbReplugScript)
	return err
}

func readCurrentUSBSerial(hostName string) string {
	if raw, err := os.ReadFile("/sys/kernel/config/usb_gadget/g1/strings/0x409/serialnumber"); err == nil {
		if s := strings.TrimSpace(strings.ReplaceAll(string(raw), "\x00", "")); s != "" {
			return s
		}
	}
	if label := ExtractLabel(hostName); label != "" {
		return "openstick-" + label
	}
	return "openstick"
}

func buildBootUSBGadgetScript(mode, serial, devMAC, hostMAC string) (string, error) {
	if mode == "RNDIS" {
		return fmt.Sprintf(`#!/bin/sh
# Managed by MySticks (stickd) — persistent USB gadget protocol: RNDIS
set -u

CONFIGFS=/sys/kernel/config/usb_gadget/g1

setup() {
    mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config 2>/dev/null || true
    modprobe libcomposite 2>/dev/null || true
    modprobe usb_f_fs 2>/dev/null || true
    modprobe usb_f_rndis 2>/dev/null || true

    [ -d "$CONFIGFS" ] && gc -c 2>/dev/null || true
    gc -a rndis
    sleep 1
    gc -a ffs
    mkdir -p /dev/usb-ffs/adb
    mountpoint -q /dev/usb-ffs/adb || mount -t functionfs adb /dev/usb-ffs/adb
    pkill -x adbd 2>/dev/null || true
    adbd -D &
    sleep 1
    printf "%%s" "%s" > "$CONFIGFS/strings/0x409/serialnumber" || true
    gc -e
}

reset() {
    [ -d "$CONFIGFS" ] && gc -c 2>/dev/null || true
}

case "${1:-}" in
    reset) reset ;;
    setup) setup ;;
    *) ;;
esac
`, serial), nil
	}

	var funcDir, devClass, devSubClass, devProto, pid, modName string
	switch mode {
	case "CDC NCM":
		funcDir, devClass, devSubClass, devProto, pid, modName = "ncm.usb0", "0xef", "0x02", "0x01", "0xd002", "usb_f_ncm"
	case "CDC ECM":
		funcDir, devClass, devSubClass, devProto, pid, modName = "ecm.usb0", "0xef", "0x02", "0x01", "0xd003", "usb_f_ecm"
	default:
		return "", fmt.Errorf("不支持的 USB 协议: %s", mode)
	}
	return fmt.Sprintf(`#!/bin/sh
# Managed by MySticks (stickd) — persistent USB gadget protocol: %s
set -u

CONFIGFS=/sys/kernel/config/usb_gadget/g1

setup() {
    mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config 2>/dev/null || true
    modprobe libcomposite 2>/dev/null || true
    modprobe usb_f_fs 2>/dev/null || true
    modprobe %s 2>/dev/null || true

    [ -d "$CONFIGFS" ] && gc -c 2>/dev/null || true

    mkdir -p "$CONFIGFS"
    echo 0x18d1 > "$CONFIGFS/idVendor"
    echo %s > "$CONFIGFS/idProduct"
    echo 0x0200 > "$CONFIGFS/bcdUSB"
    echo %s > "$CONFIGFS/bDeviceClass"
    echo %s > "$CONFIGFS/bDeviceSubClass"
    echo %s > "$CONFIGFS/bDeviceProtocol"

    mkdir -p "$CONFIGFS/strings/0x409"
    printf "%%s" "%s" > "$CONFIGFS/strings/0x409/serialnumber" || true
    printf "OpenStick" > "$CONFIGFS/strings/0x409/manufacturer" || true
    printf "OpenStick 4G (%s)" > "$CONFIGFS/strings/0x409/product" || true

    mkdir -p "$CONFIGFS/configs/c1.1/strings/0x409"
    printf "USB Network + ADB" > "$CONFIGFS/configs/c1.1/strings/0x409/configuration" || true
    echo 500 > "$CONFIGFS/configs/c1.1/MaxPower"
    echo 0 > "$CONFIGFS/os_desc/use" 2>/dev/null || true

    mkdir -p "$CONFIGFS/functions/%s"
    echo "%s" > "$CONFIGFS/functions/%s/dev_addr" 2>/dev/null || true
    echo "%s" > "$CONFIGFS/functions/%s/host_addr" 2>/dev/null || true
    rm -f "$CONFIGFS/configs/c1.1/%s"
    ln -s "$CONFIGFS/functions/%s" "$CONFIGFS/configs/c1.1/%s"

    mkdir -p "$CONFIGFS/functions/ffs.adb"
    rm -f "$CONFIGFS/configs/c1.1/adb"
    ln -s "$CONFIGFS/functions/ffs.adb" "$CONFIGFS/configs/c1.1/adb"

    mkdir -p /dev/usb-ffs/adb
    mountpoint -q /dev/usb-ffs/adb || mount -t functionfs adb /dev/usb-ffs/adb

    pkill -x adbd 2>/dev/null || true
    adbd -D &
    i=0
    while [ ! -e /dev/usb-ffs/adb/ep1 ] && [ "$i" -lt 30 ]; do
        sleep 0.2
        i=$((i + 1))
    done

    UDC=$(ls /sys/class/udc | head -n 1)
    [ -n "$UDC" ] && echo "$UDC" > "$CONFIGFS/UDC"
}

reset() {
    [ -d "$CONFIGFS" ] && echo "" > "$CONFIGFS/UDC" 2>/dev/null || true
    pkill -x adbd 2>/dev/null || true
    [ -d "$CONFIGFS" ] && gc -c 2>/dev/null || true
}

case "${1:-}" in
    reset) reset ;;
    setup) setup ;;
    *) ;;
esac
`, mode, modName, pid, devClass, devSubClass, devProto, serial, mode, funcDir, devMAC, funcDir, hostMAC, funcDir, funcDir, funcDir, funcDir), nil
}

func persistUSBGadgetBootScript(path, mode, serial, devMAC, hostMAC string) error {
	content, err := buildBootUSBGadgetScript(mode, serial, devMAC, hostMAC)
	if err != nil {
		return err
	}
	origBackup := path + ".orig"
	if _, err := os.Stat(origBackup); os.IsNotExist(err) {
		if raw, err := os.ReadFile(path); err == nil {
			_ = writeAtomic(origBackup, raw, 0o755)
		}
	}
	return writeAtomic(path, []byte(content), 0o755)
}

// USBMACs gives each stick its own locally administered MAC pair so macOS never
// sees two gadgets with the same address. 1917 and 1679 keep their published
// addresses; other boards derive theirs from the eMMC board digest.
func USBMACs(label, board string) (dev, host string) {
	switch label {
	case "1917":
		return "02:19:17:00:19:17", "02:19:17:00:19:18"
	case "1679":
		return "02:19:17:00:16:79", "02:19:17:00:16:7a"
	}
	b, err := hex.DecodeString(board)
	if err != nil || len(b) < 3 {
		sum := sha256.Sum256([]byte("usb-mac|" + label))
		b = sum[:]
	}
	return fmt.Sprintf("02:19:18:%02x:%02x:%02x", b[0], b[1], b[2]&0xfe),
		fmt.Sprintf("02:19:18:%02x:%02x:%02x", b[0], b[1], b[2]|0x01)
}

func (c *Controller) ensureUSBUp(ctx context.Context) error {
	return c.activateUSB(ctx, false)
}

// A disconnected usb0 may have been administratively disabled. An active
// connection still needs reactivation after changing DHCP or DNS files.
func (c *Controller) activateUSB(ctx context.Context, reload bool) error {
	if !c.usbActive(ctx) {
		if _, err := c.Runner.Run(ctx, "ip", "link", "set", "usb0", "up"); err != nil {
			return fmt.Errorf("无法启用 usb0: %w", err)
		}
		select {
		case <-time.After(300 * time.Millisecond):
		case <-ctx.Done():
			return ctx.Err()
		}
	} else if !reload {
		return nil
	} else {
		// Bounce usb0 carrier so macOS/Windows immediately drops any stale DHCP lease
		// (e.g. rolling back Split -> Full 4G) instead of waiting minutes for T1 renewal.
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "down", "usb")
		_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "down")
		select {
		case <-time.After(800 * time.Millisecond):
		case <-ctx.Done():
			return ctx.Err()
		}
		_, _ = c.Runner.Run(ctx, "ip", "link", "set", "usb0", "up")
		select {
		case <-time.After(300 * time.Millisecond):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb"); err != nil {
		return fmt.Errorf("启用 USB 网卡失败: %s", strings.TrimSpace(out))
	}
	return nil
}
