#!/bin/bash
# Signed and notarized release:
#   NOTARY_PROFILE=<profile> scripts/release.sh   → dist/Fader-<version>.dmg + dist/Fader.dmg
#
# Needs a "Developer ID Application" certificate and an `xcrun notarytool store-credentials`
# keychain profile. notarytool reads the profile from the keychain, so the screen must be
# unlocked. dist/Fader.dmg is the copy the README's "latest" download link points at.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to an xcrun notarytool keychain profile}"

VERSION="$(cat VERSION)"
APP="dist/Fader.app"
DMG="dist/Fader-$VERSION.dmg"

notarize() {
  local out id status
  out="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  id="$(plutil -extract id raw -o - - <<<"$out")"
  status="$(plutil -extract status raw -o - - <<<"$out")"
  echo "   $status ($id)"
  if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE"
    exit 1
  fi
}

SIGN_IDENTITY="Developer ID Application" scripts/build-app.sh
IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')"

echo "→ notarizing the app"
ditto -c -k --keepParent "$APP" dist/Fader-notarize.zip
notarize dist/Fader-notarize.zip
rm dist/Fader-notarize.zip
xcrun stapler staple -q "$APP"

echo "→ building $DMG"
stage="$(mktemp -d)"
cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Fader $VERSION" -srcfolder "$stage" -fs HFS+ -format UDZO "$DMG"
rm -rf "$stage"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "→ notarizing the disk image"
notarize "$DMG"
xcrun stapler staple -q "$DMG"

echo "→ Gatekeeper check"
spctl --assess --type exec -vv "$APP"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
cp "$DMG" dist/Fader.dmg
echo "✓ $DMG"
