#!/usr/bin/env bash
# Build build/Stint.app and build/Stint.zip, for both Apple Silicon and Intel Macs.
#   ./build.sh            build and zip
#   ./build.sh --install  also copy to ~/Applications and start it
# Signed ad-hoc by default. With an Apple "Developer ID Application" certificate, set
# SIGN_IDENTITY to its name (and notarize the zip) to get rid of the first-launch warning.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Stint"

APP=build/Stint.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset
cp "$BIN" "$APP/Contents/MacOS/Stint"
strip -S -x "$APP/Contents/MacOS/Stint"   # debug info holds paths from the build machine
cp Resources/Info.plist "$APP/Contents/Info.plist"
swift scripts/icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
codesign --verify --strict "$APP"
ditto -c -k --norsrc --keepParent "$APP" build/Stint.zip
echo "built $APP and build/Stint.zip"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  pkill -x Stint 2>/dev/null || true
  sleep 0.5
  rm -rf "$HOME/Applications/Stint.app"
  cp -R "$APP" "$HOME/Applications/"
  open "$HOME/Applications/Stint.app"
fi
