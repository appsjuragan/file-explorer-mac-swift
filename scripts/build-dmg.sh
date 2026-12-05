#!/bin/sh
# Build the installer disk image: "File Explorer.app" next to an Applications shortcut,
# so installing is "open the image, drag the app across".
#
#   scripts/build-dmg.sh                       builds the app first, then the image
#   SKIP_APP_BUILD=1 scripts/build-dmg.sh      reuses dist/File Explorer.app
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARIZE=1 scripts/build-dmg.sh
#                                              signs and notarizes the image as well
#
# Uses only tools that ship with macOS (hdiutil, ditto, codesign, notarytool).
# Secrets are read from the environment / .env.signing and are never printed.
set -eu
cd "$(dirname "$0")/.."

APP_NAME="File Explorer"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
OUT="dist"
APP="$OUT/$APP_NAME.app"
DMG="$OUT/File-Explorer-$VERSION.dmg"

if [ -f .env.signing ]; then
  set -a; . ./.env.signing; set +a
fi

if [ "${SKIP_APP_BUILD:-0}" != "1" ] || [ ! -d "$APP" ]; then
  scripts/build-app.sh
fi
[ -d "$APP" ] || { echo "missing $APP" >&2; exit 1; }

echo "==> Assembling disk image"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -imagekey zlib-level=9 -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

IDENTITY="${SIGN_IDENTITY:--}"
if [ "$IDENTITY" != "-" ]; then
  echo "==> Signing disk image"
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  if [ "${NOTARIZE:-0}" = "1" ]; then
    echo "==> Notarizing disk image"
    xcrun notarytool submit "$DMG" --key "$APPLE_API_KEY" --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER" --wait
    xcrun stapler staple "$DMG"
  fi
fi

echo "==> Done: $DMG"
