#!/usr/bin/env bash
# Builds the Rust foundation as build/MasterChainRust.xcframework – the same as `make rust`
# (see Makefile and config.mk). UNIVERSAL=1 for Apple silicon and Intel.
set -euo pipefail
exec make -C "$(dirname "$0")" rust "$@"
