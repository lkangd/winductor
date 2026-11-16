#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Winductor"
BUNDLE_ID="com.lkangd.winductor" # Stable identifier preserves existing TCC grants.
DISPLAY_NAME="Winductor"
SELF_SIGNED_IDENTITY="Winductor Dev"

cd "$(dirname "$0")/.."
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

BUILD_ARGS=(-c release --product "$APP_NAME")
if [ "${RELEASE:-0}" = "1" ]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi

if [ -n "${CODESIGN_IDENTITY:-}" ]; then
    IDENTITY="$CODESIGN_IDENTITY"
else
    DEVELOPER_IDS="$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | tr -d '"' | sort -u || true)"
    COUNT="$(printf '%s' "$DEVELOPER_IDS" | grep -c . || true)"
    if [ "$COUNT" = "1" ]; then
        IDENTITY="$DEVELOPER_IDS"
    elif [ "$COUNT" != "0" ]; then
        echo "Error: Multiple Developer ID Application certificates found; set CODESIGN_IDENTITY:" >&2
        printf '  %s\n' "$DEVELOPER_IDS" >&2
        exit 1
    elif security find-certificate -c "$SELF_SIGNED_IDENTITY" >/dev/null 2>&1; then
        IDENTITY="$SELF_SIGNED_IDENTITY"
    else
        cat >&2 <<MSG
Error: No Developer ID Application certificate or "$SELF_SIGNED_IDENTITY" certificate was found.

Create a self-signed code-signing certificate in Keychain Access using Certificate Assistant,
named "$SELF_SIGNED_IDENTITY", then retry. For Developer ID distribution,
run Scripts/setup-distribution.sh; see docs/signing.md.
MSG
        exit 1
    fi
fi

TIMESTAMP_FLAG="--timestamp=none"
case "$IDENTITY" in
    "Developer ID Application:"*) TIMESTAMP_FLAG="--timestamp" ;;
esac

echo "==> swift build ${BUILD_ARGS[*]}"
swift build "${BUILD_ARGS[@]}" "$@"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
BIN="$BIN_DIR/$APP_NAME"
if [ ! -x "$BIN" ]; then
    echo "Error: Executable not found: $BIN" >&2
    exit 1
fi

echo "==> Assemble $APP_DIR ($VERSION ($BUILD_NUMBER), $(lipo -archs "$BIN"))"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
cp "$BIN" "$APP_DIR/Contents/MacOS/$APP_NAME"

BRAND_DIR="Resources/Brand"
RES_DIR="$APP_DIR/Contents/Resources"
mkdir -p "$RES_DIR"
# Copy the actual SwiftPM bundle; packaged execution never uses checkout resources.
LOCALIZATION_BUNDLE="$BIN_DIR/Winductor_Localization.bundle"
if [ ! -d "$LOCALIZATION_BUNDLE" ]; then
    echo "Error: SwiftPM localization bundle missing: $LOCALIZATION_BUNDLE" >&2
    exit 1
fi
cp -R "$LOCALIZATION_BUNDLE" "$RES_DIR/"
for state in Idle Restoring NotReady; do
    for suffix in "" "@2x"; do
        cp "$BRAND_DIR/MenuBar${state}${suffix}.png" "$RES_DIR/"
    done
done
cp "$BRAND_DIR/AppIconSubject.png" "$RES_DIR/"
if ! ACTOOL="$(xcrun --find actool 2>/dev/null)"; then
    echo "Error: actool is unavailable. Install Xcode and select it with sudo xcode-select -s /Applications/Xcode.app" >&2
    exit 1
fi
ICON_PLIST="$BUILD_DIR/AppIcon.partial.plist"
"$ACTOOL" "$BRAND_DIR/AppIcon.icon" --compile "$RES_DIR" --platform macosx --minimum-deployment-target 15.0 \
    --app-icon AppIcon --output-partial-info-plist "$ICON_PLIST" --errors --warnings --output-format human-readable-text
for f in Assets.car AppIcon.icns; do
    [ -f "$RES_DIR/$f" ] || { echo "Error: actool did not produce $f (see output above)" >&2; exit 1; }
done
rm -f "$ICON_PLIST"

ICONSET="$BUILD_DIR/AppIconLegacy.iconset"
rm -rf "$ICONSET"
swift Scripts/legacy-app-icon.swift "$BRAND_DIR/AppIcon.icon/Assets/Subject.png" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIconLegacy.icns"
rm -rf "$ICONSET"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array><string>en</string><string>zh-Hans</string><string>zh-Hant</string></array>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key>
    <string>AppIconLegacy</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>app.winductor.preset-app</string>
            <key>UTTypeDescription</key>
            <string>Winductor Preset App</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> codesign $IDENTITY (Hardened Runtime, $TIMESTAMP_FLAG)"
if ! codesign --force --options runtime "$TIMESTAMP_FLAG" --sign "$IDENTITY" "$APP_DIR"; then
    cat >&2 <<MSG
Error: Certificate "$IDENTITY" cannot sign the application. Check its private key and,
for Developer ID signing, connectivity to Apple's timestamp server.
Import a .p12 backup or follow docs/signing.md to recreate the certificate.
MSG
    exit 1
fi
codesign --verify --strict --verbose=1 "$APP_DIR"

if [ "${SKIP_LAUNCH_SERVICES_REGISTRATION:-0}" != "1" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_DIR" || true
fi

echo "==> Complete:$APP_DIR"
echo "    Launch: open $APP_DIR (menu bar app; a Dock icon appears while the Main Window is open)"
echo "    Verify: codesign -dv $APP_DIR (Identifier=$BUNDLE_ID, runtime flag)"
