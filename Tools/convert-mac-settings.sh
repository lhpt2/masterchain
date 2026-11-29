#!/bin/bash
# macOS: settings.cson used the app's internal keys in one flat list; now it is grouped by
# subject with readable names (version: 2), and MasterChain leaves a file of the earlier format
# alone until it is converted. This converts settings.cson and the scenes' settings (in
# ~/Library/Application Support/MasterChain, or the folder given), keeping copies of the old
# files in backup-settings-v1. Quit MasterChain first.
#
#   Tools/convert-mac-settings.sh
set -euo pipefail
cd "$(dirname "$0")/.."
cargo run --quiet --release -p masterchain-core --bin convert-mac-settings -- "$@"
