#!/usr/bin/env bash
# Builds the disk image: Strata.app, a shortcut to /Applications, and the
# background from Packaging/Background.swift.
#
#   Packaging/make-dmg.sh     build/Strata-<version>.dmg
#
# Finder holds the window layout, so the first run may ask for permission to
# control Finder. Without it the image still works, but the icons sit unplaced.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)"
VOLUME="Strata"
DMG="$ROOT/build/Strata-$VERSION.dmg"
RW="$ROOT/build/Strata-rw.dmg"
STAGE="$ROOT/build/dmg-stage"
BACKGROUND="$ROOT/build/dmg-background@2x.png"

"$ROOT/build.sh"

echo "▸ Drawing the background"
swiftc -O Packaging/Background.swift -o "$ROOT/build/strata-bg"
"$ROOT/build/strata-bg" "$BACKGROUND"
sips -z 400 600 "$BACKGROUND" --out "$ROOT/build/dmg-background.png" >/dev/null
tiffutil -cathidpicheck "$ROOT/build/dmg-background.png" "$BACKGROUND" \
    -out "$ROOT/build/dmg-background.tiff" >/dev/null

echo "▸ Staging"
rm -rf "$STAGE" "$RW" "$DMG"
mkdir -p "$STAGE/.background"
cp -R "$ROOT/build/Strata.app" "$STAGE/Strata.app"
cp "$ROOT/build/dmg-background.tiff" "$STAGE/.background/background.tiff"
ln -s /Applications "$STAGE/Applications"

# A leftover mount from an earlier run would take the name, and Finder would
# then look for a disk that is not there.
for old in /Volumes/"$VOLUME"*; do
    [[ -d "$old" ]] && hdiutil detach "$old" -force >/dev/null 2>&1 || true
done

echo "▸ Creating the image"
hdiutil create -volname "$VOLUME" -srcfolder "$STAGE" -fs HFS+ -format UDRW \
    -ov "$RW" >/dev/null
MOUNTED="$(hdiutil attach "$RW" -readwrite -noverify -noautoopen \
    | awk '/\/Volumes\// {print $NF; exit}')"
if [[ -z "$MOUNTED" ]]; then
    echo "  Could not mount the image" >&2
    exit 1
fi
VOLUME_NAME="$(basename "$MOUNTED")"
sleep 2

echo "▸ Placing the icons"
osascript <<APPLESCRIPT || echo "  Finder did not set the layout"
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {400, 160, 1000, 560}
        set options to the icon view options of container window
        set arrangement of options to not arranged
        set icon size of options to 96
        set text size of options to 12
        set background picture of options to file ".background:background.tiff"
        set position of item "Strata.app" of container window to {160, 210}
        set position of item "Applications" of container window to {440, 210}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT

sleep 1
sync
hdiutil detach "$MOUNTED" -force >/dev/null

# Wait for the mount to go away before the image is read again.
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [[ -d "$MOUNTED" ]] || break
    sleep 1
done

echo "▸ Compressing"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -rf "$RW" "$STAGE"

echo "▸ Built $DMG ($(du -h "$DMG" | cut -f1))"
