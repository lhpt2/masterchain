#!/usr/bin/env bash
# Builds MultiStereo.app into build/ (requires Xcode or the Command Line Tools, macOS 14.2+).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MultiStereo"

APP="build/MultiStereo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MultiStereo"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

# Ad-hoc signature so macOS can attach the "System Audio Recording" permission to the app.
codesign --force --sign - "$APP"

echo "Done: $APP"
echo "Optionally install with:  cp -R \"$APP\" /Applications/"
