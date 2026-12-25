#!/usr/bin/env bash
# Idempotent OS optimization & hardening script for MSM8916 OpenStick (Debian 12/13).
# Run directly on the stick as root.
set -euo pipefail

HARDEN_SSH=0
DISABLE_BT=0

while (($#)); do
  case "$1" in
    --harden-ssh) HARDEN_SSH=1 ;;
    --disable-bluetooth) DISABLE_BT=1 ;;
    --keep-bluetooth) DISABLE_BT=0 ;;
    -h|--help)
      cat <<'EOF'
Usage: optimize-openstick.sh [--harden-ssh] [--keep-bluetooth|--disable-bluetooth]
EOF
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [[ "$(id -u)" -ne 0 ]]; then
  echo "ERROR: Must run as root." >&2
  exit 1
fi

echo "==> 1. Fixing openstick-sim-changer.sh (eliminate 10s sleep & cold-boot modem reset race)"
if [[ -f /usr/sbin/openstick-sim-changer.sh ]]; then
  cat <<'EOF' > /usr/sbin/openstick-sim-changer.sh
#!/bin/sh
# Non-destructive OpenStick SIM slot guard:
# Skips sleep + modem reload when the desired SIM GPIO is already active from Device Tree.
set -eu

LED_PATH=/sys/class/leds
SIM_ENABLED=${SIM_ENABLED:-sim:sel}

get_sims() {
  ls "$LED_PATH" 2>/dev/null | grep '^sim:' || true
}

sims="$(get_sims)"
if [ -z "$sims" ]; then
  # Stock mainline DTB configures SIM MUX via static pinctrl; nothing to do.
  exit 0
fi

target="$(printf '%s\n' "$sims" | grep -F -x -- "$SIM_ENABLED" | head -n 1 || true)"
if [ -z "$target" ]; then
  echo "SIM control GPIO not found: $SIM_ENABLED" >&2
  exit 1
fi

already_ok=1
for sim in $sims; do
  val="$(cat "$LED_PATH/$sim/brightness" 2>/dev/null || echo 0)"
  if [ "$sim" = "$target" ]; then
    [ "$val" = "1" ] || already_ok=0
  else
    [ "$val" = "0" ] || already_ok=0
  fi
done

if [ "$already_ok" -eq 1 ]; then
  exit 0
fi

for sim in $sims; do
  echo 0 > "$LED_PATH/$sim/brightness"
done
echo 1 > "$LED_PATH/$target/brightness"
modprobe -r qcom-q6v5-mss || true
modprobe qcom-q6v5-mss
systemctl restart rmtfs
systemctl restart dbus-org.freedesktop.ModemManager1.service
EOF
  chmod 0755 /usr/sbin/openstick-sim-changer.sh
fi

echo "==> 2. Disabling unused systemd-networkd (NetworkManager manages all links)"
systemctl disable --now systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service 2>/dev/null || true
if [[ -f /etc/systemd/network/pan0.netdev ]]; then
  mv /etc/systemd/network/pan0.netdev /etc/systemd/network/pan0.netdev.disabled
fi
ip link delete pan0 2>/dev/null || true

echo "==> 3. Disabling metered-link / eMMC-wear background timers (keeping fstrim.timer)"
systemctl disable --now apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer e2scrub_all.timer 2>/dev/null || true
systemctl enable fstrim.timer 2>/dev/null || true

# Debian 13's mobile-tweaks-common ships /etc/profile.d/mobile-tweaks-mali.sh, which runs
# grep against /sys/class/drm/card?/device/of_node/compatible without 2>/dev/null and spams
# errors on every SSH login on headless MSM8916 dongles.
if dpkg -s mobile-tweaks-common >/dev/null 2>&1; then
  echo "==> 3b. Removing headless-incompatible mobile-tweaks-common (Mali/Wayland desktop tweaks)"
  dpkg --purge mobile-tweaks-common 2>/dev/null || rm -f /etc/profile.d/mobile-tweaks-mali.sh
fi

echo "==> 4. Configuring volatile bounded journald for eMMC longevity"
mkdir -p /etc/systemd/journald.conf.d
cat <<'EOF' > /etc/systemd/journald.conf.d/99-openstick.conf
[Journal]
Storage=volatile
RuntimeMaxUse=16M
MaxRetentionSec=1week
EOF
chmod 0644 /etc/systemd/journald.conf.d/99-openstick.conf
systemctl restart systemd-journald || true

if [[ -e /dev/watchdog0 ]]; then
  echo "==> 4b. Enabling PM8916 hardware watchdog (30s RuntimeWatchdogSec)"
  mkdir -p /etc/systemd/system.conf.d
  cat <<'EOF' > /etc/systemd/system.conf.d/99-openstick-watchdog.conf
[Manager]
RuntimeWatchdogSec=30s
RebootWatchdogSec=60s
EOF
  chmod 0644 /etc/systemd/system.conf.d/99-openstick-watchdog.conf
  systemctl daemon-reexec || true
fi

echo "==> 4c. Preventing systemd-logind from rebooting on physical GPIO button (KEY_RESTART)"
mkdir -p /etc/systemd/logind.conf.d
cat <<'EOF' > /etc/systemd/logind.conf.d/99-openstick-powerkey.conf
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
HandleRebootKey=ignore
HandleRebootKeyLongPress=ignore
EOF
chmod 0644 /etc/systemd/logind.conf.d/99-openstick-powerkey.conf
systemctl reload-or-restart systemd-logind || true

echo "==> 5. Ensuring NetworkManager manages USB gadget usb0 and disables 802.11w PMF on wcn36xx AP"
mkdir -p /etc/udev/rules.d /etc/NetworkManager/conf.d /etc/modprobe.d /etc/systemd/system/rmtfs.service.d
cat <<'EOF' > /etc/udev/rules.d/90-nm-gadget-managed.rules
SUBSYSTEM=="net", ACTION=="add|change", ENV{DEVTYPE}=="gadget", ENV{NM_UNMANAGED}="0"
EOF
chmod 0644 /etc/udev/rules.d/90-nm-gadget-managed.rules

# Disable runtime PM autosuspend on Qualcomm bam-dmux to prevent Linux 6.12
# "bam-dmux: Failed to resume: -22" EAGAIN wedges on wwan0.
cat <<'EOF' > /etc/udev/rules.d/91-openstick-bam-dmux-nopm.rules
SUBSYSTEM=="platform", KERNEL=="*bam-dmux*", ATTR{power/control}="on"
EOF
chmod 0644 /etc/udev/rules.d/91-openstick-bam-dmux-nopm.rules
for p in /sys/bus/platform/devices/*bam-dmux*/power/control; do
  [[ -w "$p" ]] && echo on > "$p" 2>/dev/null || true
done

# Disable Magic SysRq so LTE RF TX EMI on the floating ttyMSM0 UART RX pad
# can never generate a spurious UART BREAK + 'b'/'o' instant reboot.
mkdir -p /etc/sysctl.d
cat <<'EOF' > /etc/sysctl.d/99-openstick-nosysrq.conf
kernel.sysrq = 0
EOF
chmod 0644 /etc/sysctl.d/99-openstick-nosysrq.conf
sysctl -w kernel.sysrq=0 2>/dev/null || true

# Suppress unused headless video-codec firmware errors (qcom-venus lacks venus.mbn on OpenStick)
cat <<'EOF' > /etc/modprobe.d/99-openstick-no-venus.conf
blacklist venus_core
blacklist venus_dec
blacklist venus_enc
EOF
chmod 0644 /etc/modprobe.d/99-openstick-no-venus.conf

# Smooth rmtfs cold-boot startup race before remoteproc1 appears
cat <<'EOF' > /etc/systemd/system/rmtfs.service.d/10-wait-udev.conf
[Unit]
After=systemd-udev-settle.service
EOF
chmod 0644 /etc/systemd/system/rmtfs.service.d/10-wait-udev.conf

# Fix world-writable / executable unit file permission warnings from factory images or adb umask
for f in /etc/systemd/system/rc-local.service /usr/lib/systemd/system/linux-adbd-utils.service; do
  [[ -f "$f" ]] && chmod 0644 "$f" || true
done
systemctl daemon-reload || true

# NetworkManager 1.52+ (Debian 13) enables 802.11w PMF (WPA-PSK-SHA256) by default on AP mode,
# which Qualcomm wcn36xx rejects with "nl80211: key setting validation failed".
# Apply pmf=1 directly on the WIFI AP profile (not globally on wcn36xx) so STA mode can still
# negotiate PMF cleanly with modern WPA2/WPA3 routers.
rm -f /etc/NetworkManager/conf.d/99-wcn36xx-no-pmf.conf
if nmcli -c no -t -f NAME con show 2>/dev/null | grep -Fxq "WIFI"; then
  nmcli -c no con modify WIFI 802-11-wireless-security.pmf 1 2>/dev/null || true
fi

echo "==> 6. Updating ufi103s-usb-ssh-init (idempotent firewall + loopback ADB forward + dynamic USB IP)"
if [[ -f /usr/local/sbin/ufi103s-usb-ssh-init ]]; then
  cat <<'EOF' > /usr/local/sbin/ufi103s-usb-ssh-init
#!/bin/sh
# Ensure USB network, idempotent SSH firewall (usb0/wlan0/lo only), and host keys at boot.
set -eu
umask 077
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

ssh-keygen -A

attempt=0
while [ ! -d /sys/class/net/usb0 ]; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 30 ]; then
        echo 'USB gadget did not create usb0; refusing to start SSH.' >&2
        exit 1
    fi
    sleep 1
done

iptables -w -C INPUT -p tcp --dport 22 -j DROP 2>/dev/null || iptables -w -I INPUT 1 -p tcp --dport 22 -j DROP
iptables -w -C INPUT -i wlan0 -p tcp --dport 22 -j ACCEPT 2>/dev/null || iptables -w -I INPUT 1 -i wlan0 -p tcp --dport 22 -j ACCEPT
iptables -w -C INPUT -i usb0 -p tcp --dport 22 -j ACCEPT 2>/dev/null || iptables -w -I INPUT 1 -i usb0 -p tcp --dport 22 -j ACCEPT
iptables -w -C INPUT -i lo -p tcp --dport 22 -j ACCEPT 2>/dev/null || iptables -w -I INPUT 1 -i lo -p tcp --dport 22 -j ACCEPT

USB_CON="usb"
if ! nmcli -c no -t -f NAME con show | grep -Fxq "$USB_CON"; then
    USB_CON="c114f48e-be80-4e4f-b942-666e354233f0"
fi
FALLBACK_CIDR="$(nmcli -c no -g ipv4.addresses con show "$USB_CON" 2>/dev/null | head -n 1 || true)"
[ -n "$FALLBACK_CIDR" ] || FALLBACK_CIDR="192.168.68.1/24"

if ! nmcli -w 15 connection up "$USB_CON" ifname usb0 2>/dev/null; then
    ip link set usb0 up
    ip address replace "$FALLBACK_CIDR" dev usb0
fi

install -d -m 0755 /run/sshd
sshd -t
EOF
  chmod 0755 /usr/local/sbin/ufi103s-usb-ssh-init
fi

if [[ "$DISABLE_BT" -eq 1 ]]; then
  echo "==> 7. Disabling bluetooth.service and soft-blocking Bluetooth rfkill as requested"
  systemctl disable --now bluetooth.service 2>/dev/null || true
  cat <<'EOF' > /etc/udev/rules.d/92-openstick-bt-rfkill.rules
SUBSYSTEM=="rfkill", ATTR{type}=="bluetooth", ATTR{soft}="1"
EOF
  chmod 0644 /etc/udev/rules.d/92-openstick-bt-rfkill.rules
  for rf in /sys/class/rfkill/rfkill*; do
    if [[ -f "$rf/type" && "$(cat "$rf/type" 2>/dev/null)" == "bluetooth" && -w "$rf/soft" ]]; then
      echo 1 > "$rf/soft" 2>/dev/null || true
    fi
  done
else
  echo "==> 7. Keeping bluetooth.service enabled"
  rm -f /etc/udev/rules.d/92-openstick-bt-rfkill.rules
  systemctl enable bluetooth.service 2>/dev/null || true
fi

if ! command -v nft >/dev/null 2>&1 || ! command -v iw >/dev/null 2>&1; then
  echo "==> 7b. Installing nftables & iw (for TTL spoofing, hotspot guard, and station stats)"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables iw 2>/dev/null || true
  systemctl disable --now nftables 2>/dev/null || true
fi

if [[ "$HARDEN_SSH" -eq 1 ]]; then
  echo "==> 8. Hardening SSH (key-only auth)"
  if [[ ! -s /home/user/.ssh/authorized_keys ]]; then
    echo "ERROR: /home/user/.ssh/authorized_keys is missing or empty; refusing to disable PasswordAuthentication!" >&2
    exit 1
  fi
  rm -f /etc/ssh/sshd_config.d/30-openstick-hardening.conf
  # OpenSSH uses first-match-wins; 10-* overrides 20-ufi103s-usb.conf and /etc/ssh/sshd_config.
  cat <<'EOF' > /etc/ssh/sshd_config.d/10-openstick-hardening.conf
# Key-only SSH authentication (installed after verifying authorized_keys)
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PermitEmptyPasswords no
EOF
  if ! sshd -t; then
    rm -f /etc/ssh/sshd_config.d/10-openstick-hardening.conf
    echo "ERROR: sshd -t failed; reverted SSH hardening config!" >&2
    exit 1
  fi
  systemctl reload ssh || systemctl restart ssh
fi

echo "OK: OpenStick OS optimization complete."
