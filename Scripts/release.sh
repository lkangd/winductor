#!/usr/bin/env bash
# release.sh — Developer ID distribution: build → notarize .app → package DMG → notarize DMG → verify → tag → GitHub Release.
# Usage: update VERSION and commit first, then make release (or Scripts/release.sh).
#   NOTARY_PROFILE=name   Override the notarytool keychain profile (default: winductor-notary)
# One-time prerequisites (certificate, notary credentials, GitHub repo): Scripts/setup-distribution.sh
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Winductor"
APP_DIR="build/$APP_NAME.app"
NOTARY_PROFILE="${NOTARY_PROFILE:-winductor-notary}"
VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v$VERSION"
DMG="build/$APP_NAME-$VERSION.dmg"
WORK="build/release-work"

die() { echo "Error: $*" >&2; exit 1; }

notarize() {
    local file="$1" result status id
    result="$WORK/notary-$(basename "$file").json"
    echo "==> Submitting for notarization: $file (usually a few minutes)"
    xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$result" || true
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || echo unknown)"
    id="$(plutil -extract id raw -o - "$result" 2>/dev/null || echo "")"
    if [ "$status" != "Accepted" ]; then
        echo "Notarization failed (status=$status)." >&2
        [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
        cat "$result" >&2
        exit 1
    fi
    echo "    Notarization passed ($id)"
}

echo "==> Preflight $TAG"
[ -z "$(git status --porcelain)" ] || die "Working tree is dirty; commit or clean it first (a release must correspond to a fixed commit)"
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "tag $TAG already exists; increment VERSION first"
git remote get-url origin >/dev/null 2>&1 || die "No origin remote; run Scripts/setup-distribution.sh first"
gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run gh auth login first"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || die "No usable notarization credentials for $NOTARY_PROFILE in Keychain; run Scripts/setup-distribution.sh first"

echo "==> swift test"
swift test

rm -rf "$WORK"
mkdir -p "$WORK"
RELEASE=1 bash Scripts/make-app.sh

IDENTITY="$(codesign -dvv "$APP_DIR" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
case "$IDENTITY" in
    "Developer ID Application:"*) ;;
    *) die "Release builds require a Developer ID Application certificate; current identity: $IDENTITY" ;;
esac

ditto -c -k --keepParent "$APP_DIR" "$WORK/$APP_NAME.zip"
notarize "$WORK/$APP_NAME.zip"
xcrun stapler staple "$APP_DIR"

bash Scripts/make-dmg.sh
notarize "$DMG"
xcrun stapler staple "$DMG"

echo "==> Verification"
codesign --verify --strict --verbose=1 "$APP_DIR"
spctl --assess --type execute --verbose "$APP_DIR"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
xcrun stapler validate "$APP_DIR"
xcrun stapler validate "$DMG"

echo ""
read -r -p "Publish $TAG ($(git rev-parse --short HEAD)) to GitHub Releases? [y/N] " answer
[ "$answer" = "y" ] || [ "$answer" = "Y" ] || { echo "Cancelled; artifact retained at $DMG"; exit 0; }

git tag -a "$TAG" -m "$APP_NAME $VERSION"
git push origin "$TAG"
gh release create "$TAG" "$DMG" --title "$APP_NAME $VERSION" --generate-notes --verify-tag
echo "==> Done: $(gh release view "$TAG" --json url -q .url)"
