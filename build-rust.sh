#!/usr/bin/env bash
# Builds MasterChain's Rust foundation (crate masterchain-ffi) as build/MasterChainRust.xcframework,
# which Package.swift links. Run before `swift build` (build-app.sh does).
# Requires Rust (https://rustup.rs). By default for this Mac's architecture; UNIVERSAL=1 builds
# for Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v cargo >/dev/null; then
    echo "Rust is missing: install it from https://rustup.rs (then run this again)." >&2
    exit 1
fi

# The same minimum macOS as the app (Package.swift), so the linker doesn't warn.
export MACOSX_DEPLOYMENT_TARGET=14.2

if [ "${UNIVERSAL:-0}" = 1 ]; then
    TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
elif [ "$(uname -m)" = arm64 ]; then
    TARGETS=(aarch64-apple-darwin)
else
    TARGETS=(x86_64-apple-darwin)
fi

LIBS=()
for target in "${TARGETS[@]}"; do
    rustup target add "$target" >/dev/null 2>&1 || true
    cargo build -p masterchain-ffi --release --target "$target"
    LIBS+=("target/$target/release/libmasterchain.a")
done

OUT=build/rust
rm -rf "$OUT" build/MasterChainRust.xcframework
mkdir -p "$OUT/include"
lipo -create "${LIBS[@]}" -output "$OUT/libmasterchain.a"
cp ffi/include/masterchain.h "$OUT/include/"
cat > "$OUT/include/module.modulemap" <<'MAP'
module MasterChainRust {
    header "masterchain.h"
    export *
}
MAP
xcodebuild -create-xcframework -library "$OUT/libmasterchain.a" -headers "$OUT/include" \
    -output build/MasterChainRust.xcframework >/dev/null
echo "Built build/MasterChainRust.xcframework (${TARGETS[*]})"
