# MasterChain build configuration (macOS). Every knob lives here; the Makefile is generic
# machinery you should not need to edit. Any of these can also be set on the command line,
# e.g. `make UNIVERSAL=1` or `make install PREFIX=~/Applications`.

# --- name and version ----------------------------------------------------------------------
NAME      = MasterChain
# Shown in Finder and "About" (CFBundleShortVersionString); the build number is the commit.
VERSION   = 9.1.1
BUNDLE_ID = de.masterchain.app

# --- edition -------------------------------------------------------------------------------
# What is built (see Sources/MasterChain/Features.swift): full (everything), basic (JSFX with
# graphics and Audio Units; no CLAP, own streams or multichannel) or minimal (only the menu bar:
# everything that plays onto the outputs, the built-in EQ). One branch for all of them.
EDITION ?= full
# Single parts on top of it (1/0), to leave out what isn't needed (a smaller app): JSFX (the ysfx
# host; the built-in EQ is its own and stays), AUDIO_UNITS, CLAP, OWN_STREAMS (each combined
# interface on its own clock via separate taps), MULTICHANNEL (mixes and sources with more
# than two channels; without, every mix plays as stereo). `make JSFX=0 MULTICHANNEL=0`, say.
JSFX         ?= 1
AUDIO_UNITS  ?= $(if $(filter minimal,$(EDITION)),0,1)
CLAP         ?= $(if $(filter full,$(EDITION)),1,0)
OWN_STREAMS  ?= $(if $(filter full,$(EDITION)),1,0)
MULTICHANNEL ?= $(if $(filter full,$(EDITION)),1,0)

# --- paths ---------------------------------------------------------------------------------
# Where `make install` puts the app (PREFIX=~/Applications: for this user only, no password),
# and the command-line tool `masterchain` (a link into the app; empty: none).
PREFIX ?= /Applications
BINDIR ?= /usr/local/bin
# 1: open the app after `make install`.
OPEN   ?= 1
# Where the built app and the Rust library go. Package.swift expects the Rust library at
# build/MasterChainRust.xcframework, so leave this as is unless you change it there too.
BUILD  = build

# --- platform ------------------------------------------------------------------------------
# The same minimum macOS as Package.swift (Core Audio process taps need 14.2).
MACOSX_DEPLOYMENT_TARGET = 14.2
# Empty: this Mac's architecture only (fast). 1: Apple silicon and Intel (a universal app).
UNIVERSAL ?=
# make dist: the editions it builds (full basic minimal), and universal (1) or this Mac only (empty).
DIST_EDITIONS ?= full
DIST_UNIVERSAL ?= 1

# --- toolchain -----------------------------------------------------------------------------
SWIFT ?= swift
CARGO ?= cargo
# SwiftPM's build system (empty: its default). The Rust library is a C module, which all of them
# build; only passed to SwiftPM versions that have the option.
SWIFT_BUILD_SYSTEM ?=
# 1 (default): `make` builds the release, the app optimized as a whole (on one core, about
# 1:40 from clean). 0: each file optimized on its own – on every core, after a change only what
# changed (54 s from clean); needs SwiftPM's native build system, chosen for it then (deprecated
# by SwiftPM, still working). Quick builds while working: `make debug` (incremental, unoptimized).
SWIFT_WMO ?= 1
# The whole-module release: its machine code made on this many threads (the optimization itself
# stays on one core); empty: as SwiftPM does. Default: every core (about 6 % faster from clean).
SWIFT_THREADS ?= $(shell sysctl -n hw.ncpu 2>/dev/null)
# The release's Swift optimization: -Osize (whole module still, less inlining: about 9 % faster
# from clean; the audio path is the Rust engine's). Empty: SwiftPM's -O.
SWIFT_OPT ?= -Osize
# Extra flags, e.g. SWIFTFLAGS = -Xswiftc -warnings-as-errors
SWIFTFLAGS ?=
CARGOFLAGS ?=

# --- Rust foundation -----------------------------------------------------------------------
# The crate that is the app's C library, its library name, and the crates whose tests
# `make test` runs (the Linux app's crates need Linux libraries and are left out).
RUST_CRATE  = masterchain-ffi
RUST_LIB    = masterchain
RUST_TESTS  = masterchain-core masterchain-engine masterchain-ffi
# Sources the library is built from: a change here rebuilds it.
RUST_DIRS   = core engine ysfx clap ffi

# --- signing -------------------------------------------------------------------------------
# "-": ad-hoc (enough for running it on this Mac; macOS ties the audio permission to it).
# A "Developer ID Application: …" identity for passing the app on.
SIGN_IDENTITY ?= -
