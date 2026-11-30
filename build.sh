#!/bin/bash
# Builds "WiiM Volume.app" into ./build.
#   ./build.sh            build only
#   ./build.sh install    build, copy to ~/Applications and (re)launch
#   ./build.sh release    build an ad-hoc signed zip in ./dist for GitHub Releases
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"
APP="build/WiiM Volume.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/WiiMVolume"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/WiiMVolume"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Local builds: sign with your own certificate if you have one, so macOS keeps
# the Accessibility permission across rebuilds. Otherwise sign ad hoc (the
# permission then has to be switched off and on again after each rebuild).
# Release builds are always signed ad hoc: a personal development certificate
# would not be accepted on other Macs, and it embeds your name in the app.
if [[ "$MODE" == "release" ]]; then
    IDENTITY=""
else
    IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
fi
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Built $APP ($VERSION, signed with: ${IDENTITY:-ad hoc})"

case "$MODE" in
    install)
        DEST="$HOME/Applications/WiiM Volume.app"
        pkill -x WiiMVolume 2>/dev/null || true
        mkdir -p "$HOME/Applications"
        rm -rf "$DEST"
        cp -R "$APP" "$DEST"
        open "$DEST"
        echo "Installed and launched $DEST"
        ;;
    release)
        mkdir -p dist
        ZIP="dist/WiiM-Volume-$VERSION.zip"
        rm -f "$ZIP"
        ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
        echo "Release zip: $ZIP"
        ;;
esac
