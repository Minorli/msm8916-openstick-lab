#!/usr/bin/env bash
# Upgrade an MSM8916 OpenStick (UFI001C / UFI103S / UFIX0X pinout) to community mainline
# Linux 6.12.1-msm8916 (postmarketOS) with patched DTB (3-LED triggers + sim:sel GPIO MUX).
#
# Prerequisites:
#   1. Device already backed up with ./backup-stick.sh (so original boot.img is safely saved).
#   2. Device already upgraded to Debian 13 (Trixie) with device-tree-compiler & initramfs-tools.
#   3. Verify your board GPIO matches UFI001C (LEDs 20/21/22, button 37, SIM MUX 0/1/2/3).
set -euo pipefail

KERNEL_PKG_NAME="linux-postmarketos-qcom-msm8916-6.12.1-r7.apk"
KERNEL_SHA256="d9b576620ed47b1ccd84fa0413ab1de476127fac405e087c14cdfe094a195b4b"
KERNEL_VER="6.12.1-msm8916"
DEFAULT_MIRROR="https://mirrors.tuna.tsinghua.edu.cn/postmarketOS/master/aarch64"

usage() {
  cat <<EOF
Usage:
  upgrade-kernel-6.12.sh <adb-serial> <orig-boot.img> [--apk <local.apk>] [--mirror <url>] [--flash]

Options:
  --apk <path>     Use an already-downloaded $KERNEL_PKG_NAME
  --mirror <url>   Override download mirror (default: $DEFAULT_MIRROR)
  --flash          Actually flash /dev/disk/by-partlabel/boot and reboot (without --flash, builds & verifies boot.img only)
EOF
}

if [[ $# -lt 2 ]]; then
  usage >&2
  exit 2
fi

SERIAL="$1"
ORIG_BOOT="$2"
shift 2

LOCAL_APK=""
MIRROR="$DEFAULT_MIRROR"
DO_FLASH=0

while (($#)); do
  case "$1" in
    --apk) LOCAL_APK="$2"; shift 2 ;;
    --mirror) MIRROR="$2"; shift 2 ;;
    --flash) DO_FLASH=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$ORIG_BOOT" ]] || { echo "ERROR: Original boot.img not found: $ORIG_BOOT" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/openstick-612.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

APK_PATH="$WORK/$KERNEL_PKG_NAME"
if [[ -n "$LOCAL_APK" ]]; then
  cp "$LOCAL_APK" "$APK_PATH"
else
  echo "==> Downloading $KERNEL_PKG_NAME from $MIRROR..."
  curl -fsSL "$MIRROR/$KERNEL_PKG_NAME" -o "$APK_PATH"
fi

echo "==> Verifying kernel package SHA-256..."
ACTUAL_SHA="$(shasum -a 256 "$APK_PATH" | awk '{print $1}')"
if [[ "$ACTUAL_SHA" != "$KERNEL_SHA256" ]]; then
  echo "ERROR: SHA-256 mismatch! Expected $KERNEL_SHA256, got $ACTUAL_SHA" >&2
  exit 1
fi

echo "==> Extracting kernel, DTB, and modules..."
mkdir -p "$WORK/extract"
tar -xzf "$APK_PATH" -C "$WORK/extract" 2>/dev/null || true
[[ -f "$WORK/extract/boot/vmlinuz" ]] || { echo "ERROR: Missing boot/vmlinuz in apk" >&2; exit 1; }
[[ -f "$WORK/extract/boot/dtbs/qcom/msm8916-thwc-ufi001c.dtb" ]] || { echo "ERROR: Missing msm8916-thwc-ufi001c.dtb" >&2; exit 1; }

echo "==> Decompiling upstream UFI001C DTB on $SERIAL and patching LEDs + SIM MUX..."
adb -s "$SERIAL" shell 'mkdir -p /tmp/dtb-612'
adb -s "$SERIAL" push "$WORK/extract/boot/dtbs/qcom/msm8916-thwc-ufi001c.dtb" /tmp/dtb-612/base.dtb >/dev/null
adb -s "$SERIAL" shell 'dtc -I dtb -O dts -o /tmp/dtb-612/base.dts /tmp/dtb-612/base.dtb 2>/dev/null'
adb -s "$SERIAL" pull /tmp/dtb-612/base.dts "$WORK/base.dts" >/dev/null

python3 "$SCRIPT_DIR/patch-ufi001c-dts.py" "$WORK/base.dts" "$WORK/patched.dts"

echo "==> Packing clean modules tarball (COPYFILE_DISABLE=1 to prevent macOS ._ AppleDouble files)..."
COPYFILE_DISABLE=1 tar --no-xattrs -cf "$WORK/modules.tar" -C "$WORK/extract" "usr/lib/modules/$KERNEL_VER" 2>/dev/null \
  || COPYFILE_DISABLE=1 tar -cf "$WORK/modules.tar" -C "$WORK/extract" "usr/lib/modules/$KERNEL_VER"

echo "==> Pushing kernel, modules, and patched DTS to $SERIAL..."
adb -s "$SERIAL" push "$WORK/modules.tar" /var/tmp/modules-6.12.tar >/dev/null
adb -s "$SERIAL" push "$WORK/extract/boot/vmlinuz" "/boot/vmlinuz-$KERNEL_VER" >/dev/null
adb -s "$SERIAL" push "$WORK/patched.dts" /tmp/dtb-612/patched.dts >/dev/null

echo "==> Installing modules, compiling patched DTB, preloading USB gadget modules, and building initrd..."
adb -s "$SERIAL" shell "
set -eu
mkdir -p /boot/dtbs/$KERNEL_VER
dtc -I dts -O dtb -o /boot/dtbs/$KERNEL_VER/msm8916-thwc-ufi001c-openstick.dtb /tmp/dtb-612/patched.dts
rm -rf /usr/lib/modules/$KERNEL_VER
tar -xf /var/tmp/modules-6.12.tar -C /
find /usr/lib/modules/$KERNEL_VER -name '._*' -delete
rm -f /var/tmp/modules-6.12.tar /tmp/dtb-612/base.dtb /tmp/dtb-612/base.dts /tmp/dtb-612/patched.dts
rmdir /tmp/dtb-612 2>/dev/null || true
depmod -a $KERNEL_VER

cat <<'EOF' > /etc/modules-load.d/openstick-usb.conf
libcomposite
usb_f_fs
usb_f_rndis
usb_f_ncm
usb_f_ecm
EOF

mkinitramfs -o /boot/initrd.img-$KERNEL_VER $KERNEL_VER
"

adb -s "$SERIAL" pull "/boot/initrd.img-$KERNEL_VER" "$WORK/initrd.img" >/dev/null
adb -s "$SERIAL" pull "/boot/dtbs/$KERNEL_VER/msm8916-thwc-ufi001c-openstick.dtb" "$WORK/patched.dtb" >/dev/null

OUT_BOOT="$(dirname "$ORIG_BOOT")/boot-$KERNEL_VER-openstick.img"
python3 "$SCRIPT_DIR/bootimg_tool.py" repack \
  "$ORIG_BOOT" \
  "$WORK/extract/boot/vmlinuz" \
  "$WORK/patched.dtb" \
  "$WORK/initrd.img" \
  "$OUT_BOOT"
python3 "$SCRIPT_DIR/bootimg_tool.py" inspect "$OUT_BOOT"

if [[ "$DO_FLASH" -ne 1 ]]; then
  echo ""
  echo "DRY-RUN COMPLETE. Built verified boot image at: $OUT_BOOT"
  echo "Re-run with --flash to write /dev/disk/by-partlabel/boot and reboot."
  echo "Rollback command if needed (lk2nd fastboot): fastboot flash boot \"$ORIG_BOOT\""
  exit 0
fi

HOST_SHA="$(shasum -a 256 "$OUT_BOOT" | awk '{print $1}')"
IMG_SIZE="$(wc -c < "$OUT_BOOT" | tr -d ' ')"
echo "==> Flashing $OUT_BOOT ($IMG_SIZE bytes, sha256=$HOST_SHA) to $SERIAL..."
adb -s "$SERIAL" push "$OUT_BOOT" /var/tmp/boot-new.img >/dev/null
adb -s "$SERIAL" shell "
set -eu
DEV_SHA=\$(sha256sum /var/tmp/boot-new.img | awk '{print \$1}')
[ \"\$DEV_SHA\" = \"$HOST_SHA\" ] || { echo 'Pushed boot.img SHA mismatch!' >&2; exit 1; }
dd if=/var/tmp/boot-new.img of=/dev/disk/by-partlabel/boot bs=1M conv=fsync status=none
sync
RB_SHA=\$(head -c $IMG_SIZE /dev/disk/by-partlabel/boot | sha256sum | awk '{print \$1}')
[ \"\$RB_SHA\" = \"$HOST_SHA\" ] || { echo 'Readback boot partition SHA mismatch!' >&2; exit 1; }
rm -f /var/tmp/boot-new.img
echo 'BOOT PARTITION READBACK SHA-256 VERIFIED 100%.'
"

echo "==> Rebooting $SERIAL into $KERNEL_VER..."
adb -s "$SERIAL" shell 'sync; systemctl reboot' || adb -s "$SERIAL" reboot || true
echo "Done! Wait ~15-20s for $SERIAL to boot. Rollback if needed: fastboot flash boot \"$ORIG_BOOT\""
