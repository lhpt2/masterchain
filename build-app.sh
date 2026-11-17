#!/usr/bin/env bash
# Builds MultiStereo.app into build/ (requires Xcode or the Command Line Tools, macOS 14.2+).
set -euo pipefail
cd "$(dirname "$0")"

# The JSFX host (ysfx) is a git submodule; fetch it (and its dr_libs submodule) if missing.
# Only the parts needed for building are fetched, not ysfx's plugin dependencies.
if [ ! -f ThirdParty/ysfx/include/ysfx.h ] || [ ! -f ThirdParty/ysfx/thirdparty/dr_libs/dr_wav.h ]; then
    echo "Fetching submodules…"
    git submodule update --init ThirdParty/ysfx
    git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MultiStereo"

APP="build/MultiStereo.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MultiStereo"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

# Licenses of bundled third-party code.
LICENSES="$APP/Contents/Resources/ThirdPartyLicenses"
mkdir -p "$LICENSES"
cp ThirdParty/ysfx/LICENSE "$LICENSES/ysfx-LICENSE.txt"
cp ThirdParty/ysfx/thirdparty/WDL/LICENSE.txt "$LICENSES/WDL-EEL2-LICENSE.txt"
cp ThirdParty/ysfx/thirdparty/dr_libs/LICENSE "$LICENSES/dr_libs-LICENSE.txt"
cp ThirdParty/ysfx/thirdparty/stb/LICENSE "$LICENSES/stb-LICENSE.txt"

# Ad-hoc signature so macOS can attach the "System Audio Recording" permission to the app.
codesign --force --sign - "$APP"

echo "Done: $APP"
echo "Optionally install with:  cp -R \"$APP\" /Applications/"
