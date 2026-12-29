#!/bin/zsh
# Builds a universal (Apple Silicon + Intel) ATPresets.app and packs it into dist/ATPresets-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
LABEL=$(/usr/libexec/PlistBuddy -c "Print ATReleaseLabel" Resources/Info.plist 2>/dev/null || true)   # e.g. BETA
swift build -c release --arch arm64 --arch x86_64
STAGE=$(mktemp -d)
APP="$STAGE/ATPresets.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ATPresets "$APP/Contents/MacOS/ATPresets"
strip -S -x "$APP/Contents/MacOS/ATPresets"   # no debug info: it holds folder paths of this Mac
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :ATBuildDate string $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$APP/Contents/Info.plist"   # shown in the window title
codesign --force --deep --sign - "$APP"
ln -s /Applications "$STAGE/Applications"
cp "Resources/READ ME FIRST.txt" "$STAGE/"
mkdir -p dist
DMG="dist/ATPresets-$VERSION${LABEL:+-$LABEL}.dmg"
rm -f "$DMG"
hdiutil create -volname "ATPresets $VERSION${LABEL:+ $LABEL}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Created $PWD/$DMG ($(du -h "$DMG" | cut -f1)) — archs: $(lipo -archs .build/release/ATPresets)"
