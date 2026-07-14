#!/bin/bash

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-1.1.0}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Developer ID Application: Ryan Vogel (9G68SMNHEU)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
DERIVED_DATA="$ROOT/.build/release"
NOTARY_DIR="$ROOT/.build/notarization"
DIST_DIR="$ROOT/dist"
STAGING_DIR="$ROOT/.build/dmg-staging"
APP="$DERIVED_DATA/Build/Products/Release/Gifme.app"
ZIP="$NOTARY_DIR/Gifme-$VERSION.zip"
DMG="$DIST_DIR/Gifme-$VERSION.dmg"

rm -rf "$DERIVED_DATA" "$NOTARY_DIR" "$STAGING_DIR"
rm -f "$DMG" "$DMG.sha256"
mkdir -p "$NOTARY_DIR" "$DIST_DIR" "$STAGING_DIR"

echo "Building universal release..."
xcodebuild \
    -quiet \
    -project "$ROOT/Gifme.xcodeproj" \
    -scheme Gifme \
    -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO \
    MARKETING_VERSION="$VERSION" \
    build

echo "Signing app with Developer ID..."
codesign \
    --force \
    --options runtime \
    --timestamp \
    --sign "$SIGNING_IDENTITY" \
    --entitlements "$ROOT/Gifme/Resources/Gifme.entitlements" \
    "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

if [[ -n "$NOTARY_PROFILE" ]]; then
    echo "Notarizing app..."
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
fi

echo "Creating DMG..."
ditto "$APP" "$STAGING_DIR/Gifme.app"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create \
    -volname Gifme \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG"

echo "Signing DMG with Developer ID..."
codesign \
    --force \
    --timestamp \
    --sign "$SIGNING_IDENTITY" \
    "$DMG"
codesign --verify --strict --verbose=2 "$DMG"
hdiutil verify "$DMG"

if [[ -n "$NOTARY_PROFILE" ]]; then
    echo "Notarizing DMG..."
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

DMG_NAME="$(basename "$DMG")"
(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"
)

echo "Created: $DMG"
cat "$DMG.sha256"
