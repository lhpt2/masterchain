# Ideas for later

## Input mixer (macOS)

- **Graph view** – the audio flow as a graph (like qpwgraph): applications, inputs and MasterChain
  devices → their chains → mixes / the stereo mix → output pairs and their chains; drag to
  reroute applications and mixes.
- **Clearer routing matrix per output** (the menu's routing rows).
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
- **Sources' chains in the rack: what's left** – one source per rack window is there; open: sources
  in the rack with all chains, or a rack per mix (all its sources side by side).
- **Mixes on other devices than the interface** (with drift compensation).
- **Safari and other apps whose audio plays in processes with other bundle IDs** (WebKit's
  GPU and web content processes) – find them through the responsible process.

## macOS app

- **Settings window (plan)** – one window (⌘, and the menu ⋯) with every setting, also those
  spread over menus and windows today; each stays where it is too, both places change the same
  value. Sidebar sections, a search field over all of them, and per section "Reset":
  - **General**: launch at login, volume keys, at launch (last state or a scene), language.
  - **Audio**: output interface, what is captured as the stereo mix (all apps or one device),
    MasterChain devices (count, names, make anew), restart audio.
  - **Routing & colors**: color coding, distinct colors automatically, colors per pair / mix /
    stereo mix, reset colors, shown outputs (first 4 pairs or all).
  - **Mixer**: fader height, strip widths (reset all), plugin views per strip (show/hide all),
    show idle MasterChain devices.
  - **Effects & plugins**: JSFX folders, hide non-audio / graphics-only JSFX, hide Apple Audio
    Units, gain staging, the effects window's curve height, plugin windows' placement controls.
  - **Racks & windows**: compact rack, glass windows, minimal title bars, reduce graphics load,
    windows with chains (save, restore, racks).
  - **Scenes**: with window layout, with display settings, scenes folder.
  - **Advanced**: diagnosis (audio processes, captures), reset all settings, export/import of
    the settings (a file).
  Settings that belong to an interface (routing, volumes, chains) show which interface.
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
