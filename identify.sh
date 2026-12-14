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
adb "$@" shell -T 'sh -s' <<'DEVICE'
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

printf '\nAvailable memory reported by the kernel\n'
sed -n '/^MemTotal:/p' /proc/meminfo

printf '\nBlock devices and sizes\n'
if command -v lsblk >/dev/null 2>&1; then
    lsblk -bd -o NAME,SIZE,TYPE
else
    cat /proc/partitions
fi

printf '\nNetwork interface names\n'
ls -1 /sys/class/net
DEVICE
