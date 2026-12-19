# Building and development

## Build commands

In a checkout, `make install` builds and installs the checked-out branch (`./install.sh` does
the same). `make install PREFIX=~/Applications` installs for this user only (no administrator
password), `OPEN=0` doesn't start the app. The app belongs in an Applications folder for
"Launch at login" to work reliably.

| Command | What it does |
|---|---|
| `make` | builds `build/MasterChain.app` (`DEBUG=1`: debug build – quick, the Rust engine still optimized; `RUST_DEBUG=1`: that too unoptimized; `UNIVERSAL=1`: Apple silicon and Intel) |
| `make install` / `make uninstall` | installs to `/Applications` (quitting the running app) with the `masterchain` command in `/usr/local/bin`, or removes both |
| `make run` | builds and opens the app |
| `make test` | Rust and Swift tests |
| `make timing` | which Swift code takes longest to compile (`build/swift-timing.txt`) |
| `make rust` | only the Rust foundation |
| `make clean` / `make wipe` | removes the app and the Rust library / everything built |
| `make help` / `make options` | all targets / the settings in effect |

Name, version, paths, architectures and signing are set in `config.mk`. `make` comes with the
Command Line Tools; the build also needs [Rust](https://rustup.rs).

## Versions (editions)

**Four versions**, one branch each. Full, Graphics and Basic are the same code on the Rust
foundation (like `rust-foundation`, which is Full); they differ only in what `Package.swift`
builds in (see `Sources/MasterChain/Features.swift`). Minimal is the Swift version without
the Rust foundation and without any third-party code.

| Version | Branch | Effects |
|---|---|---|
| **Full** | `au_support` (= `rust-foundation`) | everything: 10-band EQ, JSFX plugins with their graphics, and Audio Units |
| **Graphics** | `jsfx-graphics` | 10-band EQ and JSFX plugins with their own graphics (`@gfx`) – no Audio Units |
| **Basic** | `main` | 10-band EQ and JSFX plugins, operated with their sliders (without their own graphics) |
| **Minimal** | `minimal` | only the built-in 10-band EQ – no plugins, no rack, no mixer, no third-party code |

Full, Graphics and Basic have everything else in common (mixer, routing, scenes, …); chains and
scenes load in every version: what a smaller version doesn't have (an Audio Unit, a JSFX
plugin) stays in its place and passes the audio through, with a note. Parts of this README
about Audio Units apply to Full only, about JSFX not to Minimal, about plugin graphics only to
Graphics and Full, about the rack and the mixer not to Minimal.

**Version numbers:** the same code has the same number – Full, Graphics and Basic share theirs
(e.g. 1.6; tags `v1.6-au_support`, `v1.6-jsfx-graphics`, `v1.6-main`, and `v1.6` for
`rust-foundation`). Minimal has its own code and counts on its own (1.0.x). A feature branch
takes the number of `rust-foundation` with a last place of its own (e.g. 1.6.1 on
`feature-firefox-tabs`).

## Source layout

```
Sources/
  MasterChainCore/   platform-independent logic: routing, mixer, presets (unit tested)
  MasterChain/       macOS app: Core Audio (tap, aggregate, IOProc) and SwiftUI menu
Tests/
  MasterChainCoreTests/
  RustFoundationTests/ the Rust foundation as the app uses it (engine, EQ, JSFX host)
  Fixtures/          files both the Swift and the Rust tests read (scene, chain, presets)
core/, ffi/          Rust foundation: shared logic, and its C interface for the app
Makefile, config.mk  the build: app, Rust foundation, tests, install (settings in config.mk)
ThirdParty/ysfx/     JSFX host library (git submodule, Apache-2.0; not in Minimal)
Resources/
  Info.plist         app metadata incl. NSAudioCaptureUsageDescription
  en.lproj, de.lproj localizations (Localizable.strings, InfoPlist.strings)
build-app.sh         = make app; build-rust.sh = make rust (kept for older habits)
install.sh           downloads, builds and installs it without a checkout (then make install)
Tools/masterchain    command-line tool (masterchain:// commands)
Resources/AppIcon.svg  app icon (optional; or AppIcon.png, 1024×1024), turned into AppIcon.icns by make
```

The three versions share all code; changes are made on `jsfx-graphics` and merged into `main`
and `minimal`. Only `Package.swift` differs (and `ThirdParty`/`.gitmodules`, which Minimal
doesn't have): Graphics builds ysfx with LICE/SWELL and defines `JSFX_GRAPHICS`, Basic builds
ysfx with `YSFX_NO_GFX`, Minimal has no ysfx. `Features.swift` turns that into
`Features.jsfx` and `Features.jsfxGraphics`. Code for JSFX is marked `#if JSFX` (on the branch with the
Rust foundation ysfx comes with it, see below; before, `#if canImport(CYSFX)`), for plugin
graphics `#if JSFX_GRAPHICS`, for the rack `#if !MINIMAL`; the smaller versions also leave whole files
out of the build (`exclude:` in `Package.swift`): Basic `JSFXGraphicsView.swift`, Minimal additionally
`JSFXNode.swift`, `JSFXPresets.swift`, `JSFXViews.swift` and `RackView.swift`.

The JSFX host [ysfx](https://github.com/JoepVanlier/ysfx) is a git submodule in
`ThirdParty/ysfx` (Basic and Graphics). `make` fetches it automatically. Before running `swift build` or
`swift test` yourself, fetch it once:

```bash
git submodule update --init ThirdParty/ysfx
```
```bash
git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs
```

EEL2 compiles JSFX code to machine code at runtime (JIT). The ad-hoc signed build needs no
extra setup. If you sign the app with the hardened runtime, add the
`com.apple.security.cs.allow-jit` entitlement.

## Rust foundation

Parts of the engine are shared with the Linux version, in Rust (the Cargo workspace in this
repository; the Linux app is described in `README.linux.md`). The crate `ffi` makes them a C
library for the app (`ffi/include/masterchain.h`). `make rust` builds it as
`build/rust/libmasterchain.a`; the package's C module `MasterChainRust` (`Sources/MasterChainRust`,
its headers linked from `ffi/include` and ysfx) links it; `make` builds it first.
Before `swift build` or `swift test` by hand:

```bash
make rust
```

The whole audio path runs there, the same as on Linux (crate `engine`): routing (including the
inputs), each pair's effect chain with its gain staging, meters and automatic gain, the input
mixes' and the stereo mix's own chains, and volume. The EQ and JSFX plugins are the shared ones – ysfx is built by Cargo into the
library, on macOS with SWELL for Cocoa, so loading, sliders and audio run in Rust (crate `ysfx`),
while the app still draws the plugins' windows itself through ysfx's C API on the same instance
(native fonts and menus). Audio Units are the app's own: the chain calls them back. The Swift
code is the macOS side around it – Core Audio (tap, aggregate device), the windows and menus,
settings and files. The last version with the previous Swift implementation as a fallback is
tagged `v1.1-swift-fallback`.

`Tests/Fixtures` holds a scene, a chain and a REAPER preset library as the macOS app writes
them; the Swift tests (`FixtureTests`) and the Rust tests (`core/tests/fixtures.rs`) both read
them and write them back, so the two versions can't drift apart in their files.

Run the tests (Rust and Swift):

```bash
make test
```

The tests cover the real-time mixer: duplicating to several pairs, mono sum, per-channel gain,
silent channels, multiple output buffers and short input. They also cover the tap channel
mapping, the presets, saving/loading the routing, the volume logic (gain curve, key steps,
mute, which pairs follow the keys), the EQ (filter response at and away from the band
center, processing of real signals, stability near Nyquist, settings storage, presets), the effect
chains (reordering, storage, migration), and finding and classifying JSFX plugins in folders. The Core Audio part (tap, aggregate device) has
to be tested on real hardware. GitHub Actions runs `swift test` and builds the app on every
push.

## Adding a language

The English source strings are the keys. To add a language, create
`Resources/<language>.lproj/` containing `Localizable.strings` and `InfoPlist.strings` (copy
the German files as a template). Then add the language code to `CFBundleLocalizations` in
`Resources/Info.plist`.
