#!/usr/bin/env bash
# Builds MasterChain.app into build/ (requires Xcode or the Command Line Tools, macOS 14.2+).
set -euo pipefail
cd "$(dirname "$0")"

# The JSFX host (ysfx) is a git submodule (not in the minimal version); fetch it (and its
# dr_libs submodule) if missing. Only the parts needed for building are fetched.
if [ -f .gitmodules ] && { [ ! -f ThirdParty/ysfx/include/ysfx.h ] || [ ! -f ThirdParty/ysfx/thirdparty/dr_libs/dr_wav.h ]; }; then
    echo "Fetching submodules…"
    git submodule update --init ThirdParty/ysfx
    git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs
fi

# The Rust foundation (build/MasterChainRust.xcframework), which the app links.
./build-rust.sh
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MasterChain"

APP="build/MasterChain.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MasterChain"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Which commit and branch this build is from (shown in "About").
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || true)"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
/usr/libexec/PlistBuddy -c "Add :MasterChainCommit string $COMMIT" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :MasterChainBranch string $BRANCH" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp -R Resources/*.lproj "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
# Command-line tool (install.sh links it to /usr/local/bin/masterchain).
cp Tools/masterchain "$APP/Contents/Resources/masterchain"
chmod +x "$APP/Contents/Resources/masterchain"

# App icon: Resources/AppIcon.svg (or AppIcon.png, ideally 1024×1024) becomes AppIcon.icns.
ICON_SRC=""
[ -f Resources/AppIcon.svg ] && ICON_SRC=Resources/AppIcon.svg
[ -z "$ICON_SRC" ] && [ -f Resources/AppIcon.png ] && ICON_SRC=Resources/AppIcon.png
if [ -n "$ICON_SRC" ]; then
    WORK="$(mktemp -d)"
    if [ "${ICON_SRC##*.}" = "svg" ]; then
        # Quick Look renders SVG files (macOS has no other SVG converter built in).
        qlmanage -t -s 1024 -o "$WORK" "$ICON_SRC" >/dev/null 2>&1
        BASE="$WORK/$(basename "$ICON_SRC").png"
    else
        BASE="$ICON_SRC"
    fi
    if [ -f "$BASE" ]; then
        ICONSET="$WORK/AppIcon.iconset"
        mkdir -p "$ICONSET"
        for size in 16 32 128 256 512; do
            sips -z $size $size "$BASE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
            sips -z $((size * 2)) $((size * 2)) "$BASE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
        done
        iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
        /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$APP/Contents/Info.plist"
    else
        echo "Warning: could not render $ICON_SRC; building without an icon."
    fi
    rm -rf "$WORK"
fi

# Licenses of bundled third-party code (versions with JSFX).
if [ -d ThirdParty/ysfx ]; then
    LICENSES="$APP/Contents/Resources/ThirdPartyLicenses"
    mkdir -p "$LICENSES"
    cp ThirdParty/ysfx/LICENSE "$LICENSES/ysfx-LICENSE.txt"
    cp ThirdParty/ysfx/thirdparty/WDL/LICENSE.txt "$LICENSES/WDL-EEL2-LICENSE.txt"
    cp ThirdParty/ysfx/thirdparty/dr_libs/LICENSE "$LICENSES/dr_libs-LICENSE.txt"
    cp ThirdParty/ysfx/thirdparty/stb/LICENSE "$LICENSES/stb-LICENSE.txt"
fi

# Ad-hoc signature so macOS can attach the "System Audio Recording" permission to the app.
codesign --force --sign - "$APP"

echo "Done: $APP"
echo "Install with ./install.sh (or copy it to /Applications yourself)."
