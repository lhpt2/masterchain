# Ideas for later

## Next big topics

- **Multichannel outputs (next, urgent)** – outputs of more than two channels (5.1, 7.1, quad,
  …) for surround: an output as a group of n of MasterChain's channels, with its chain, fader,
  meters and routing for all of them. Builds on mono and stereo outputs (Settings → Audio,
  the channel list: each pair a stereo output or a mono one).
- **Overview and mixer as one** – both show chains of the same entities (mixes, sources,
  outputs): the mixer as strips, the overview as columns/rows of plugin interfaces with the
  mixer below. Idea: one workspace where every strip can unfold into its plugin column (the
  overview's column = a strip's FX list made large), saved views ("All mixes", "Channel strip")
  as layouts of that workspace, the overlay as a mode of it.
- **Configuration files people can read and edit: what's left** – settings, scenes and learned
  MIDI controls are CSON on both systems (comments kept), chains and presets REAPER's formats.
  The Mac's files are grouped with readable names (`version: 3`: settings.cson; what plays and its notes: current.mcscene),
  chains readable with JSFX sliders by name, plugins' states in `plugin-states`. Audio Units'
  changed parameters by name as `params` too. Open: unused files in `plugin-states` removed; the EQ's bands by
  frequency; hand edits while running take effect for what the app reads live, the rest at the
  next launch.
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
  - mixes as tracks on Linux (waits for its input
    mixer window); sends instead of hardware outputs for mixes that play into another mix.
- **Remote control: what's left** – OSC (REAPER's addresses and `.ReaperOSC` files, feedback with
  meters) and MIDI learn run on the Mac (`core/src/osc.rs`, `control.rs`). Open: the Linux app (the same core;
  UDP and ALSA/JACK MIDI in its service), the selected-track and bank messages of REAPER's
  config (`/track/volume`, `DEVICE_TRACK_BANK_SELECT` …), Mackie Control for control surfaces,
  `masterchain://` URLs through the same command set.
- **modue** (github.com/modue/modue-sdk) – a JavaScript plugin platform for hardware controllers
  (keys, knobs, sliders, LED clusters, touch displays) in its own host app (macOS, Windows; no
  Linux). Integration as a modue plugin that talks to MasterChain over the remote-control
  commands: OSC for actions and feedback (levels on LEDs, names on displays) – OSC with feedback
  is there on the Mac now, so this can start (a WebSocket would only be needed if modue can't
  speak UDP).


## Architecture (macOS)

Done (9.0): the Swift package is layered in modules the compiler keeps apart – the app
(windows and views) → `MasterChainModel` (`RouterModel`, its state, the services, the plugin
hosts' nodes) → `MasterChainAudio` (Core Audio) → `MasterChainFoundation` / `MasterChainCore`
→ the Rust foundation. The model opens windows only through `AppUI` (`EffectWindow`,
`RackWindow`). The rules that were in the model are in MasterChainCore with tests: pair colors,
mixer groups, strip selection, latency and delays, mix routing, taking a scene (Recall Safe),
output pair names, the chain indices (`ChainLayout`).

Left, when a part is touched anyway:

- **`RouterModel` as objects of its own** – still one object of 35 files (≈8200 lines, ≈630
  members): state, storing and the platform glue. Parts that could stand alone: windows, A/B,
  plugin hosting (Audio Units, CLAP, JSFX), the device list; reading the settings at launch
  (`RouterModel.init`) next to their state classes.
- **Tests for the model and the audio layer** – launch, interfaces coming and going, failover,
  loading plugins are checked by hand only.
- **Large files** – `StereoRouter` (its setting up and stopping), `RoutingMatrixWindow`,
  `JSFXGraphicsView`, `MixerSources`, `RemoteControl`, `AUWindow` (700–900 lines each).
- **The editions in CI** – it builds the standard one; the minimal one and one without Audio
  Units would catch an `#if` that breaks them.
- **Views as a module of their own** – possible (all views, ≈11 000 lines, need no window
  class), little gain for build times; not done.

## Input mixer (macOS)

- **Firefox tabs (branch `feature-firefox-tabs`): what's left** – the extension (`Extensions/firefox`) sends tabs to the
  MasterChain devices, also script-made media and Web Audio. Open: signing it (Firefox installs
  unsigned extensions only temporarily), frames of other sites (they may choose a device only if
  the embedding page allows it), and making sure no part of a tab still reaches the stereo mix.
  - Set aside: sending PCM over a local WebSocket (needs a jitter buffer, resampling, a token).
  - Firefox's `media.cubeb.sandbox = false` didn't give a process per site.

## Both

- **File formats** – read and written by the Rust foundation; the Swift side keeps the values
  (crossing as JSON). A scene's structure stays in both (`MasterChainScene`, `scene.rs` with the
  Mac's parts as opaque values): one definition in Rust would not spare the Swift type. The
  fixtures in `Tests/Fixtures` keep both sides in step.
- **CLAP interfaces on the Mac – to check** – fixed-size plugins that draw with the GPU (Metal):
  whether they follow the scaling. One interface per plugin is CLAP's rule ("Show it here").

## Linux app

- **Input mixer** – the shared engine has it (mix sources with chains and input gain, mixes on
  pairs, the stereo mix's own sources); the Linux app has no window for it yet (PipeWire would
  give per-application streams directly).
- **Scene parts** – scenes from the Mac name the parts they hold (`parts`) and the sources' input
  gains; the Linux app loads all of a scene (its settings too) and doesn't read either yet.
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
