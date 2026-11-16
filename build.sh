#!/bin/zsh
# Builds a release binary and wraps it in build/ATPresets.app
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/ATPresets.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ATPresets "$APP/Contents/MacOS/ATPresets"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :ATBuildDate string $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$APP/Contents/Info.plist"   # shown in the window title
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $PWD/$APP"
