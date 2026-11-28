#!/bin/bash
# Turns chain files of earlier MasterChain versions (.msfxchain) into REAPER FX chains
# (.RfxChain), the chain files MasterChain uses now. Without arguments: the chains in
# MasterChain's former chains folders (fx_chains, macOS and Linux) into its FXChains folder.
# Files or folders can be given (written next to them, or into --to <folder>). The old files stay
# unless --delete; existing .RfxChain files stay unless --force.
#
#   Tools/convert-msfxchains.sh
#   Tools/convert-msfxchains.sh --delete --to ~/somewhere ~/old/chains
set -euo pipefail
cd "$(dirname "$0")/.."

run() { cargo run --quiet --release -p masterchain-core --bin msfxchain-to-rfxchain -- "$@"; }

if [ $# -gt 0 ] && [[ " $* " =~ \ [^-] ]]; then
    run "$@"
    exit
fi
found=0
for base in "$HOME/Library/Application Support/MasterChain" "${XDG_DATA_HOME:-$HOME/.local/share}/masterchain"; do
    for former in "fx_chains" "fx chains" "FX Chains"; do
        if [ -d "$base/$former" ] && [ "$former" != "FXChains" ]; then
            found=1
            run "$@" --to "$base/FXChains" "$base/$former"
        fi
    done
done
if [ $found -eq 0 ]; then
    echo "No chains of an earlier version found; give the files or folders to convert." >&2
    exit 1
fi
