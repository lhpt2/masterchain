#!/usr/bin/env bash
# Builds build/MasterChain.app – the same as `make` (see Makefile and config.mk).
set -euo pipefail
exec make -C "$(dirname "$0")" app "$@"
