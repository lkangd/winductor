#!/usr/bin/env bash
# UI verification requires the production app linked SDK and real 1×/2× backing scales.
# Usage: bash Scripts/test-mainwindow-render.sh [output-directory] [1|2]
# Individual diagnostics may skip without a real display; make check-ui aggregates skips, SDK, and backing for full acceptance.
# Agent-neutral macOS check; does not depend on Pi or other coding agents.
# Copies/re-signs the XCTest host only in a temporary directory; leaves Xcode, product SDK, app signature, and system settings unchanged.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="${WINDUCTOR_APP_BUNDLE_PATH:-$ROOT/build/Winductor.app}"
BIN="$APP/Contents/MacOS/Winductor"
OUT="${1:-/tmp/winductor-mainwindow-render}"
SCALE="${2:-1}"
[[ "$SCALE" == 1 || "$SCALE" == 2 ]] || { echo "scale must be 1 or 2" >&2; exit 2; }
[[ -x "$BIN" ]] || { echo "Run make app first" >&2; exit 2; }
DEV="$(xcode-select -p)"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
SDK="$(otool -l "$BIN" | awk '$1 == "sdk" { print $2; exit }')"
[[ -n "$SDK" ]] || { echo "Cannot read the product linked SDK" >&2; exit 2; }

# Build the test bundle; run only non-rendering style unit tests. Default XCTest appearance is not acceptance evidence.
swift test --filter MainWindowStyleTests
BUNDLE="$ROOT/.build/debug/MenubarKitTests.xctest"
if [[ ! -d "$BUNDLE" ]]; then BUNDLE="$ROOT/.build/debug/WinductorPackageTests.xctest"; fi
[[ -d "$BUNDLE" ]] || { echo "XCTest bundle not found" >&2; exit 2; }
HOST_DIR="$(mktemp -d /tmp/winductor-ui-xctest.XXXXXX)"
trap 'rm -rf "$HOST_DIR"' EXIT
HOST="$(xcrun -f xctest)"
HOST_MIN="$(otool -l "$HOST" | awk '$1 == "minos" { print $2; exit }')"
xcrun vtool -set-build-version macos "$HOST_MIN" "$SDK" -replace -output "$HOST_DIR/xctest" "$HOST"
chmod +x "$HOST_DIR/xctest"
codesign --force --sign - --identifier local.winductor.ui-test-host "$HOST_DIR/xctest"
mkdir -p "$OUT"
export DYLD_FRAMEWORK_PATH="$DEV/Platforms/MacOSX.platform/Developer/Library/Frameworks:$DEV/Platforms/MacOSX.platform/Developer/Library/PrivateFrameworks"
export DYLD_LIBRARY_PATH="$DEV/Platforms/MacOSX.platform/Developer/usr/lib:$DEV/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx"
export WINDUCTOR_APP_BUNDLE_PATH="$APP"
export WINDUCTOR_MAINWINDOW_RENDER_DIR="$OUT"
export WINDUCTOR_MAINWINDOW_RENDER_SCALE="$SCALE"
echo "==> UI host linked-SDK=$SDK, requested backing=${SCALE}×"
# Run every language in a fresh process. Each required case must pass in each process.
result=0
for language in ${WINDUCTOR_RENDER_LANGUAGES:-en zh-Hans zh-Hant}; do
    export WINDUCTOR_RENDER_LANGUAGE="$language"
    export WINDUCTOR_MAINWINDOW_RENDER_DIR="$OUT/$language"
    export WINDUCTOR_PERMISSION_RENDER_DIR="$OUT/$language"
    export WINDUCTOR_POPOVER_RENDER_DIR="$OUT/$language"
    mkdir -p "$OUT/$language"
    echo "[render-language] $language"
    "$HOST_DIR/xctest" -XCTest "${WINDUCTOR_RENDER_FILTER:-MenubarKitTests.MainWindowRenderHarness/testContentButtonLabelsAreVerticallyCentered,MenubarKitTests.MainWindowRenderHarness/testContentButtonStyleKeepsActionsAndDisabledState,MenubarKitTests.MainWindowRenderHarness/testProductionWindowDragUsesSameSessionAtSourceAndDestination,MenubarKitTests.MainWindowRenderHarness/testRenderLocalizationMatrix,MenubarKitTests.PermissionGuideRenderHarness/testRenderPermissionWindowCases,MenubarKitTests.RestorePopoverRenderHarness/testRenderPopoverCases}" "$BUNDLE" || result=1
done
exit "$result"
