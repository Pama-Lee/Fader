#!/bin/bash
# Build Fader.app (release), sign it, and optionally install it.
#   scripts/build-app.sh            → dist/Fader.app
#   scripts/build-app.sh --install  → also copy to /Applications and (re)start it.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.1.0"
BUILD="$(date +%Y%m%d%H%M)"
APP="dist/Fader.app"

if [[ ! -f Resources/AppIcon.icns ]]; then
  echo "→ rendering icon"
  tmp="$(mktemp -d)"
  swift scripts/make-icon.swift "$tmp/icon.png"
  mkdir -p "$tmp/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$tmp/icon.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$tmp/icon.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$tmp/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$tmp"
fi

echo "→ swift build (release)"
swift build -c release
BIN="$(swift build -c release --show-bin-path)"

echo "→ assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Fader" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# A stable identity keeps the "System Audio Recording" grant across rebuilds.
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')"
IDENTITY="${IDENTITY:--}"
echo "→ signing (${IDENTITY:0:30}…)"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

if [[ "${1:-}" == "--install" ]]; then
  DEST="/Applications"
  [[ -w "$DEST" ]] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  if pgrep -xq Fader; then
    echo "→ quitting running Fader (its taps go away, apps play at full volume until it restarts)"
    osascript -e 'tell application id "dev.fader.app" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do pgrep -xq Fader || break; sleep 0.25; done
    pkill -x Fader 2>/dev/null || true
  fi
  rm -rf "$DEST/Fader.app"
  cp -R "$APP" "$DEST/"
  echo "→ installed $DEST/Fader.app"
  open "$DEST/Fader.app"
fi
echo "✓ done"
