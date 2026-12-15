#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
STICKD_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
REPO_DIR=$(CDPATH= cd -- "$STICKD_DIR/.." && pwd)
OUT_DIR="$REPO_DIR/MySticks/Resources/agent"

GO_BIN="${GO_BIN:-}"
if [ -z "$GO_BIN" ]; then
    if [ -x "$HOME/.local/bin/go" ]; then
        GO_BIN="$HOME/.local/bin/go"
    else
        GO_BIN=$(command -v go)
    fi
fi

mkdir -p "$OUT_DIR"
export GOCACHE="${GOCACHE:-/tmp/mysticks-gocache}"
export GOPATH="${GOPATH:-/tmp/mysticks-gopath}"

cd "$STICKD_DIR"

echo "Running stickd unit tests..."
"$GO_BIN" test -v ./...

echo "Cross-compiling stickd for linux/arm64..."
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$OUT_DIR/stickd-linux-arm64" ./cmd/stickd

SHA=$(shasum -a 256 "$OUT_DIR/stickd-linux-arm64" | awk '{print $1}')
VERSION=$(sed -n 's/.*AgentVersion[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$STICKD_DIR/internal/agent/types.go" | head -n 1)
BUILT_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

cp "$STICKD_DIR/deploy/install-update.sh" "$OUT_DIR/install-update.sh"
chmod +x "$OUT_DIR/install-update.sh"

# Combined bundle fingerprint covers BOTH the arm64 binary AND the installer/systemd unit script,
# so changing unit flags or helper scripts without touching Go code still forces an atomic upgrade.
BUNDLE_SHA=$(cat "$OUT_DIR/stickd-linux-arm64" "$OUT_DIR/install-update.sh" | shasum -a 256 | awk '{print $1}')

cat > "$OUT_DIR/manifest.json" <<EOF
{
  "agent_version": "$VERSION",
  "protocol_version": 1,
  "arch": "linux/arm64",
  "sha256": "$SHA",
  "bundle_sha256": "$BUNDLE_SHA",
  "capabilities": [
    "telemetry.v1",
    "snapshot.v2",
    "network.trial",
    "sms.delivery",
    "policy.v1",
    "wifi.ap",
    "wifi.sta",
    "usb.gadget.configfs",
    "routes.option121",
    "sim.mux.gpio",
    "modem.mmcli",
    "sms.mmcli",
    "voice.mmcli",
    "socks5.builtin",
    "diagnostics.readonly",
    "powerbank.watchdog",
    "web.ui",
    "time.sync",
    "flash.guard",
    "auth.pin",
    "mss.clamping",
    "vpn.wireguard",
    "sms.archive",
    "sms.webhook",
    "bearer.watchdog",
    "euicc.lpac"
  ],
  "built_at": "$BUILT_AT"
}
EOF

echo "Built arm64 agent:"
ls -lh "$OUT_DIR/stickd-linux-arm64"
cat "$OUT_DIR/manifest.json"
