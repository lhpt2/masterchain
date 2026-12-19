#!/usr/bin/env bash
# Builds and installs MasterChain for Linux from this checkout (or downloads it first).
#
#   ./install-linux.sh                 in a checkout of the linux branch
#   curl -fsSL https://raw.githubusercontent.com/lhpt2/masterchain/linux/install-linux.sh | bash
#
# Options:
#   (default: the program in /usr/bin, menu entry and icon under /usr/share; asks for sudo)
#   --user        for this user only instead: ~/.local/bin and ~/.local/share, no sudo
#   --deps        install the system libraries first (apt, dnf or pacman; asks for sudo)
#   --service     start the background service with the session (systemd user unit)
#   --uninstall   remove what this script installed
#   -h, --help    show this help
set -euo pipefail

REPO_URL="https://github.com/lhpt2/masterchain.git"
BRANCH="linux"
UNITS="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

user=0 deps=0 service=0 uninstall=0
for arg in "$@"; do
    case "$arg" in
        --user) user=1 ;;
        --deps) deps=1 ;;
        --service) service=1 ;;
        --uninstall) uninstall=1 ;;
        -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (see --help)" >&2; exit 1 ;;
    esac
done

if [ "$user" = 1 ]; then
    BIN="$HOME/.local/bin/masterchain"
    SHARE="${XDG_DATA_HOME:-$HOME/.local/share}"
    as_root() { "$@"; }
else
    BIN="/usr/bin/masterchain"
    SHARE="/usr/share"
    as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
fi
APPS="$SHARE/applications"
ICONS="$SHARE/icons/hicolor/scalable/apps"

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[31mError:\033[0m %s\n' "$*" >&2; exit 1; }

if [ "$uninstall" = 1 ]; then
    step "Removing MasterChain"
    systemctl --user disable --now masterchain 2>/dev/null || true
    "$BIN" quit 2>/dev/null || true
    rm -f "$UNITS/masterchain.service"
    as_root rm -f "$BIN" "$APPS/masterchain.desktop" "$ICONS/masterchain.svg"
    echo "Done. Settings stay in ~/.config/masterchain (delete them by hand if you like)."
    exit 0
fi

[ "$(uname -s)" = "Linux" ] || fail "This script is for Linux (on a Mac: install.sh on the other branches)."

if [ "$deps" = 1 ]; then
    step "Installing the system libraries"
    if command -v apt-get >/dev/null; then
        sudo apt-get install -y build-essential pkg-config git libjack-jackd2-dev libfreetype-dev libfontconfig-dev liblilv-dev libsuil-dev pipewire-jack pulseaudio-utils
    elif command -v dnf >/dev/null; then
        sudo dnf install -y gcc gcc-c++ pkgconf git pipewire-jack-audio-connection-kit-devel freetype-devel fontconfig-devel lilv-devel suil-devel pulseaudio-utils
    elif command -v pacman >/dev/null; then
        sudo pacman -S --needed base-devel pkgconf git pipewire-jack freetype2 fontconfig lilv suil libpulse
    else
        fail "No apt, dnf or pacman: install JACK, FreeType, Fontconfig, lilv and suil (with headers) yourself."
    fi
fi

if ! command -v cargo >/dev/null; then
    [ -x "$HOME/.cargo/bin/cargo" ] && export PATH="$HOME/.cargo/bin:$PATH" \
        || fail "Rust is missing: install it from https://rustup.rs, then run this again."
fi

# The source: this checkout, or a fresh one.
here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
if [ -n "$here" ] && [ -f "$here/app/Cargo.toml" ]; then
    src="$here"
else
    command -v git >/dev/null || fail "git is missing (or run with --deps)."
    src="$(mktemp -d)/masterchain"
    trap 'rm -rf "$(dirname "$src")"' EXIT
    step "Downloading MasterChain (branch $BRANCH)"
    git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$src"
fi

step "Fetching the JSFX host (ysfx)"
git -C "$src" submodule update --init ThirdParty/ysfx
git -C "$src"/ThirdParty/ysfx submodule update --init thirdparty/dr_libs

step "Building (release build, takes a few minutes)"
(cd "$src" && cargo build --locked --release -p masterchain)
built="$(cd "$src" && cargo metadata --format-version 1 --no-deps | sed -n 's/.*"target_directory":"\([^"]*\)".*/\1/p')/release/masterchain"

step "Installing to $BIN"
"$BIN" quit 2>/dev/null || true
as_root install -Dm755 "$built" "$BIN"

step "Menu entry (.desktop) and icon"
desktop="$(mktemp)"
sed "s|^Exec=masterchain|Exec=$BIN|" "$src/resources/masterchain.desktop" > "$desktop"
as_root install -Dm644 "$desktop" "$APPS/masterchain.desktop"
rm -f "$desktop"
as_root install -Dm644 "$src/resources/masterchain.svg" "$ICONS/masterchain.svg"
command -v update-desktop-database >/dev/null && as_root update-desktop-database "$APPS" 2>/dev/null || true
command -v gtk-update-icon-cache >/dev/null && as_root gtk-update-icon-cache -q "$SHARE/icons/hicolor" 2>/dev/null || true
command -v xdg-mime >/dev/null && xdg-mime default masterchain.desktop x-scheme-handler/masterchain 2>/dev/null || true

if [ "$service" = 1 ]; then
    step "Background service with the session"
    mkdir -p "$UNITS"
    sed "s|%h/.cargo/bin/masterchain|$BIN|g" "$src/masterchain.service" > "$UNITS/masterchain.service"
    systemctl --user daemon-reload
    systemctl --user enable --now masterchain
fi

step "Done"
echo "Start it from the menu or with: masterchain"
case ":$PATH:" in *":$(dirname "$BIN"):"*) ;; *) echo "Add $(dirname "$BIN") to your PATH to call it by name." ;; esac
