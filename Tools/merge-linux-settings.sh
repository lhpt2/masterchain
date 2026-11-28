#!/bin/bash
# Linux: earlier versions kept the settings (settings.cson) and the current setup (current.cson)
# apart; now the whole state is one file, settings.cson – a scene with the settings under
# allSettings, as on the Mac. This merges the two (in ~/.config/masterchain, or the folder given);
# --delete removes current.cson once merged.
#
#   Tools/merge-linux-settings.sh
set -euo pipefail
cd "$(dirname "$0")/.."
cargo run --quiet --release -p masterchain-core --bin merge-linux-settings -- "$@"
