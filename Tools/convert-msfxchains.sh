#!/bin/bash
# Turns chain files of earlier MasterChain versions (.msfxchain) into REAPER FX chains
# (.RfxChain), the chain files MasterChain uses now – in MasterChain's chains folders (macOS and
# Linux) or the files and folders given. The old files stay unless --delete is given; existing
# .RfxChain files stay unless --force.
#
#   Tools/convert-msfxchains.sh                  # MasterChain's chains folders
#   Tools/convert-msfxchains.sh --delete ~/x/    # a folder, removing the old files
set -euo pipefail
cd "$(dirname "$0")/.."

options=()
paths=()
for arg in "$@"; do
    case "$arg" in
        --*) options+=("$arg") ;;
        *) paths+=("$arg") ;;
    esac
done
if [ ${#paths[@]} -eq 0 ]; then
    for folder in "$HOME/Library/Application Support/MasterChain/fx_chains" \
                  "${XDG_DATA_HOME:-$HOME/.local/share}/masterchain/fx_chains"; do
        [ -d "$folder" ] && paths+=("$folder")
    done
fi
if [ ${#paths[@]} -eq 0 ]; then
    echo "No chains folder found; give the files or folders to convert." >&2
    exit 1
fi
cargo run --quiet --release -p masterchain-core --bin msfxchain-to-rfxchain -- ${options[@]+"${options[@]}"} "${paths[@]}"
