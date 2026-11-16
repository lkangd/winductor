#!/usr/bin/env bash
# make-dmg.sh — Package the existing build/Winductor.app as build/Winductor-<VERSION>.dmg and sign the DMG with the app certificate.
# Does not build or notarize: make dmg first runs RELEASE=1 make-app.sh; make release calls this after notarizing the app, then notarizes the DMG.
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Winductor"
APP_DIR="build/$APP_NAME.app"
VERSION="$(tr -d '[:space:]' < VERSION)"
DMG="build/$APP_NAME-$VERSION.dmg"
STAGING="build/dmg-staging"

[ -d "$APP_DIR" ] || { echo "Error: $APP_DIR is missing; run Scripts/make-app.sh first" >&2; exit 1; }
IDENTITY="$(codesign -dvv "$APP_DIR" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
[ -n "$IDENTITY" ] || { echo "Error: $APP_DIR has no certificate signature" >&2; exit 1; }

echo "==> Packaging $DMG"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
cp -R "$APP_DIR" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGING"

TIMESTAMP_FLAG="--timestamp=none"
case "$IDENTITY" in
    "Developer ID Application:"*) TIMESTAMP_FLAG="--timestamp" ;;
esac
codesign --force "$TIMESTAMP_FLAG" --sign "$IDENTITY" "$DMG"
codesign --verify --verbose=1 "$DMG"
echo "==> Done: $DMG (signed by: $IDENTITY)"
