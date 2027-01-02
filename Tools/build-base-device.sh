#!/bin/bash
# Builds and installs a BlackHole of its own to make MasterChain's devices on: a virtual
# multichannel device nothing else plays to (what plays to it counts as playing to
# "MasterChain System"). Choose it afterwards under Settings → Audio → Made on.
#
#   Tools/build-base-device.sh [--name MasterChainBase] [--channels 16] [--no-install]
#   Tools/build-base-device.sh --uninstall [--name MasterChainBase]
#
# Needs Xcode or the Command Line Tools (xcodebuild) and git; installing asks for the admin
# password (sudo) and restarts Core Audio (the sound stops for a moment).
set -euo pipefail

name="MasterChainBase"
channels=16
install=1
uninstall=0
while [ $# -gt 0 ]; do
    case "$1" in
        --name) name="$2"; shift 2 ;;
        --channels) channels="$2"; shift 2 ;;
        --no-install) install=0; shift ;;
        --uninstall) uninstall=1; shift ;;
        -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

case "$name" in *[!A-Za-z0-9]*|"") echo "The name may have letters and digits only." >&2; exit 1 ;; esac
case "$channels" in *[!0-9]*|"") echo "Channels: a number." >&2; exit 1 ;; esac

hal="/Library/Audio/Plug-Ins/HAL"
driver="$name.driver"

if [ "$uninstall" = 1 ]; then
    [ -d "$hal/$driver" ] || { echo "$hal/$driver isn't installed."; exit 0; }
    sudo rm -rf "${hal:?}/$driver"
    sudo killall -9 coreaudiod || true
    echo "Removed $driver."
    exit 0
fi

command -v xcodebuild >/dev/null || { echo "xcodebuild is missing: install Xcode or run xcode-select --install." >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
echo "Fetching BlackHole…"
git clone -q --depth 1 https://github.com/ExistentialAudio/BlackHole.git "$work/BlackHole"

bundle="local.masterchain.$(echo "$name" | tr '[:upper:]' '[:lower:]')"
echo "Building $name ($channels channels, $bundle)…"
(
    cd "$work/BlackHole"
    # Not signed by the build (BlackHole's project names its own team): ad hoc afterwards.
    xcodebuild -quiet -project BlackHole.xcodeproj -configuration Release -target BlackHole \
        CONFIGURATION_BUILD_DIR=build CODE_SIGNING_ALLOWED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" \
        PRODUCT_BUNDLE_IDENTIFIER="$bundle" \
        GCC_PREPROCESSOR_DEFINITIONS="\$GCC_PREPROCESSOR_DEFINITIONS kNumber_Of_Channels=$channels kPlugIn_BundleID=\\\"$bundle\\\" kDriver_Name=\\\"$name\\\""
    mv build/BlackHole.driver "build/$driver"
    codesign --force --deep --sign - "build/$driver"
)

if [ "$install" = 0 ]; then
    mkdir -p build
    rm -rf "build/$driver"
    cp -R "$work/BlackHole/build/$driver" "build/$driver"
    echo "Built: build/$driver (not installed)."
    exit 0
fi

echo "Installing into $hal (admin password)…"
sudo rm -rf "${hal:?}/$driver"
sudo cp -R "$work/BlackHole/build/$driver" "$hal/"
sudo killall -9 coreaudiod || true
echo "Installed: “$name ${channels}ch”. Choose it in MasterChain under Settings → Audio → Made on."
