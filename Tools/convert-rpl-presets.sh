#!/bin/bash
# Turns your presets as earlier MasterChain versions saved them (one .rpl per plugin in
# MasterChain's jsfx_presets folder) into REAPER's preset files (presets/js-<plugin>.ini), which
# MasterChain and REAPER use now. Into REAPER's presets folder if REAPER is installed, else
# MasterChain's. Other files or folders can be given; --delete removes the .rpl files once
# written, --to <folder> chooses the target.
#
#   Tools/convert-rpl-presets.sh
#   Tools/convert-rpl-presets.sh --delete --to ~/somewhere ~/old/presets
set -euo pipefail
cd "$(dirname "$0")/.."

options=()
paths=()
while [ $# -gt 0 ]; do
    case "$1" in
        --to|--effects) options+=("$1" "$2"); shift 2 ;;
        --*) options+=("$1"); shift ;;
        *) paths+=("$1"); shift ;;
    esac
done
target=""
for reaper in "$HOME/Library/Application Support/REAPER" "${XDG_CONFIG_HOME:-$HOME/.config}/REAPER"; do
    [ -d "$reaper" ] && target="$reaper/presets" && break
done
if [ ${#paths[@]} -eq 0 ]; then
    for folder in "$HOME/Library/Application Support/MasterChain/jsfx_presets" \
                  "${XDG_DATA_HOME:-$HOME/.local/share}/masterchain/jsfx_presets"; do
        if [ -d "$folder" ]; then
            paths+=("$folder")
            # without REAPER: MasterChain's own presets folder next to it
            [ -z "$target" ] && target="$(dirname "$folder")/presets"
        fi
    done
fi
if [ ${#paths[@]} -eq 0 ]; then
    echo "No presets of an earlier version found; give the files or folders to convert." >&2
    exit 1
fi
case " ${options[*]-} " in
    *" --to "*) ;;
    *) [ -n "$target" ] && options+=(--to "$target") ;;
esac
cargo run --quiet --release -p masterchain-core --bin rpl-to-reaper-presets -- ${options[@]+"${options[@]}"} "${paths[@]}"
