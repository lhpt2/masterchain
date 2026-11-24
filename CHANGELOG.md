# Changelog

MasterChain for macOS comes in four editions built from the same code (see
`Sources/MasterChain/Features.swift`): **Minimal** (`minimal`, only the 10-band EQ), **Basic**
(`main`, JSFX without graphics), **Graphics** (`jsfx-graphics`, JSFX with graphics) and **Full**
(`au_support`, Graphics plus Audio Units). Entries marked with an edition apply to that edition
(and the larger ones) only.

From 1.1 on (`rust-foundation`), the Full edition runs on the shared Rust engine that the Linux
version uses too.

## Unreleased

- Input mixer (new window, like REAPER's mixer: vertical channel strips): mixes of running
  applications and the interface's inputs, with level, pan, mute and meters per source and
  volume and meters per mix, and a fixed strip for the stereo mix (all applications in no mix).
  Any combination of mixes plays on a pair (the mixes button next to each pair in the menu, or
  *Outputs* in the mixer – the same setting), always through the pair's effect chain, like the
  stereo mix; the stereo mix strip shows and sets the pairs that play it. Applications in a mix are taken out of the stereo mix (each gets a
  tap of its own, helpers included; the taps follow when apps start or quit). Runs in the
  shared engine.
- Mixer: drag sources between mixes, or onto the stereo mix to take them out; the stereo mix
  lists the applications playing in it (drag them into a mix); the add-source menu opens at
  the mouse.
- MasterChain devices (MasterChain Tab 1–4) as mixer sources: whatever plays to one is
  captured on its own; a Firefox extension (`Extensions/firefox`, `make firefox`) sends a tab
  there. The devices can be renamed in the mixer.
- Stereo mix (formerly the Mac's mix): a strip per application playing in it, with its own
  chain and fader like a mix's sources (captured on its own once it has settings of its own).
- Pan: a double-click or a middle-click sets it to the middle.
- Scenes include the input mixer (mixes, stereo mix, the sources' chains); solo per source and
  per mix; captures are added and removed live (fewer audio restarts); small plugin views in
  the strips (EQ curves, JSFX graphics, Audio Unit interfaces), the other effects as entries;
  pan (balance) for mixes and the stereo mix.
- Effects window: a context menu on the effect list's empty space to add effects, and a hint
  below the last effect that a double-click adds one.
- Effect chains per mix source: by default one per application or input, shared by all its
  mixes and run once; a mix can give a source a chain of its own, or use another mix's. They
  work like the pairs' chains, automatic gain compensation included.
- The Dock icon stays while the effects window or the mixer is open.

## 1.2 – 2026-11-24

- Effect chains run entirely in the shared engine (Rust): gain staging, meters, loudness and the
  automatic gain compensation per chain; Audio Units are called from there.
- The Swift fallback is removed: the Swift mixer, EQ, gain compensation and meters are gone, the
  shared engine is the only audio path. The last version with the fallback is 1.1
  (`v1.1-swift-fallback`).
- Shared test files (`Tests/Fixtures`: a scene, a chain, a REAPER preset library) that the Swift
  and the Rust tests both read, so both versions keep reading each other's files.
- Includes everything from 1.0.1.

## 1.1 – 2026-11-23

- The shared Rust foundation (`MasterChainRust`, built with cargo):
  - the 10-band EQ from the shared core,
  - the shared engine for routing (with inputs), aux outputs and volume, also used by the Linux
    app,
  - JSFX plugins through the shared host, with ysfx built by cargo; the Mac draws the plugins'
    graphics through ysfx's API.
- The Swift implementation stays as a fallback.
- Build with `make` (`Makefile`, `config.mk`): `make`, `make test`, `make run`, `make install`;
  `install.sh` downloads and runs `make install`.
- cson_edit vendored (`ThirdParty/cson_edit`), so the build needs no access to its repository.

## 1.0.1 – 2026-11-24

- Effects window: a power button next to "Chain" bypasses the whole chain (replaces the
  "Bypass chain" checkbox). A bypassed chain is shown in red: power button, "Chain – bypassed",
  the effect list framed and tinted.
- Effects window: the meters toggle (gain staging) also sits next to the chain menu.
- Effects window: MasterChain shows its icon in the Dock while the window is open.
- Audio Units (Full):
  - Each unit is asked for its interface only once. The interface moves between the places
    (plugin window, effects window, rack, menu). Asking plugins again left places empty or
    crashed some plugins (e.g. Analog Obsession's BritChannel).
  - The place that asked for the interface last on purpose shows it: opening its plugin window
    (also from the rack), "Interface" in the effects window, or a click anywhere on a preview.
    The other places show a live preview with a clearly visible notice.
  - Previews are taken at most once a second for all places together. Drawing a plugin's
    interface off-screen several times a second froze the app (e.g. TDR Kotelnikov).
  - A unit's state is read only after it changed, without rebuilding the chains (fewer
    dropouts). Effect chains are saved with a short delay instead of on every change.
- CI builds the Full edition too.

## 1.0 – 2026-11-23

Tags: `v1.0-minimal`, `v1.0-jsfx-graphics`, `v1.0-au_support`; Basic 1.0 is `v1.0-basic_jsfx`
(an earlier state, on the old `basic_jsfx` branch).

### Output routing

- Menu bar app that plays the Mac's output (a process tap) on any number of output pairs of an
  interface. Per channel: left, right, L+R, off, or one of the interface's inputs (mono).
- Choose whose output is captured as the stereo mix (all apps or one device); saved with scenes.
- Aux outputs: a pair can follow another pair, after its effect chain.
- Volume per pair, optional control with the volume keys.
- Aggregate devices as output use their sub-devices directly. A warning and a button help when
  the system output is an aggregate device.
- Output pairs that are completely off are hidden. The menu shows the first 4 pairs, the rest on
  request. Custom colors per pair.
- Smooth sound right after login.

### Effects

- A stereo effect chain per output pair: the built-in 10-band graphic EQ (vertical faders,
  adjustable Q per band, presets in REAPER's RPL format), and JSFX plugins via ysfx (Basic).
- JSFX: plugin browser with search folders and categories, presets in RPL format (factory
  library and your own).
- JSFX graphics (Graphics): `@gfx` in plugin windows, the effects window, the menu and racks;
  switchable to the sliders; "Reduce graphics load" option.
- Audio Units (Full): factory presets and `.aupreset` files, the plugin's own interface in plugin
  windows, the effects window, racks and the menu, with live previews elsewhere.
- One plugin browser for all formats, REAPER style, for adding and replacing effects.
- Gain staging per effect (input and output gain, meters), "Out = In" level match, automatic gain
  compensation per chain.
- Bypass single effects (power buttons) or the whole chain.
- Effects window in REAPER style: chain list on the left, selected effect on the right.
- Racks (Basic): all plugins of a chain in one window, compact or with controls, zoom per plugin,
  side by side or one per chain.
- Plugin windows: zoom, gain staging strips, minimal title bars, optional glass backgrounds.

### Chains and scenes

- Save and load effect chains (`.msfxchain`), with their windows and rack sizes. Per pair, start
  with the last state or a saved chain.
- Scenes (`.mcscene`): the whole setup (outputs, aux links, volumes, chains, bypass, auto gain,
  colors, capture choice), optionally with window layout and display settings. Launch with a
  scene per interface. ✱ marks changes since a scene or chain was loaded or saved.
- A note when a scene or chain comes from a larger edition (effects not available here).
- Command line and hotkeys: `masterchain://` commands and the `masterchain` tool (load scenes and
  chains, bypass, start and stop, show and hide windows).

### Other

- About window: version, commit, edition, license and third-party licenses.
- English and German interface.
- Install script; CI on all branches.
