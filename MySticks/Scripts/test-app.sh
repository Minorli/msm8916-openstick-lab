#!/bin/sh
# For the optional read-only hardware test, set MYSTICKS_TEST_SERIAL to the attached OpenStick.
set -eu
cd "$(dirname "$0")/.."
dev=$(xcode-select -p)
if [ "$dev" != "/Library/Developer/CommandLineTools" ]; then
    exec swift test "$@"
fi
if [ -z "${SDKROOT:-}" ] && [ -d "$dev/SDKs/MacOSX26.sdk" ]; then
    export SDKROOT="$dev/SDKs/MacOSX26.sdk"
fi
cache=$(mktemp -d "${TMPDIR:-/tmp}/mysticks-test.XXXXXXXX")
frameworks="$dev/Library/Developer/Frameworks"
macros="$dev/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
export CLANG_MODULE_CACHE_PATH="$cache/clang" SWIFTPM_MODULECACHE_OVERRIDE="$cache/swift"
swift test --disable-xctest --disable-sandbox --manifest-cache none \
    --scratch-path "$cache/build" --cache-path "$cache/cache" \
    --config-path "$cache/config" --security-path "$cache/security" \
    -Xswiftc -module-cache-path -Xswiftc "$cache/clang" \
    -Xswiftc "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    -Xswiftc -load-plugin-library -Xswiftc "$macros" "$@"
