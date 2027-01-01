#!/bin/sh
set -e

REPO="IzsakiRobi/BooConnect-macOS"
APP_DIR="BooConnect.app"
PLIST="Packaging/Info.plist"
PUBLISH=0
NOTES_FILE=""
export SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"

usage() {
    cat <<EOF
Usage: ./release.sh [--publish] [--notes-file PATH]

Builds BooConnect.app, creates a portable zip on the Desktop, and prints its SHA256.

Options:
  --publish          Create a GitHub release and upload the zip asset.
  --notes-file PATH  Use PATH as the GitHub release notes body.
  -h, --help         Show this help.

Signs with the "Developer ID Application" certificate. Set SIGN_IDENTITY to use another one, or "-" for ad hoc.
Set NOTARY_PROFILE to a notarytool keychain profile to notarize and staple the app.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --publish)
            PUBLISH=1
            shift
            ;;
        --notes-file)
            NOTES_FILE="${2:-}"
            if [ -z "$NOTES_FILE" ]; then
                echo "Missing path after --notes-file" >&2
                exit 1
            fi
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
TAG="v$VERSION"
ZIP_PATH="$HOME/Desktop/BooConnect-macOS-$TAG.zip"

if [ "$PUBLISH" -eq 1 ]; then
    if [ -n "$(git status --porcelain)" ]; then
        echo "Working tree is dirty. Commit or stash changes before publishing." >&2
        exit 1
    fi

    if ! command -v gh >/dev/null 2>&1; then
        echo "GitHub CLI is required for --publish. Install it with: brew install gh" >&2
        exit 1
    fi

    gh auth status >/dev/null

    if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
        echo "Release $TAG already exists. Delete it or choose a new version." >&2
        exit 1
    fi
fi

./build.sh
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

if [ -e "$APP_DIR/Contents/Resources/vpnc-script" ]; then
    echo "A custom vpnc-script is inside $APP_DIR, it must not be released." >&2
    exit 1
fi

rm -f "$ZIP_PATH"
ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"

if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP_DIR"
    xcrun stapler validate "$APP_DIR"
    rm -f "$ZIP_PATH"
    ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"
fi

SHA256=$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')
SIZE=$(du -h "$ZIP_PATH" | awk '{print $1}')

echo "Built release asset:"
echo "  $ZIP_PATH"
echo "  Size: $SIZE"
echo "  SHA256: $SHA256"

if [ "$PUBLISH" -eq 0 ]; then
    echo
    echo "To publish:"
    echo "  ./release.sh --publish --notes-file RELEASE_NOTES.md"
    exit 0
fi

if [ -n "$NOTES_FILE" ]; then
    gh release create "$TAG" "$ZIP_PATH" \
        --repo "$REPO" \
        --target main \
        --title "BooConnect $VERSION" \
        --notes-file "$NOTES_FILE"
else
    gh release create "$TAG" "$ZIP_PATH" \
        --repo "$REPO" \
        --target main \
        --title "BooConnect $VERSION" \
        --notes "Release $VERSION"
fi
