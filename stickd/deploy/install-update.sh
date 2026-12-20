#!/bin/sh
# Atomic installer, upgrader, health-checker, auto-rollback, and uninstaller for stickd on OpenStick Debian.
set -eu
umask 077

BASE_DIR="/opt/mysticks"
BIN_DIR="$BASE_DIR/bin"
STAGING_DIR="$BASE_DIR/staging"
UNIT_FILE="/etc/systemd/system/mysticks-agent.service"
HEALTH_URL="http://127.0.0.1:17917/healthz"

mkdir -p "$BIN_DIR"
chmod 700 "$BASE_DIR" "$BIN_DIR"
exec 9>"$BASE_DIR/.upgrade-lock"
flock -n 9 || { echo "Another installation is running" >&2; exit 13; }
if [ -f "$BASE_DIR/data/network-trial.json" ]; then
    echo "Confirm or revert the network trial first." >&2
    exit 14
fi
uninstall_agent() {
    echo "[stickd] Uninstalling mysticks-agent..."
    if [ -f "$UNIT_FILE" ]; then
        systemctl disable --now mysticks-agent.service
        rm -f "$UNIT_FILE"
        systemctl daemon-reload
    fi
    : > "$BASE_DIR/.agent-disabled"
    rm -f "$BIN_DIR/stickd" "$BIN_DIR/stickd.prev" "$BASE_DIR/manifest.json" "$BASE_DIR/manifest.json.prev" "$UNIT_FILE.prev"
    echo "[stickd] Cleanly uninstalled."
    exit 0
}

if [ "${1:-}" = "--uninstall" ]; then
    uninstall_agent
fi

EXPECTED_SHA="${1:-}"
if [ -n "${2:-}" ]; then
    case "$2" in *[!A-Fa-f0-9-]*) exit 2;; esac
    STAGING_DIR="$STAGING_DIR/$2"
fi
STAGED_BIN="$STAGING_DIR/stickd.new"
STAGED_MANIFEST="$STAGING_DIR/manifest.json.new"

if [ -z "$EXPECTED_SHA" ]; then
    echo "[stickd] ERROR: expected sha256 argument is required" >&2
    exit 2
fi

if [ ! -f "$STAGED_BIN" ] || [ ! -f "$STAGED_MANIFEST" ]; then
    echo "[stickd] ERROR: staged files missing under $STAGING_DIR" >&2
    exit 2
fi

# Some legacy adbd builds retain a write handle briefly after push.
# Use a private inode for both verification and execution.
cp "$STAGED_BIN" "$STAGING_DIR/stickd.candidate"
mv -f "$STAGING_DIR/stickd.candidate" "$STAGED_BIN"
# 1. Verify SHA-256 strictly before touching live binary
ACTUAL_SHA=$(sha256sum "$STAGED_BIN" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "[stickd] ERROR: sha256 mismatch (expected=$EXPECTED_SHA actual=$ACTUAL_SHA)" >&2
    rm -f "$STAGED_BIN" "$STAGED_MANIFEST"
    exit 10
fi

chmod 0700 "$STAGED_BIN"
chmod 0600 "$STAGED_MANIFEST"
python3 - "$STAGED_MANIFEST" "$EXPECTED_SHA" "$STAGED_BIN" "$0" "$BASE_DIR/manifest.json" <<'VERIFY'
import hashlib,json,os,re,sys
manifest,expected,binary,installer,installed=sys.argv[1:]
def version(v):
    if not re.fullmatch(r"\d+\.\d+\.\d+",v):
        raise SystemExit("Invalid agent version")
    return tuple(map(int,v.split(".")))
m=json.load(open(manifest))
if m["sha256"]!=expected or m["arch"]!="linux/arm64" or m["protocol_version"]!=1:
    raise SystemExit("Incorrect manifest")
fingerprint=hashlib.sha256()
for path in (binary,installer):
    with open(path,"rb") as f:
        for block in iter(lambda:f.read(65536), b""):
            fingerprint.update(block)
if fingerprint.hexdigest()!=m.get("bundle_sha256"):
    raise SystemExit("Installer and binary do not match release manifest")
candidate=version(m["agent_version"])
if os.path.isfile(installed):
    previous=json.load(open(installed))
    if version(previous["agent_version"]) > candidate:
        raise SystemExit("Downgrade blocked")
VERIFY

# 2. Pre-flight self-check on staged binary (ensures correct arm64 arch & runnable ELF)
if ! "$STAGED_BIN" --self-check; then
    echo "[stickd] ERROR: staged binary failed --self-check" >&2
    rm -f "$STAGED_BIN" "$STAGED_MANIFEST"
    exit 11
fi

"$STAGED_BIN" --version | python3 -c '
import json,sys
actual=json.load(sys.stdin)
expected=json.load(open(sys.argv[1]))
if any(actual[key]!=expected[key] for key in ("sha256","agent_version","protocol_version")):
    raise SystemExit("Binary reports a different release")
' "$STAGED_MANIFEST"

health() {
    HEALTH_OK=0
    i=0
    while [ "$i" -lt 20 ]; do
        resp=$(python3 -c "import urllib.request; print(urllib.request.urlopen('$HEALTH_URL', timeout=1).read().decode())" 2>/dev/null || true)
        if printf '%s' "$resp" | grep -q "\"sha256\":\"$1\""; then
            HEALTH_OK=1
            echo "[stickd] Health check passed"
            break
        fi
        sleep 0.3
        i=$((i + 1))
    done

    [ "$HEALTH_OK" -eq 1 ]
}
OLD_SHA=""
if [ -f "$BIN_DIR/stickd" ]; then
    OLD_SHA=$(sha256sum "$BIN_DIR/stickd" | awk '{print $1}')
fi
WAS_ACTIVE=0
WAS_ENABLED=0
LEGACY=0
systemctl is-active --quiet mysticks-agent.service && WAS_ACTIVE=1
systemctl is-enabled --quiet mysticks-agent.service && WAS_ENABLED=1
if systemctl is-enabled --quiet mysticks-wg-home.service && grep -q '/opt/mysticks/bin/wg-home-autostart.sh' /etc/systemd/system/mysticks-wg-home.service; then
    LEGACY=1
fi
for f in "$BIN_DIR/stickd" "$BASE_DIR/manifest.json" "$UNIT_FILE"; do
    if [ -f "$f" ]; then
        cp -p "$f" "$f.prev.new"
        mv -f "$f.prev.new" "$f.prev"
    else
        rm -f "$f.prev"
    fi
done
rollback() {
    trap - EXIT INT TERM HUP
    echo "[stickd] Restoring prior installation" >&2
    systemctl stop mysticks-agent.service || true
    if [ "$WAS_ENABLED" = 0 ]; then systemctl disable mysticks-agent.service || true; fi
    for f in "$BIN_DIR/stickd" "$BASE_DIR/manifest.json" "$UNIT_FILE"; do
        if [ -f "$f.prev" ]; then mv -f "$f.prev" "$f"; else rm -f "$f"; fi
    done
    systemctl daemon-reload
    if [ "$LEGACY" = 1 ]; then
        systemctl enable mysticks-wg-home.service
        rm -f "$BASE_DIR/.legacy-wg-home"
    fi
    if [ "$WAS_ENABLED" = 1 ]; then systemctl enable mysticks-agent.service; fi
    if [ "$WAS_ACTIVE" = 1 ]; then
        systemctl restart mysticks-agent.service
        health "$OLD_SHA" || { echo "Rollback health check failed" >&2; exit 15; }
        echo "[stickd] Rollback verified." >&2
    fi
    exit 12
}
trap rollback EXIT
trap 'exit 12' INT TERM HUP
# 4. Atomic swap
mv -f "$STAGED_BIN" "$BIN_DIR/stickd"
mv -f "$STAGED_MANIFEST" "$BASE_DIR/manifest.json"

# 5. Write isolated systemd service unit (memory-capped for 512 MiB OpenStick)
cat > "$UNIT_FILE.new" <<'UNIT'
[Unit]
Description=MySticks OpenStick Local Control Agent (stickd)
After=network.target NetworkManager.service ModemManager.service

[Service]
Type=simple
UMask=0077
ExecStart=/opt/mysticks/bin/stickd --listen :17917 --socks-addr 127.0.0.1:10808
Restart=on-failure
RestartSec=2
KillMode=process
TimeoutStopSec=5s
MemoryMax=64M
Environment=GOMEMLIMIT=48MiB
RuntimeDirectory=mysticks
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
PrivateTmp=yes
ProtectHome=read-only
NoNewPrivileges=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$UNIT_FILE.new"
mv -f "$UNIT_FILE.new" "$UNIT_FILE"
systemctl daemon-reload
# Never run the legacy service's ExecStop on the live tunnel.
if [ "$LEGACY" = 1 ]; then
    if [ -e /sys/class/net/home ]; then : > "$BASE_DIR/.legacy-wg-home"; fi
    systemctl disable mysticks-wg-home.service
fi
systemctl enable mysticks-agent.service
systemctl restart mysticks-agent.service
health "$EXPECTED_SHA"
rm -f "$BASE_DIR/.agent-disabled"
trap - EXIT INT TERM HUP
echo "[stickd] Atomic deploy/upgrade succeeded (sha256=$EXPECTED_SHA)."
