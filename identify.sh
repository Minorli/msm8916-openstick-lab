#!/bin/sh
set -eu

case "${1:-}" in
    1917|1679) label=$1 ;;
    *)
        printf 'Usage: sh identify.sh {1917|1679} [ADB_SERIAL]\n' >&2
        exit 2
        ;;
esac

if [ "$#" -gt 2 ]; then
    printf 'Usage: sh identify.sh {1917|1679} [ADB_SERIAL]\n' >&2
    exit 2
fi

if ! command -v adb >/dev/null 2>&1; then
    printf 'adb is required. Install Android SDK Platform-Tools first.\n' >&2
    exit 127
fi

if [ "$#" -eq 2 ]; then
    set -- -s "$2"
else
    set -- -d
fi

printf 'Physical label: %s\n' "$label"
# The legacy adbd on some OpenStick images requires a PTY. Pass one
# command string so that it never prompts for input or echoes the script.
probe=$(cat <<'DEVICE'
export PAGER=cat SYSTEMD_PAGER=cat LC_ALL=C
printf '\nSoC and CPU cores\n'
for prop in machine soc_id revision; do
    if [ -r "/sys/devices/soc0/$prop" ]; then
        printf '%s: ' "$prop"
        cat "/sys/devices/soc0/$prop"
    fi
done
cat /sys/devices/system/cpu/present

for tree in /sys/firmware/devicetree/base /proc/device-tree; do
    if [ -r "$tree/compatible" ]; then
        printf '\nDevice-tree model\n'
        if [ -r "$tree/model" ]; then
            tr '\000' '\n' < "$tree/model"
        fi
        printf '\nDevice-tree compatible\n'
        tr '\000' '\n' < "$tree/compatible"
        break
    fi
done

printf '\nKernel and architecture\n'
uname -srm

printf '\nOperating system\n'
if [ -r /etc/os-release ]; then
    sed -n '/^PRETTY_NAME=/p; /^VERSION_ID=/p' /etc/os-release
fi

printf '\nTotal usable memory reported by the kernel\n'
sed -n '/^MemTotal:/p' /proc/meminfo

printf '\nBlock devices and sizes\n'
if command -v lsblk >/dev/null 2>&1; then
    lsblk -bd -o NAME,SIZE,TYPE
else
    cat /proc/partitions
fi

printf '\nNetwork interface names\n'
ls -1 /sys/class/net

if command -v nmcli >/dev/null 2>&1 && [ -d /sys/class/net/wlan0 ]; then
    printf '\nWi-Fi capabilities and current mode\n'
    nmcli -c no -t -f WIFI-PROPERTIES.AP,WIFI-PROPERTIES.2GHZ,WIFI-PROPERTIES.5GHZ device show wlan0
    profile=$(nmcli -c no -g GENERAL.CON-UUID device show wlan0)
    if [ -n "$profile" ] && [ "$profile" != "--" ]; then
        nmcli -c no -t -f 802-11-wireless.mode,802-11-wireless.band,ipv4.method connection show uuid "$profile"
    fi
fi

if command -v mmcli >/dev/null 2>&1; then
    printf '\nModem status and reported LTE bands\n'
    modem=$(mmcli -L | sed -n 's|.*/Modem/\([0-9][0-9]*\).*|\1|p' | head -n 1)
    if [ -n "$modem" ]; then
        mmcli -m "$modem" -K | grep -E '^modem\.(generic\.(state|state-failed-reason|revision|plugin|primary-port)[[:space:]]|3gpp\.registration-state[[:space:]]|generic\.supported-bands\.value\[[0-9]+\][[:space:]]+: eutran-)'
        if command -v busctl >/dev/null 2>&1; then
            printf '\nPublished messaging and voice interfaces\n'
            busctl --no-pager --list introspect org.freedesktop.ModemManager1 \
                "/org/freedesktop/ModemManager1/Modem/$modem" |
                awk '$2 == "interface" && $1 ~ /\.(Voice|Messaging)$/ {print $1}'
        fi
        mmcli -m "$modem" --voice-status -K 2>/dev/null | grep '^modem\.voice\.emergency-only'
    else
        printf 'No modem listed\n'
    fi
fi

printf '\nModem control nodes and audio devices\n'
for node in /dev/wwan* /dev/qmi_rmnet* /dev/rpmsg* /dev/snd/pcm*; do
    if [ -c "$node" ]; then
        printf '%s\n' "$node"
    fi
done
if [ -r /proc/asound/cards ]; then
    cat /proc/asound/cards
fi

printf '\nActive USB functions\n'
for config in /sys/kernel/config/usb_gadget/*/configs/*/*; do
    if [ -L "$config" ]; then
        basename "$(readlink "$config")"
    fi
done

printf '\nProbe complete\n'
DEVICE
)
# Old adbd can exit successfully on disconnect with truncated output.
report=$(adb "$@" shell "$probe")
printf '%s\n' "$report" | tr -d '\r'
if ! printf '%s\n' "$report" | tr -d '\r' | tail -n 1 | grep -qx 'Probe complete'; then
    printf 'Incomplete probe. Check the USB connection and retry.\n' >&2
    exit 1
fi
