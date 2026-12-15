#!/bin/sh
# Package MySticks.app into a verified compressed macOS DMG + SHA256SUMS.txt for GitHub Releases.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
DIST_DIR="$PROJECT_DIR/dist"
APP_PATH="$DIST_DIR/MySticks.app"

REBUILD=1
for arg in "$@"; do
    case "$arg" in
        --no-build) REBUILD=0 ;;
        *) echo "Usage: $0 [--no-build]" >&2; exit 2 ;;
    esac
done

if [ "$REBUILD" -eq 1 ] || [ ! -d "$APP_PATH" ]; then
    sh "$SCRIPT_DIR/build-app.sh" release
fi

if [ ! -d "$APP_PATH" ]; then
    echo "ERROR: $APP_PATH not found" >&2
    exit 1
fi

echo "Verifying app signature and embedded agent integrity..."
codesign --verify --deep --strict "$APP_PATH"

VERSION=$(python3 - "$APP_PATH" <<'CHECK'
import hashlib, json, pathlib, plistlib, re, sys
app = pathlib.Path(sys.argv[1])
plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
version = plist.get("CFBundleShortVersionString", "")
agent_dir = app / "Contents/Resources/agent"
manifest = json.loads((agent_dir / "manifest.json").read_bytes())
binary = (agent_dir / "stickd-linux-arm64").read_bytes()
installer = (agent_dir / "install-update.sh").read_bytes()
if (not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
    or manifest.get("agent_version") != version
    or manifest.get("sha256") != hashlib.sha256(binary).hexdigest()
    or manifest.get("bundle_sha256") != hashlib.sha256(binary + installer).hexdigest()):
    raise SystemExit("Refusing to package mismatched app and embedded stickd resources")
print(version)
CHECK
)

ARCH=$(uname -m)
DMG_NAME="MySticks-${VERSION}-macos-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
SUMS_PATH="$DIST_DIR/SHA256SUMS.txt"

WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mysticks-dmg.XXXXXXXX")
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM HUP

STAGE_DIR="$WORK_DIR/stage"
TMP_DMG="$WORK_DIR/$DMG_NAME"
mkdir -p "$STAGE_DIR"

ditto "$APP_PATH" "$STAGE_DIR/MySticks.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating compressed DMG ($DMG_NAME)..."
hdiutil create \
    -volname "MySticks $VERSION" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$TMP_DMG" >/dev/null

echo "Verifying DMG integrity..."
hdiutil verify "$TMP_DMG" >/dev/null

mv -f "$TMP_DMG" "$DMG_PATH"

(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" > "$SUMS_PATH"
)

echo "Packaged DMG:"
ls -lh "$DMG_PATH"
cat "$SUMS_PATH"
