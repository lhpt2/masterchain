#!/usr/bin/env bash
# Builds MasterChain.app into build/ (requires Xcode or the Command Line Tools, macOS 14.2+).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MasterChain"

APP="build/MasterChain.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MasterChain"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

# Ad-hoc signature so macOS can attach the "System Audio Recording" permission to the app.
codesign --force --sign - "$APP"

echo "Done: $APP"
echo "Optionally install with:  cp -R \"$APP\" /Applications/"
