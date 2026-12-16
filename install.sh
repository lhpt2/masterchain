#!/usr/bin/env bash
# Builds and installs MasterChain – without a checkout: downloads it, then runs `make install`
# (see Makefile and config.mk; in a checkout, `make install` does the same directly).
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
command -v make >/dev/null 2>&1 || fail "make is missing (it comes with the Command Line Tools)."
if ! command -v cargo >/dev/null 2>&1 && [ -x "$HOME/.cargo/bin/cargo" ]; then
    PATH="$HOME/.cargo/bin:$PATH"
fi
command -v cargo >/dev/null 2>&1 || fail "Rust is missing: install it from https://rustup.rs, then run this again."

# --- Source ---------------------------------------------------------------------------------

script_dir=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [ -n "$script_dir" ] && [ -f "$script_dir/Package.swift" ] && [ -f "$script_dir/Makefile" ]; then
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

step "Building and installing (this takes a few minutes the first time)"
# Branches from before the Makefile only have build-app.sh; newer ones do it all in make.
if [ -f "$src/Makefile" ]; then
    make -C "$src" install RELEASE=1 PREFIX="$dest_dir" OPEN="$open_after"
else
    options=()
    [ "$dest_dir" = "$HOME/Applications" ] && options+=(--user)
    [ "$open_after" = 0 ] && options+=(--no-open)
    bash "$src/install.sh" "${options[@]+"${options[@]}"}"
fi
