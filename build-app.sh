#!/usr/bin/env bash
# Baut MultiStereo.app im Ordner build/ (benötigt Xcode oder die Command Line Tools, macOS 14.2+).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MultiStereo"

APP="build/MultiStereo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MultiStereo"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc-Signatur, damit macOS die Berechtigung "Systemaudio aufnehmen" der App zuordnen kann.
codesign --force --sign - "$APP"

echo "Fertig: $APP"
echo "Optional installieren:  cp -R \"$APP\" /Applications/"
