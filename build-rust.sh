#!/usr/bin/env bash
# Builds the Rust foundation as build/rust/libmasterchain.a – the same as `make rust`
# (see Makefile and config.mk). UNIVERSAL=1 for Apple silicon and Intel.
set -euo pipefail
exec make -C "$(dirname "$0")" rust "$@"
