#!/usr/bin/env bash
# Sets the Homebrew cask (packaging/homebrew/masterchain.rb) to a release: its version and the
# DMG's SHA-256 from build/dist/SHA256SUMS.txt (as `make dist` writes it).
# Usage: Tools/update-cask.sh [version]   (default: VERSION from config.mk; run from the
# repository root, after `make dist`). Then copy the file to Casks/ in lhpt2/homebrew-tap.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-$(awk -F'= *' '/^VERSION/ {print $2; exit}' config.mk)}"
sums=build/dist/SHA256SUMS.txt
[ -f "$sums" ] || { echo "no $sums: run make dist first" >&2; exit 1; }
sha=$(awk -v f="MasterChain-$version.dmg" '$2 == f {print $1}' "$sums")
[ -n "$sha" ] || { echo "MasterChain-$version.dmg is not in $sums" >&2; exit 1; }
cask=packaging/homebrew/masterchain.rb
sed -i '' -E "s/^  version \".*\"/  version \"$version\"/; s/^  sha256 \".*\"/  sha256 \"$sha\"/" "$cask" 2>/dev/null \
  || sed -i -E "s/^  version \".*\"/  version \"$version\"/; s/^  sha256 \".*\"/  sha256 \"$sha\"/" "$cask"
echo "cask: version $version, sha256 $sha"
