#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
REPO_DIR=$(CDPATH= cd -- "$PROJECT_DIR/.." && pwd)
CONFIG="${1:-debug}"

# 1. Test and cross-compile embedded linux/arm64 stickd agent
sh "$REPO_DIR/stickd/Scripts/build-agent.sh"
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

mkdir -p "$PROJECT_DIR/dist"
PUBLISH="$PROJECT_DIR/dist/MySticks.app"
TEMP_BUILD=$(mktemp -d "$PROJECT_DIR/dist/.build.XXXXXXXX")
APP_DIR="$TEMP_BUILD/MySticks.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/MySticks"
chmod +x "$MACOS_DIR/MySticks"

# Generate native macOS .icns icon and 1024px preview directly
swift -module-cache-path /tmp/mysticks-clang-cache "$SCRIPT_DIR/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.png"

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
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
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
    <string>GENERATED</string>
    <key>CFBundleVersion</key>
    <string>GENERATED</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
# Use the exact release just embedded. Do not publish a partial or mixed application.
VERSION=$(python3 - "$RESOURCES_DIR/agent" <<'CHECK'
import hashlib,json,pathlib,re,sys
root=pathlib.Path(sys.argv[1])
manifest=json.loads((root/"manifest.json").read_bytes())
binary=(root/"stickd-linux-arm64").read_bytes()
installer=(root/"install-update.sh").read_bytes()
if (manifest["sha256"]!=hashlib.sha256(binary).hexdigest()
    or manifest["bundle_sha256"]!=hashlib.sha256(binary+installer).hexdigest()
    or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+",manifest["agent_version"])):
    raise SystemExit("Refusing to publish mixed agent resources")
print(manifest["agent_version"])
CHECK
)
BUILD_NUM=$(python3 - "$VERSION" <<'BN'
import sys
major, minor, patch = map(int, sys.argv[1].split("."))
print(major * 10000 + minor * 100 + patch)
BN
)
plutil -replace CFBundleShortVersionString -string "$VERSION" "$CONTENTS_DIR/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUM" "$CONTENTS_DIR/Info.plist"
plutil -lint "$CONTENTS_DIR/Info.plist"

# Ad-hoc sign and refresh LaunchServices icon cache so Dock/Finder display AppIcon immediately
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"
# Swap complete app bundles in one filesystem operation. Keep the published
# application untouched until the new bundle passes validation.
python3 - "$APP_DIR" "$PUBLISH" <<'PUBLISH_APP'
import ctypes,os,pathlib,shutil,sys
src,dst=map(pathlib.Path,sys.argv[1:])
if dst.is_symlink():
    raise SystemExit("Refusing to replace a symlink")
if dst.exists():
    if not (dst / "Contents/MacOS/MySticks").is_file():
        raise SystemExit("Unexpected item at the application path")
    libc=ctypes.CDLL(None,use_errno=True)
    if libc.renamex_np(os.fsencode(src),os.fsencode(dst),2)!=0: # Darwin RENAME_SWAP
        raise OSError(ctypes.get_errno(),"Cannot swap app bundles")
    shutil.rmtree(src)
else:
    os.rename(src,dst)
src.parent.rmdir()
PUBLISH_APP
APP_DIR="$PUBLISH"
echo "Verified MySticks and stickd v$VERSION"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DIR" >/dev/null 2>&1 || true

echo "Built bundle: $APP_DIR"

# Atomically install the verified bundle into /Applications (override with MYSTICKS_INSTALL_APP_DIR or skip with MYSTICKS_SKIP_INSTALL=1).
INSTALL_DIR="${MYSTICKS_INSTALL_APP_DIR:-/Applications}"
if [ "${MYSTICKS_SKIP_INSTALL:-0}" != "1" ]; then
    if [ -d "$INSTALL_DIR" ] && [ -w "$INSTALL_DIR" ]; then
        INSTALL_DST="$INSTALL_DIR/MySticks.app"
        INSTALL_STAGE=$(mktemp -d "$INSTALL_DIR/.MySticks.install.XXXXXXXX")
        STAGE_APP="$INSTALL_STAGE/MySticks.app"
        ditto "$APP_DIR" "$STAGE_APP"
        codesign --verify --deep --strict "$STAGE_APP"
        python3 - "$STAGE_APP" "$INSTALL_DST" <<'INSTALL_APP'
import ctypes,os,pathlib,shutil,sys
src,dst=map(pathlib.Path,sys.argv[1:])
if dst.is_symlink():
    raise SystemExit("Refusing to replace a symlink")
if dst.exists():
    if not (dst / "Contents/MacOS/MySticks").is_file():
        raise SystemExit("Unexpected item at the install path")
    libc=ctypes.CDLL(None,use_errno=True)
    if libc.renamex_np(os.fsencode(src),os.fsencode(dst),2)!=0: # Darwin RENAME_SWAP
        raise OSError(ctypes.get_errno(),"Cannot swap installed app bundle")
    shutil.rmtree(src)
else:
    os.rename(src,dst)
src.parent.rmdir()
INSTALL_APP
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL_DST" >/dev/null 2>&1 || true
        echo "Installed bundle: $INSTALL_DST"
    else
        echo "Note: $INSTALL_DIR is not writable; skipped installing MySticks.app there."
    fi
fi
