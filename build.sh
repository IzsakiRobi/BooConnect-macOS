#!/bin/sh
set -e

APP_DIR="BooConnect.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
ARCH="${ARCH:-$(uname -m)}"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
TARGET_TRIPLE="${TARGET_TRIPLE:-${ARCH}-apple-macosx${DEPLOYMENT_TARGET}}"

set_macos_minimum_version() {
    file_path="$1"

    if ! file "$file_path" | grep -q "Mach-O"; then
        return
    fi

    tmp_path="${file_path}.tmp"
    codesign --remove-signature "$file_path" 2>/dev/null || true
    xcrun vtool \
        -set-build-version macos "$DEPLOYMENT_TARGET" "$SDK_VERSION" \
        -replace \
        -output "$tmp_path" \
        "$file_path" >/dev/null
    mv "$tmp_path" "$file_path"
}

sign_macho_file() {
    file_path="$1"

    if ! file "$file_path" | grep -q "Mach-O"; then
        return
    fi

    codesign --force --sign - "$file_path" >/dev/null
}

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp Packaging/Info.plist "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $DEPLOYMENT_TARGET" "$CONTENTS_DIR/Info.plist"
cp Resources/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns"
cp Resources/Alert.caf "$RESOURCES_DIR/Alert.caf"
cp -R Resources/Assets "$RESOURCES_DIR/Assets"
cp -R Resources/bin "$RESOURCES_DIR/bin"
cp Resources/vpnc-script.example "$RESOURCES_DIR/vpnc-script.example"

MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" swiftc \
    -target "$TARGET_TRIPLE" \
    Source/main.swift \
    -o "$MACOS_DIR/BooConnect"
chmod +x "$MACOS_DIR/BooConnect"

set_macos_minimum_version "$MACOS_DIR/BooConnect"
sign_macho_file "$MACOS_DIR/BooConnect"
find "$RESOURCES_DIR/bin" -type f | while IFS= read -r file_path; do
    set_macos_minimum_version "$file_path"
    sign_macho_file "$file_path"
done
chmod +x "$RESOURCES_DIR/bin/openconnect"

xattr -cr "$APP_DIR"
/usr/bin/SetFile -a c "$APP_DIR" 2>/dev/null || true
xattr -d com.apple.FinderInfo "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
