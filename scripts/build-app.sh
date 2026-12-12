#!/bin/bash
# Builds build/Drop.app (menu bar app + bundled `drop` CLI).
# Usage: scripts/build-app.sh [--install]   (--install copies it to /Applications)
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product DropApp
swift build -c release --product drop
BIN="$(swift build -c release --show-bin-path)"

APP="build/Drop.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp "$BIN/DropApp" "$APP/Contents/MacOS/Drop"
cp "$BIN/drop" "$APP/Contents/Resources/bin/drop"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Icon
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
swift scripts/make-icon.swift build/icon-1024.png
for size in 16 32 128 256 512; do
  sips -z $size $size build/icon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) build/icon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature so macOS will launch it locally.
codesign --force --deep --sign - "$APP" >/dev/null

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/Drop.app
  cp -R "$APP" /Applications/
  /System/Library/CoreServices/pbs -update || true
  echo "Installed /Applications/Drop.app"
else
  echo "Built $APP"
fi
