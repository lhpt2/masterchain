# Ideas for later

## Input mixer (macOS)

- **Graph view: what's left** – the graph is there (sources → mixes → outputs, drag to
  reroute); open: nodes placed by hand (remembered), wires drawn while dragging, meters on the
  nodes, the outputs' channels (L/R, inputs) as ports.
- **Firefox tabs (branch `feature-firefox-tabs`): what's left** – the extension (`Extensions/firefox`) sends tabs to the
  MasterChain devices, also script-made media and Web Audio. Open: signing it (Firefox installs
  unsigned extensions only temporarily), frames of other sites (they may choose a device only if
  the embedding page allows it), and making sure no part of a tab still reaches the stereo mix.
  - Set aside: sending PCM over a local WebSocket (needs a jitter buffer, resampling, a token).
  - Firefox's `media.cubeb.sandbox = false` didn't give a process per site.
- **Fewer audio restarts – what's left** – captures that are no longer wanted keep their tap
  (dormant) and are taken over again, an application moved between the stereo mix and a mix
  keeps its tap: the aggregate's tap list changes only for an application or device captured
  for the first time since audio was set up. Open: a dormant tap per running application from
  the start (so even the first capture changes nothing), format changes (sample rate,
  channels) still set audio up anew.
- **Chrome tabs** – `chrome.tabCapture` in an extension, sent to a MasterChain device (or the
  same `setSinkId` route as for Firefox).
- **Rack per mix** – a rack window per source and per mix is there; open: a mix's rack with all
  its sources' chains side by side.
- **Mixes on other devices than the interface** (with drift compensation).
- **"All interfaces" as the stereo mix** – a global tap takes every application wherever it
  plays; what plays to a MasterChain device may then be captured twice (by the device's
  capture too): leave the MasterChain devices out of it.
- **Safari and other apps whose audio plays in processes with other bundle IDs** (WebKit's
  GPU and web content processes) – find them through the responsible process.

## macOS app

- **Settings window: what's left** – the window is there (categories, search); open: "Reset"
  per section, export/import of the settings, language, the interface each setting belongs to,
  the search finding single settings (not only categories).
- **Plugin latency that changes later** – the dry signal follows the latency an effect reports
  when its chain is set up; a plugin that changes it afterwards (e.g. a lookahead setting) gets
  it only at the next rebuild of the chain.
- **Discord dropouts** – check for sample-rate changes and audio restarts in Console
  ("MasterChain: restarting audio").

## Linux app

- **Input mixer** – the shared engine has it (mix sources with chains, mixes on pairs, the
  stereo mix's own sources); the Linux app has no window for it yet (PipeWire would give
  per-application streams directly).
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
