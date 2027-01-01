#!/bin/sh
set -e

APP_DIR="BooConnect.app"
VOLUME_NAME="BooConnect"
VOLUME_PATH="/Volumes/$VOLUME_NAME"
BACKGROUND="Packaging/DmgBackground.tiff"
DMG_PATH="${1:-BooConnect.dmg}"

if [ ! -d "$APP_DIR" ]; then
    echo "$APP_DIR is missing, run ./build.sh first." >&2
    exit 1
fi

if [ -e "$VOLUME_PATH" ]; then
    echo "$VOLUME_PATH is already mounted, eject it first." >&2
    exit 1
fi

WORK_DIR="$(mktemp -d)"
STAGE_DIR="$WORK_DIR/stage"
TEMP_DMG="$WORK_DIR/temp.dmg"
MOUNTED=0

cleanup() {
    if [ "$MOUNTED" -eq 1 ]; then
        hdiutil detach "$VOLUME_PATH" -force >/dev/null 2>&1 || true
    fi
    rm -rf "${WORK_DIR:?}"
}
trap cleanup EXIT

# ----- Content -----
mkdir -p "$STAGE_DIR/.background"
ditto "$APP_DIR" "$STAGE_DIR/$APP_DIR"
ln -s /Applications "$STAGE_DIR/Applications"
cp "$BACKGROUND" "$STAGE_DIR/.background/background.tiff"

hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGE_DIR" -fs HFS+ -format UDRW "$TEMP_DMG" >/dev/null
hdiutil attach "$TEMP_DMG" -readwrite -noverify -noautoopen >/dev/null
MOUNTED=1

# ----- Window Layout -----
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {300, 200, 900, 628}
        set viewOptions to icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.tiff"
        set position of item "$APP_DIR" of container window to {160, 170}
        set position of item "Applications" of container window to {440, 170}
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT

# ----- Final Image -----
cp Resources/AppIcon.icns "$VOLUME_PATH/.VolumeIcon.icns"
xcrun SetFile -a C "$VOLUME_PATH"
rm -rf "$VOLUME_PATH/.fseventsd"
sync
hdiutil detach "$VOLUME_PATH" >/dev/null
MOUNTED=0
rm -f "$DMG_PATH"
hdiutil convert "$TEMP_DMG" -format ULMO -o "$DMG_PATH" >/dev/null

echo "Built $DMG_PATH"
