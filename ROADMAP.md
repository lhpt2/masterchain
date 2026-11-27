# Ideas for later

## Architecture (macOS)

- **Core Audio setup off the main thread** – `StereoRouter.start` creates the tap and the
  aggregate device on the main thread; the wait after a stop no longer blocks, but a slow
  `coreaudiod` (at login, an interface waking up) still can. A serial setup queue that hands
  the finished state back to the main thread needs the router's state (IDs, maps, the engine
  pointer) behind one owner first.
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
