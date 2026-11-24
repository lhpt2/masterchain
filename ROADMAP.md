# Ideas for later

## Input mixer (macOS)

- **Firefox extension: what's left** – the extension (`Extensions/firefox`) sends tabs to the
  MasterChain devices, also script-made media and Web Audio. Open: signing it (Firefox installs
  unsigned extensions only temporarily), frames of other sites (they may choose a device only if
  the embedding page allows it), and making sure no part of a tab still reaches the stereo mix.
  - Set aside: sending PCM over a local WebSocket (needs a jitter buffer, resampling, a token).
  - Firefox's `media.cubeb.sandbox = false` didn't give a process per site.
- **Fewer audio restarts** – every restart rebuilds MasterChain's aggregate device; browser tabs
  playing to a MasterChain device often fall silent then. Restarts come from new captures (an
  application captured for the first time), removed captures and format changes. An idle tap
  per running application, kept in the aggregate from the start, would make new captures live.
- **Chrome tabs** – `chrome.tabCapture` in an extension, sent to a MasterChain device (or the
  same `setSinkId` route as for Firefox).
- **Plugin mini views in the strips** – like REAPER's embedded FX UIs: a small live view of a
  source's plugins (JSFX graphics, Audio Unit interfaces) in its strip.
- **Mixes in scenes** – mixes, the stereo mix's settings and the sources' chains saved with
  scenes (today they are saved for all interfaces).
- **Sources' chains in the rack** – like the pairs' chains.
- **Meters for stereo-mix applications without settings of their own** – they aren't captured
  on their own until they have settings; a meter would need a tap (or the process's own level).
- **Solo** per source and mix.
- **Mixes on other devices than the interface** (with drift compensation).
- **Safari and other apps whose audio plays in processes with other bundle IDs** (WebKit's
  GPU and web content processes) – find them through the responsible process.
- **Verify the tap channel order** – the IOProc assumes the captures' taps come after the main
  tap, in the order of the tap list.
- **Mixes on pairs that follow another pair** – today they get them through their leader only.

## macOS app

- **SwiftPM's new build system** – the Rust library (a static library in an xcframework) isn't
  found by it, so the build uses `--build-system native`, which SwiftPM has deprecated.
- **Audio Units: reopen their windows at launch.**
- **Discord dropouts** – check for sample-rate changes and audio restarts in Console
  ("MasterChain: restarting audio").

## Linux app

- **Input mixer** – the shared engine has it (mix sources with chains, mixes on pairs, the
  stereo mix's own sources); the Linux app has no window for it yet (PipeWire would give
  per-application streams directly).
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
