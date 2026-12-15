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

	// A root-owned directory, not shared /tmp: systemd runs this file as root.
	if err := writeAtomic(usbSwitchScript, []byte(script), 0o700); err != nil {
		return err
	}
	_, _ = c.Runner.Run(ctx, "systemctl", "reset-failed", "mysticks-usb-switch")
	_, err := c.Runner.Run(ctx, "systemd-run", "-p", "KillMode=none", "--unit=mysticks-usb-switch", "--collect", usbSwitchScript)
	return err
}

const usbSwitchScript = "/run/mysticks/usb-switch.sh"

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
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "usb"); err != nil {
		return fmt.Errorf("启用 USB 网卡失败: %s", strings.TrimSpace(out))
	}
	return nil
}
