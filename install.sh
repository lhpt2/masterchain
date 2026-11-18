#!/usr/bin/env bash
# Builds and installs MasterChain.
#
# In a checkout:   ./install.sh            (installs the checked-out version)
# Without one:     curl -fsSL https://raw.githubusercontent.com/lhpt2/masterchain/main/install.sh | bash
#                  … | bash -s -- --variant graphics
#
# Options:
#   --variant basic|graphics|minimal  which version to download when not run in a checkout:
#                                     basic = JSFX plugins without their graphics (branch main, default),
#                                     graphics = JSFX plugins with graphics (jsfx-graphics),
#                                     minimal = only the built-in 10-band EQ (minimal)
#   --user                            install to ~/Applications instead of /Applications
#   --no-open                         don't start MasterChain afterwards
#   -h, --help                        show this help
set -euo pipefail

REPO_URL="https://github.com/lhpt2/masterchain.git"
APP_NAME="MasterChain"
BUNDLE_ID="de.masterchain.app"

variant="basic"
dest_dir="/Applications"
open_after=1

usage() {
    cat <<'HELP'
Builds and installs MasterChain.

  ./install.sh [options]          in a checkout: installs the checked-out version
  curl -fsSL https://raw.githubusercontent.com/lhpt2/masterchain/main/install.sh | bash -s -- [options]

Options:
  --variant basic|graphics|minimal  version to download when not run in a checkout
                                    (basic: JSFX without graphics, the default; graphics: JSFX
                                    with graphics; minimal: only the 10-band EQ)
  --user                            install to ~/Applications instead of /Applications
  --no-open                         don't start MasterChain afterwards
HELP
}

while [ $# -gt 0 ]; do
    case "$1" in
        --variant) variant="${2:-}"; shift 2 ;;
        --variant=*) variant="${1#*=}"; shift ;;
        --user) dest_dir="$HOME/Applications"; shift ;;
        --no-open) open_after=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)" >&2; exit 1 ;;
    esac
done

case "$variant" in
    basic|full) branch="main" ;;
    graphics) branch="jsfx-graphics" ;;
    minimal) branch="minimal" ;;
    *) echo "Unknown variant “$variant”: use basic, graphics or minimal." >&2; exit 1 ;;
esac

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# --- Requirements ---------------------------------------------------------------------------

[ "$(uname -s)" = "Darwin" ] || fail "MasterChain runs on macOS only."

macos="$(sw_vers -productVersion)"
major="${macos%%.*}"; rest="${macos#*.}"; minor="${rest%%.*}"
[ "$rest" = "$macos" ] && minor=0
if [ "$major" -lt 14 ] || { [ "$major" -eq 14 ] && [ "$minor" -lt 2 ]; }; then
    fail "MasterChain needs macOS 14.2 or later (this Mac has $macos)."
fi

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
    echo "Building MasterChain needs Apple's Command Line Tools (or Xcode)."
    echo "Opening the installer – run this script again when it has finished."
    xcode-select --install 2>/dev/null || true
    exit 1
fi
command -v git >/dev/null 2>&1 || fail "git is missing (it comes with the Command Line Tools)."

# --- Source ---------------------------------------------------------------------------------

script_dir=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [ -n "$script_dir" ] && [ -f "$script_dir/Package.swift" ] && [ -f "$script_dir/build-app.sh" ]; then
    src="$script_dir"
    current="$(git -C "$src" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")"
    step "Building the checked-out version ($current)"
else
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    step "Downloading MasterChain ($variant, branch $branch)"
    git clone --depth 1 --branch "$branch" "$REPO_URL" "$work/MasterChain"
    src="$work/MasterChain"
fi

# --- Build ----------------------------------------------------------------------------------

step "Building (this takes a few minutes the first time)"
(cd "$src" && ./build-app.sh)
built="$src/build/$APP_NAME.app"
[ -d "$built" ] || fail "The build didn't produce $built."

# --- Install --------------------------------------------------------------------------------

if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    step "Quitting the running MasterChain"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
        sleep 0.5
    done
    pkill -x "$APP_NAME" 2>/dev/null || true
fi

step "Installing to $dest_dir"
mkdir -p "$dest_dir" 2>/dev/null || true
target="$dest_dir/$APP_NAME.app"
if [ -w "$dest_dir" ]; then
    rm -rf "$target"
    cp -R "$built" "$target"
else
    echo "Administrator password needed to write to $dest_dir (or run with --user)."
    sudo rm -rf "$target"
    sudo cp -R "$built" "$target"
fi
# Built locally, so no quarantine flag is expected; remove one just in case.
xattr -dr com.apple.quarantine "$target" 2>/dev/null || true

# Command-line tool: /usr/local/bin/masterchain → the copy inside the app.
TOOL="$target/Contents/Resources/masterchain"
if [ -x "$TOOL" ]; then
    if [ -w /usr/local/bin ] 2>/dev/null; then
        ln -sf "$TOOL" /usr/local/bin/masterchain
    elif [ -d /usr/local/bin ] || sudo mkdir -p /usr/local/bin; then
        echo "Administrator password needed to install the command-line tool in /usr/local/bin."
        sudo ln -sf "$TOOL" /usr/local/bin/masterchain || echo "(Skipped: link $TOOL yourself if you want the command.)"
    fi
fi

echo
echo "MasterChain is installed: $target"
echo "Command line: masterchain scene <name> | chain <output> <name> | start | stop | list scenes"
echo "On the first start, macOS asks for permission to record system audio – allow it."
echo "(Volume keys additionally need Accessibility access, if you turn them on.)"

if [ "$open_after" -eq 1 ]; then
    open "$target"
fi
