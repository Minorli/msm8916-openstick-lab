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

# Capabilities come from the agent itself so the manifest cannot drift from the code.
HOST_VERSION=$("$GO_BIN" run ./cmd/stickd --version)
printf '%s' "$HOST_VERSION" | python3 -I -c '
import json, sys
info = json.load(sys.stdin)
version, sha, bundle, built = sys.argv[1:5]
if info["agent_version"] != version:
    raise SystemExit("agent version mismatch: %s != %s" % (info["agent_version"], version))
manifest = {
    "agent_version": version,
    "protocol_version": info["protocol_version"],
    "arch": "linux/arm64",
    "sha256": sha,
    "bundle_sha256": bundle,
    "capabilities": info["capabilities"],
    "built_at": built,
}
json.dump(manifest, sys.stdout, indent=2)
print()
' "$VERSION" "$SHA" "$BUNDLE_SHA" "$BUILT_AT" > "$OUT_DIR/manifest.json"

echo "Built arm64 agent:"
ls -lh "$OUT_DIR/stickd-linux-arm64"
cat "$OUT_DIR/manifest.json"
