#!/bin/bash
# Builds build/Drop-<version>.dmg (drag-to-Applications installer).
# Usage: scripts/make-dmg.sh [version]     (or DROP_VERSION=1.2.3 scripts/make-dmg.sh)
# Version defaults to CFBundleShortVersionString from Resources/Info.plist.
set -euo pipefail
cd "$(dirname "$0")/.."

PLIST="Resources/Info.plist"
PB=/usr/libexec/PlistBuddy
PLIST_VERSION="$("$PB" -c 'Print :CFBundleShortVersionString' "$PLIST")"
VERSION="${1:-${DROP_VERSION:-$PLIST_VERSION}}"
VERSION="${VERSION#v}"

scripts/build-app.sh

APP="build/Drop.app"
STAGE="build/dmg-staging"
DMG="build/Drop-$VERSION.dmg"

# Stamp the requested version into the built app, then re-sign (ad-hoc).
if [[ "$VERSION" != "$PLIST_VERSION" ]]; then
  "$PB" -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi
codesign --force --deep --sign - "$APP" >/dev/null
codesign -v --deep --strict "$APP"
echo "codesign OK"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/READ ME FIRST.txt" <<'TXT'
Drop - how to install and open it
=====================================

1. Drag Drop.app onto the Applications folder in this window.

2. The first time you open it, macOS may say it "cannot be opened because
   the developer cannot be verified". That is normal: Drop is free,
   open-source software and is not notarized by Apple. Pick ONE of these:

   Option A (macOS 15 and later)
     Double-click Drop once and close the warning. Then open
     System Settings > Privacy & Security, scroll down, and click
     "Open Anyway" next to the Drop message. Confirm when asked.

   Option B (macOS 14)
     Open your Applications folder, right-click (or Control-click)
     Drop, choose Open, then click Open in the box that appears.

   Option C (Terminal, any version)
     Paste this line into Terminal, then open Drop normally:
       xattr -dr com.apple.quarantine /Applications/Drop.app

You only need to do this once. Drop then lives in your menu bar.
TXT

hdiutil create -volname "Drop" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "DMG: $DMG"
du -h "$DMG" | awk '{print "Size: " $1}'
