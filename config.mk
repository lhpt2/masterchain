# MasterChain build configuration (macOS). Every knob lives here; the Makefile is generic
# machinery you should not need to edit. Any of these can also be set on the command line,
# e.g. `make UNIVERSAL=1` or `make install PREFIX=~/Applications`.

# --- name and version ----------------------------------------------------------------------
NAME      = MasterChain
# Shown in Finder and "About" (CFBundleShortVersionString); the build number is the commit.
VERSION   = 1.8
BUNDLE_ID = de.masterchain.app

# --- edition -------------------------------------------------------------------------------
# What is built (see Sources/MasterChain/Features.swift): full (JSFX with graphics, Audio Units),
# graphics (JSFX with graphics) or basic (JSFX without graphics). One branch for all of them.
EDITION ?= full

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

# --- toolchain -----------------------------------------------------------------------------
SWIFT ?= swift
CARGO ?= cargo
# SwiftPM's build system (empty: its default). The Rust library is a C module, which all of them
# build; only passed to SwiftPM versions that have the option.
SWIFT_BUILD_SYSTEM ?=
# 0 (default): a release compiles each file on its own – the files are type-checked and compiled
# in parallel on all cores, and a change compiles only what it affects. 1: the app as a whole,
# optimized across files: one long step on one core for most of it ("MasterChain-product"),
# for code that is hardly faster (the audio runs in the Rust engine). `make DEBUG=1`: quicker still.
SWIFT_WMO ?= 0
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
RUST_DIRS   = core engine ysfx ffi

# --- signing -------------------------------------------------------------------------------
# "-": ad-hoc (enough for running it on this Mac; macOS ties the audio permission to it).
# A "Developer ID Application: …" identity for passing the app on.
SIGN_IDENTITY ?= -
