#!/bin/bash
# macOS: converts MasterChain's settings of earlier versions (one settings.cson, flat or grouped)
# to version 3: settings.cson (how MasterChain behaves), current.cson (what plays: routing,
# outputs, chains, mixes) and ui-state.cson (windows, tabs), with chains readable and plugins'
# opaque states as files in plugin-states – the scenes too. In ~/Library/Application Support/
# MasterChain, or the folder given; copies of the old files are kept in backup-settings.
# Quit MasterChain first.
#
#   Tools/convert-mac-settings.sh
set -euo pipefail
cd "$(dirname "$0")/.."
cargo run --quiet --release -p masterchain-core --bin convert-mac-settings -- "$@"
