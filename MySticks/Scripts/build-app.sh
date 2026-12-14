#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
REPO_DIR=$(CDPATH= cd -- "$PROJECT_DIR/.." && pwd)
CONFIG="${1:-debug}"

# 1. Test and cross-compile embedded linux/arm64 stickd agent
if [ -x "$REPO_DIR/stickd/Scripts/build-agent.sh" ]; then
    sh "$REPO_DIR/stickd/Scripts/build-agent.sh"
fi

cd "$PROJECT_DIR"

export TMPDIR="${TMPDIR:-/tmp}"
export CLANG_MODULE_CACHE_PATH="/tmp/mysticks-clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="/tmp/mysticks-swift-cache"

# CommandLineTools for macOS 27+ omits SwiftUIMacros; fall back to MacOSX26 SDK when Xcode.app is absent.
if [ -z "${SDKROOT:-}" ]; then
    DEV_DIR=$(xcode-select -p 2>/dev/null || true)
    if [ "$DEV_DIR" = "/Library/Developer/CommandLineTools" ] && [ -d "$DEV_DIR/SDKs/MacOSX26.sdk" ]; then
        export SDKROOT="$DEV_DIR/SDKs/MacOSX26.sdk"
    fi
fi

echo "Building MySticks ($CONFIG)..."
swift build -c "$CONFIG" \
    --disable-sandbox \
    --cache-path /tmp/mysticks-spm-cache \
    --config-path /tmp/mysticks-spm-config \
    --security-path /tmp/mysticks-spm-security \
    --manifest-cache none \
    -Xswiftc -module-cache-path -Xswiftc /tmp/mysticks-clang-cache

BIN_DIR=$(swift build -c "$CONFIG" \
    --disable-sandbox \
    --cache-path /tmp/mysticks-spm-cache \
    --config-path /tmp/mysticks-spm-config \
    --security-path /tmp/mysticks-spm-security \
    --manifest-cache none \
    --show-bin-path)
BIN_PATH="$BIN_DIR/MySticks"

APP_DIR="$PROJECT_DIR/dist/MySticks.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/MySticks"
chmod +x "$MACOS_DIR/MySticks"

# Generate native macOS .icns icon and 1024px preview directly
swift -module-cache-path /tmp/mysticks-clang-cache "$SCRIPT_DIR/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns" "$PROJECT_DIR/Resources/AppIcon-1024.png"
cp -f "$PROJECT_DIR/Resources/AppIcon-1024.png" "$RESOURCES_DIR/AppIcon.png"

# Embed arm64 stickd agent payload into app bundle Resources/agent/
if [ -d "$PROJECT_DIR/Resources/agent" ]; then
    mkdir -p "$RESOURCES_DIR/agent"
    cp -f "$PROJECT_DIR/Resources/agent/stickd-linux-arm64" "$RESOURCES_DIR/agent/"
    cp -f "$PROJECT_DIR/Resources/agent/manifest.json" "$RESOURCES_DIR/agent/"
    cp -f "$PROJECT_DIR/Resources/agent/install-update.sh" "$RESOURCES_DIR/agent/"
    chmod +x "$RESOURCES_DIR/agent/install-update.sh"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>MySticks</string>
    <key>CFBundleExecutable</key>
    <string>MySticks</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.opensticklab.MySticks</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MySticks</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
PLIST

# Ad-hoc sign and refresh LaunchServices icon cache so Dock/Finder display AppIcon immediately
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
touch "$APP_DIR"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DIR" >/dev/null 2>&1 || true

echo "Built bundle: $APP_DIR"
