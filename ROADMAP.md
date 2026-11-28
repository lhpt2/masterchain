# Ideas for later

## Next big topics

- **Overview and mixer as one** – both show chains of the same entities (mixes, sources,
  outputs): the mixer as strips, the overview as columns/rows of plugin interfaces with the
  mixer below. Idea: one workspace where every strip can unfold into its plugin column (the
  overview's column = a strip's FX list made large), saved views ("All mixes", "Channel strip")
  as layouts of that workspace, the overlay as a mode of it.
- **Configuration files people can read and edit** – today: UserDefaults (plist) for settings
  on the Mac, JSON scenes/chains; CSON on Linux (comments and layout survive writes). Aim: one
  text format on both (CSON or TOML) for settings, interfaces, mixes, chains and scenes; stable
  readable keys, effect parameters by name (not only index), comments kept, units in the names
  (`volume_db`), a version field and lossless reading of older files; secrets/caches apart.
- **REAPER interoperability: what's left** – chains are `.RfxChain`, mixes go both ways as
  tracks (`core/src/reaper.rs`). Open:
  - checked in REAPER itself: that it skips the `<MASTERCHAIN` blocks and takes `WET` and the AU
    blocks as written (not testable without REAPER);
  - scenes as REAPER projects (`.RPP`): mixes and output pairs as tracks, the rest of the scene
    in a `<MASTERCHAIN` block;
  - a live link to a running REAPER (a ReaScript or extension that creates the tracks, chains
    and routing, and follows changes – over OSC or a local socket);
  - Audio Unit and CLAP presets in REAPER's preset files too (Audio Units share `.aupreset`
    already); a check in REAPER of the preset file names for JSFX with spaces in their path;
  - CLAP on the Mac (branch `feature-clap`), the Linux app's menus for import/export, sends
    instead of hardware outputs for mixes that play into another mix.
- **Remote control: what's left** – OSC (REAPER's addresses and `.ReaperOSC` files) and MIDI
  learn run on the Mac (`core/src/osc.rs`, `control.rs`). Open: the Linux app (the same core;
  UDP and ALSA/JACK MIDI in its service), the selected-track and bank messages of REAPER's
  config (`/track/volume`, `DEVICE_TRACK_BANK_SELECT` …), track meters (the mixer's meters take
  the engine's peaks; a reading of their own is needed), Mackie Control for control surfaces,
  `masterchain://` URLs through the same command set.
- **modue** (github.com/modue/modue-sdk) – a JavaScript plugin platform for hardware controllers
  (keys, knobs, sliders, LED clusters, touch displays) in its own host app (macOS, Windows; no
  Linux). Integration as a modue plugin that talks to MasterChain over the remote-control
  commands: `masterchain://` URLs for actions, OSC/WebSocket for feedback (levels on LEDs,
  names on displays). Waits for the OSC transport.


## Architecture (macOS)

- **`RouterModel` smaller still** – `RouterModel.swift` (≈1100 lines) holds init, persistence
  of many settings and the timers; the settings' load/store could move next to their state
  classes (`AudioState`, `MixerState` …).

## Input mixer (macOS)

- **Firefox tabs (branch `feature-firefox-tabs`): what's left** – the extension (`Extensions/firefox`) sends tabs to the
  MasterChain devices, also script-made media and Web Audio. Open: signing it (Firefox installs
  unsigned extensions only temporarily), frames of other sites (they may choose a device only if
  the embedding page allows it), and making sure no part of a tab still reaches the stereo mix.
  - Set aside: sending PCM over a local WebSocket (needs a jitter buffer, resampling, a token).
  - Firefox's `media.cubeb.sandbox = false` didn't give a process per site.

## Both

- **Rust as the only source of the file formats** – REAPER preset libraries are read and written
  by the Rust foundation only (`mc_rpl_parse`/`mc_rpl_serialize`); the Swift side keeps the
  values; the EQ's curve and the volume curve too (`mc_eq_curve`, `mc_volume_gain`). Next: chain
  files and scenes (`ChainPreset`,
  `MasterChainScene` ↔ `chain.rs`, `scene.rs`: their values crossing as JSON, read with
  `JSONDecoder`, so the Rust side decides what a file holds and how older ones are read). The
  fixtures in `Tests/Fixtures` keep both sides honest until the Swift parsers are gone.
- **CLAP plugins in the main line** – the host (`clap` crate) runs on Linux, with windows; the
  Mac side (FFI, effect kind, browser, windows) lives on `feature-clap`: merge it once it has
  been played with enough.

## Linux app

- **Input mixer** – the shared engine has it (mix sources with chains and input gain, mixes on
  pairs, the stereo mix's own sources); the Linux app has no window for it yet (PipeWire would
  give per-application streams directly).
- **Scene parts** – scenes from the Mac name the parts they hold (`parts`) and the sources' input
  gains; the Linux app loads all of a scene and doesn't read either yet.
- **Moving effects by drag and drop** (between places and chains, ⌘: duplicate), as on the Mac.
- **Dry/wet control** – the engine applies dry/wet (from chains and scenes made on the Mac); the
  Linux app has no control for it yet.
- **Replace in a full chain** – Replace adds the new effect before removing the old one, so it
  fails when the chain is full.
- **`linux` branch** – it lacks the shared engine of `rust-foundation`: carry the Rust commits
  over, or build the Linux version from `rust-foundation` and freeze `linux` at 0.1.0.
- **Graph window** – the PipeWire/JACK graph (all clients and ports, via the JACK API, so it
  also works on plain JACK): nodes as boxes, connections as curves, drag to connect, right-click
  to disconnect, node positions remembered. Changes to MasterChain's own ports would update its
  settings (input source, output targets) instead of being overwritten on the next restart.
- **Input setting** – where MasterChain's input comes from: its own PipeWire sink (as now) or
  any JACK ports (e.g. the PulseAudio JACK bridge on plain JACK), remembered and reconnected
  after every start.
- **GTK/Qt plugin windows for Qt** (LV2 Qt5 UIs need a small C++ Qt host process).
