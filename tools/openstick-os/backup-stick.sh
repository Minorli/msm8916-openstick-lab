#!/usr/bin/env bash
# Back up all critical MSM8916 OpenStick eMMC partitions (including radio calibration
# fsc/fsg/modemst1/modemst2, aboot, boot) and system configs over ADB with dual-side SHA-256 verification.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  backup-stick.sh <adb-serial> <output-dir-outside-git>

Example:
  ./backup-stick.sh openstick-1679 "$HOME/Library/Application Support/MySticks/Backups/openstick-1679/pre-upgrade"
EOF
}

if [[ $# -ne 2 ]]; then
  usage >&2
  exit 2
fi

SERIAL="$1"
OUT_DIR="$2"

# Refuse writing device calibration backups inside any Git repository
mkdir -p "$(dirname "$OUT_DIR")"
ABS_PARENT="$(cd "$(dirname "$OUT_DIR")" && pwd)"
ABS_OUT="$ABS_PARENT/$(basename "$OUT_DIR")"
if git -C "$ABS_PARENT" rev-parse --show-toplevel >/dev/null 2>&1; then
  echo "ERROR: Refusing to write device backup inside a Git repository: $ABS_OUT" >&2
  exit 1
fi
if [[ -e "$ABS_OUT" ]]; then
  echo "ERROR: Output directory already exists (refusing to overwrite): $ABS_OUT" >&2
  exit 1
fi

mkdir -p "$ABS_OUT/partitions"
chmod 700 "$ABS_OUT"

echo "==> Dumping partitions & system configs on $SERIAL..."
adb -s "$SERIAL" shell '
set -eu
rm -rf /var/tmp/openstick-backup
mkdir -p /var/tmp/openstick-backup/partitions
for part in cdt sbl1 rpm tz hyp sec modemst1 modemst2 fsc fsg aboot boot devinfo persist; do
  if [ -e "/dev/disk/by-partlabel/$part" ]; then
    dd if="/dev/disk/by-partlabel/$part" of="/var/tmp/openstick-backup/partitions/$part.img" bs=1M status=none
  fi
done
tar -czf /var/tmp/openstick-backup/system-config-backup.tar.gz \
  /boot /etc/apt /etc/NetworkManager/system-connections /etc/ssh \
  /usr/sbin/openstick-sim-changer.sh /usr/sbin/linux-usb-gadget \
  /usr/local/sbin /opt/mysticks 2>/dev/null || true
sha256sum /var/tmp/openstick-backup/partitions/*.img /var/tmp/openstick-backup/system-config-backup.tar.gz \
  > /var/tmp/openstick-backup/SHA256SUMS.device.txt
'

echo "==> Pulling backup to $ABS_OUT..."
adb -s "$SERIAL" pull /var/tmp/openstick-backup/partitions/. "$ABS_OUT/partitions/"
adb -s "$SERIAL" pull /var/tmp/openstick-backup/system-config-backup.tar.gz "$ABS_OUT/system-config-backup.tar.gz"
adb -s "$SERIAL" pull /var/tmp/openstick-backup/SHA256SUMS.device.txt "$ABS_OUT/SHA256SUMS.device.txt"
adb -s "$SERIAL" shell 'rm -rf /var/tmp/openstick-backup'

echo "==> Verifying SHA-256 checksums..."
(
  cd "$ABS_OUT"
  shasum -a 256 partitions/*.img system-config-backup.tar.gz > SHA256SUMS.host.txt
  diff -u <(awk '{print $1}' SHA256SUMS.device.txt) <(awk '{print $1}' SHA256SUMS.host.txt)
)
echo "OK: Backup verified 100% intact at $ABS_OUT"
