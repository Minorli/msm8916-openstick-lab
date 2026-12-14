#!/bin/sh
# Atomic installer, upgrader, health-checker, auto-rollback, and uninstaller for stickd on OpenStick Debian.
set -eu

BASE_DIR="/opt/mysticks"
BIN_DIR="$BASE_DIR/bin"
STAGING_DIR="$BASE_DIR/staging"
UNIT_FILE="/etc/systemd/system/mysticks-agent.service"
HEALTH_URL="http://127.0.0.1:17917/healthz"

uninstall_agent() {
    echo "[stickd] Uninstalling mysticks-agent..."
    systemctl disable --now mysticks-agent.service >/dev/null 2>&1 || true
    rm -f "$UNIT_FILE"
    systemctl daemon-reload >/dev/null 2>&1 || true
    rm -rf "$BASE_DIR"
    echo "[stickd] Cleanly uninstalled."
    exit 0
}

if [ "${1:-}" = "--uninstall" ]; then
    uninstall_agent
fi

EXPECTED_SHA="${1:-}"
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

# 1. Verify SHA-256 strictly before touching live binary
ACTUAL_SHA=$(sha256sum "$STAGED_BIN" | awk '{print $1}')
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "[stickd] ERROR: sha256 mismatch (expected=$EXPECTED_SHA actual=$ACTUAL_SHA)" >&2
    rm -f "$STAGED_BIN" "$STAGED_MANIFEST"
    exit 10
fi

chmod 0755 "$STAGED_BIN"

# 2. Pre-flight self-check on staged binary (ensures correct arm64 arch & runnable ELF)
if ! "$STAGED_BIN" --self-check; then
    echo "[stickd] ERROR: staged binary failed --self-check" >&2
    rm -f "$STAGED_BIN" "$STAGED_MANIFEST"
    exit 11
fi

mkdir -p "$BIN_DIR"

# 3. Backup existing binary & manifest for atomic rollback
HAD_PREV=0
if [ -f "$BIN_DIR/stickd" ]; then
    cp -f "$BIN_DIR/stickd" "$BIN_DIR/stickd.prev"
    HAD_PREV=1
fi
if [ -f "$BASE_DIR/manifest.json" ]; then
    cp -f "$BASE_DIR/manifest.json" "$BASE_DIR/manifest.json.prev"
fi

rollback() {
    reason="$1"
    echo "[stickd] ROLLBACK triggered: $reason" >&2
    if [ "$HAD_PREV" -eq 1 ] && [ -f "$BIN_DIR/stickd.prev" ]; then
        mv -f "$BIN_DIR/stickd.prev" "$BIN_DIR/stickd"
        [ -f "$BASE_DIR/manifest.json.prev" ] && mv -f "$BASE_DIR/manifest.json.prev" "$BASE_DIR/manifest.json"
        systemctl restart mysticks-agent.service >/dev/null 2>&1 || true
        echo "[stickd] Rolled back to previous working stickd." >&2
    else
        systemctl stop mysticks-agent.service >/dev/null 2>&1 || true
        rm -f "$BIN_DIR/stickd" "$BASE_DIR/manifest.json"
    fi
    exit 12
}

# 4. Atomic swap
mv -f "$STAGED_BIN" "$BIN_DIR/stickd"
mv -f "$STAGED_MANIFEST" "$BASE_DIR/manifest.json"

# 5. Write isolated systemd service unit (memory-capped for 512 MiB OpenStick)
cat > "$UNIT_FILE" <<'UNIT'
[Unit]
Description=MySticks OpenStick Local Control Agent (stickd)
After=network.target NetworkManager.service ModemManager.service

[Service]
Type=simple
ExecStart=/opt/mysticks/bin/stickd --listen 127.0.0.1:17917 --socks-addr 127.0.0.1:10808
Restart=on-failure
RestartSec=2
MemoryMax=64M
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable mysticks-agent.service >/dev/null 2>&1 || true
if ! systemctl restart mysticks-agent.service; then
    rollback "systemctl restart failed"
fi

# 6. Verify /healthz returns matching SHA-256 within 6 seconds
HEALTH_OK=0
i=0
while [ "$i" -lt 20 ]; do
    resp=$(python3 -c "import urllib.request; print(urllib.request.urlopen('$HEALTH_URL', timeout=1).read().decode())" 2>/dev/null || true)
    if printf '%s' "$resp" | grep -q "\"sha256\":\"$EXPECTED_SHA\""; then
        HEALTH_OK=1
        echo "[stickd] Health check passed: $resp"
        break
    fi
    sleep 0.3
    i=$((i + 1))
done

if [ "$HEALTH_OK" -ne 1 ]; then
    rollback "healthz verification failed for sha256=$EXPECTED_SHA"
fi

rm -rf "$STAGING_DIR"
echo "[stickd] Atomic deploy/upgrade succeeded (sha256=$EXPECTED_SHA)."
