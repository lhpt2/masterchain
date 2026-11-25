# Ideas for later

## Input mixer (macOS)

- **Firefox tabs (branch `feature-firefox-tabs`): what's left** – the extension (`Extensions/firefox`) sends tabs to the
  MasterChain devices, also script-made media and Web Audio. Open: signing it (Firefox installs
  unsigned extensions only temporarily), frames of other sites (they may choose a device only if
  the embedding page allows it), and making sure no part of a tab still reaches the stereo mix.
  - Set aside: sending PCM over a local WebSocket (needs a jitter buffer, resampling, a token).
  - Firefox's `media.cubeb.sandbox = false` didn't give a process per site.
- **Fewer audio restarts – what's left** – a change of the interface's channels, or of the
  sample rate of a device that is only tapped (not played to), still sets audio up anew.
- **"All interfaces" as the stereo mix – what's left** – a process that plays to a MasterChain
  device and elsewhere too (a browser with one tab sent there) comes into the stereo mix whole
  (the mixer warns). Clean: a tap per real output device instead of the global one (MasterChain
  devices get none) – more taps, and the tap list changes when devices come and go.

## Both

- **CLAP plugins** – a host in the shared engine (C ABI, e.g. the `clack` crate): the same on
  macOS and Linux. First audio, parameters, state and latency (controls as sliders), then the
  plugins' own interfaces (NSView on the Mac, X11 on Linux) and their main-thread callbacks.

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
