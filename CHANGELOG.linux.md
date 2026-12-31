# Changelog

MasterChain for Linux (`linux`): the Rust version of MasterChain, on JACK/PipeWire. Its scenes,
chains and presets are compatible with the macOS version's files. On `rust-foundation` it is
built from the same workspace as the macOS version and shares its version number.

## Unreleased

- Tools: `tag-releases.sh` also lists the six oldest tags, prints the tagger first and sets every tag anew with `RETAG=1` (e.g. after changing `git config user.email`).
- Tools: `tag-releases.sh` lists the commits under their new IDs (the history was rewritten so that all commits carry the GitHub account lhpt2).
- One effects window, as on the Mac (docs/ui-spec/effects-window.md): outputs, mixes, sources and post-fader chains all open in the same "Effects" window and are switched there – the "Outputs" tabs, the "Mixes, sources & post-fader" menu and Pre | Post above the chain – instead of opening a window per chain. The heading says whose chain it is the same way for every chain.
- Mixer: a multichannel source shows a strip per channel next to its own (its chain, the mix channel it plays on, level and mute; "Channels" in its menu chooses how many, and links the channels' faders and mutes). Mixes have "Stereo mix" and "Chains per channel" in their menu. The output matrix has a row per mix channel and a column per channel of the mixes to play into. Strips can be marked (click; Ctrl: one more; Shift: a range; Escape: none): a fader, mute, solo or pan moved on a marked strip moves all marked ones.
- Multichannel mixes: a stream with more than two channels (e.g. 5.1 from a video player) gets a sink of as many channels and comes into its mixes channel by channel, each channel a strip with its own chain, level and mute; a mix has as many channels as its widest source (or the highest channel a strip plays on), runs as stereo lanes (per pair, or per channel), and can play its channels beyond the first two into other mixes. A stereo mix mixes such sources down (or takes only their first two channels). Saved with the same fields as on the Mac.
- Closing the main window asks, as on the Mac, whether MasterChain quits or keeps running in the background ("Don't ask again" remembers the choice; Settings → General).
- Engine and core as on multichannel: mixes route per channel (each channel onto any output channels, saved as `outputs`) and into other mixes per side; captured applications deliver each channel on its own. The Linux app uses it with stereo mixes for now.
- install-linux.sh installs to /usr/bin with the menu entry (.desktop) and icon under /usr/share by default; --user for ~/.local instead.
- install-linux.sh: installs the system libraries (apt, dnf, pacman; --deps), fetches ysfx, builds a release with cargo install, adds the menu entry, the icon and the masterchain:// handler, optionally the systemd user service (--service); --uninstall; works without a checkout too.
- JSFX graphics: presses and releases within one window frame each reach the effect (double clicks, e.g. setting points in ReEQ, got lost when frames were slow); debug builds optimize the app too (opt-level 1), so graphics no longer lag there.
- No macOS code on this branch any more: the Swift app (Sources, Tests apart from the shared fixtures, Package.swift, Resources), its build (Makefile, config.mk, install and build scripts), the C interface `ffi` and the macOS command-line tool are gone; CI runs the Rust tests of the core, the engine and the Linux app.
- Brought up to date with no-migrations: the shared Rust code (core, ffi, ysfx: presets for AU/CLAP, RPL, compile-time features), the macOS app and its docs; the Linux app and its parts kept.
- .github/FUNDING.yml (Ko-fi) as in cson_edit.
- README banner with a dark-mode version (docs/masterchain_banner_dark.svg).
- README as on multichannel (banner, standard project layout), with docs/USER_GUIDE.md, docs/HOW_IT_WORKS.md and docs/BUILDING.md; links README.linux.md.
- Combined interfaces (MasterChain Combined, inside MasterChain – no PipeWire node): interfaces in a chosen order, the device's channels each on an interface's channel or a placeholder, with names of your own; an interface that isn't there keeps its channels (silent or on the fallback), so the numbers after it stay. Offered as an output device; delay compensation follows the interface a channel is on. Settings → Audio.
- Clock: PipeWire aligns the interfaces (default), or a priority list – written as a WirePlumber rule (priority.driver), effective after restarting WirePlumber (button, `masterchain clock restart`).

- Volume keys: the desktop's volume keys (they change MasterChain's input) step the outputs that follow them (1/16, as on the Mac; mute toggles), the input goes back to 100 %; a desktop notice shows the level. `masterchain volume-key up|down|mute [fine]` for shortcuts of your own. Settings → Audio: on/off, which outputs follow, the notice.
- Output volume on the interfaces' own level (their PipeWire sink) where they have one (Settings → Audio, off by default); the post-fader chains hear the signal at that level; set back to 100 % when turned off.
- Keyboard shortcut to open the mixer: added to GNOME's custom shortcuts from Settings → General.

- Interface failure: interfaces coming and going are noticed (JACK client notices, a look every 5 s); a gone interface's outputs play on a fallback interface, onto its channels in turn (Settings → Audio, on by default, the system output's device unless chosen), with a message and a warning in the status line.
- Status line: CPU (DSP load), xruns (red for 10 s after one), latency (period plus delay compensation); `masterchain engine-status`.

- Delay compensation: a delay per interface and per output pair on top (Settings → Audio, up to 500 ms), applied in the engine after the meters.

- A/B per effect in the FX window (beside its presets): two settings to compare by ear; changes go to the one shown, B starts as a copy of A (EQ, JSFX, LV2 and CLAP parameters).

- Undo/Redo for the whole setup (routing, levels, effects, mixer, scenes): Ctrl+Z, Ctrl+Shift+Z or Ctrl+Y in every window, buttons in the main window; kept by the service for all windows (100 steps; a fader dragged is one step). Service: `undo`, `redo`.
- Latency of chains: the effects' declared latency (JSFX `pdc_delay`, CLAP) in the FX window's heading and in the mixer strips' FX bar.

- Settings window (Setup → Settings…, the mixer's “…” menu, `masterchain settings`), by category as on the Mac: General (MasterChain as the system output, safety mute and its limit, settings export/import), Mixer (LUFS below the faders, sources' RMS/LUFS, idle sources, fader height, strip widths), Effects (only audio JSFX, further JSFX and CLAP folders), Colors (color by output pair, a color per pair), Remote control (OSC port and feedback, MIDI ports, learned controls to forget), Windows (glass, transparency, reduced graphics, meter frame rate). Kept by the service (`allSettings.prefs`), so the mixer's strip widths, fader height and hidden idle sources stay too. Service: `prefs <JSON>`, `export-settings <file>`, `import-settings <file>`. Not there yet: other languages.

- Remote control as on the Mac: OSC/MIDI tracks are the mixer's (each mix, then its sources; master = outputs 1/2) with volume, mute, solo, pan and effects. Mixer: right-click a fader for MIDI learn (volume or mute; MIDI goes on), and to forget its controls.

- Mixer: “Audio processes…” (what plays now, its process and mixes; copy as text); the strips' effects with a right-click menu (open, reload plugin, replace, remove; the chain button: add, effects window, single view); Recall Safe for mixes and outputs (right-click; a scene leaves them as they are, marked SAFE).

- Mixer: strip widths by dragging their right edge (double-click: usual width; “Reset all strip widths”), fader height and “Hide idle sources” in the “…” menu, mixes reordered by dragging their icon onto another mix.

- Mixer: drag a source by its icon onto another mix to move it there (Ctrl: copy).

- Mixer: REAPER export and import in the “…” menu (mixes as folder tracks with their sources, chains and outputs; as a track template or a project). Service: `export-mixer <file> [project]`, `import-mixer <file>`.

- Safety mute as on the Mac (on by default, +6 dBFS): an output whose level goes over the limit goes silent at once; a banner in the main window and the mixer says which and why ("Let play again"), the output's strip shows "Safety mute". CLI: `masterchain safety on|off|limit <dBFS>|release`.

- Mixer meters as on the Mac: peak (held) and RMS per side, the loudness meter (EBU R 128, momentary line, short-term bar) and the short-term LUFS under each strip's level – for sources, mixes and outputs.

- Mixer: a mix can be docked on the mixer's left (pin in its strip): it stays in view while the others scroll.

- Mixer: post-fader chains as on the Mac (`mixpost:<mix>` after a mix's volume, `post:<pair>` after an output's volume; in scenes as the Mac keeps them): "Post" / "Post n" in mix and output strips, "Post-fader effects…" in their context menus, `masterchain add mixpost:<ID>|post:<n> …`.

- Mixer: mute groups and fader links as on the Mac – a mute group's button in each member's strip mutes them all; linked mixes' faders move together (joining, a mix takes the others' level); "Groups" in a mix's context menu; group matrices in the Matrix tab.

- Mixer logic as on the Mac: everything plays through mixes. The main capture's own sum plays nowhere; "Everything else" (what plays in no mix of its own) is a source in one mix at least, and there is always a mix (the first plays on all outputs). Applications that start playing without a rule arrive – once per launch – in the mixes chosen for new applications; rules leave an application out of MasterChain (straight to the system output) or put it into a mix (older rules to an output are taken over as the mix playing there). Sources' chains and input gains (with polarity) run in the engine; mixes can play into other mixes (nested, no loops).
- Mixer window with tabs Mixer, Matrix, Effects, Graph, Rules: source strips (input gain knob, Ø, FX list, pan, mute/solo/fader link, fader with meters), "Add source" (running applications, every input channel, input pairs), mix strips (fold, new-applications tray, Everything-else mark, FX list, pan, mute/solo, fader with meters, outputs and nested mixes), the outputs as strips; input matrix (new applications, everything else, sources × mixes) and output matrix (mix sides × channels and × mixes, linked or single points, ⇄); the effects of the strip last touched; a graph of sources, mixes and outputs (drag to connect, double-click for effects); rules and defaults for new applications.

- Mixer window (toolbar "Mixer", `masterchain mixer`): one group per mix with source strips (pan, mute, solo, fader), "Add source" (playing applications, inputs 1/2), the mix strip (name, outputs, FX, pan, mute, solo, fader). A mix's FX window edits its chain like an output's. CLI: `masterchain mix add|remove|source|volume|mute|output`, `masterchain add mix:<ID> …`.

- Input mixer in the engine and service: mixes from the Mac scene are loaded and saved, applications get their own MasterChain sinks, hardware inputs come from the default source, mix chains run in the engine.

- No landscape behind the windows any more: the window is transparent, the desktop shows
  through a dark tint (as opaque as set under Setup → Opacity), the glass panels are
  translucent over it.

- Effects window closer to the Mac's: heading “Effect chain of an output pair · Outputs 1/2” with
  the outputs as a segmented control, the output's fader with mute and its meters, the chain with
  power buttons and type icons per effect, “Bypassed” in red, a gain staging toggle, “Add an
  effect (or double-click here)”, double-click/right-click on the empty space, and Add/−/↑/↓
  below; the detail with the header of the Mac (name, author, presets, Interface | Controls |
  Both for every plugin, own window, file folder, the path), gain staging knobs (In, Dry/Wet,
  Out), and the EQ's curve.

- Main window closer to the Mac's menu: a switch to start/stop, “Scene:” menu (with the scenes
  folder), “Redirect from” (system output or only applications sent by rules), the toolbar of
  icon buttons (Effects, Racks, Rules, effect browser, Setup with backup and look), “Outputs: <n>
  channels” with the interfaces, pair cards with routing, mute, volume in % and meters (where
  the pair plays below), effects as compact lines or a list with power buttons.

- MIDI remote control over JACK: a client “MasterChain MIDI” (control in, feedback out for motor
  faders and LEDs), controls learned onto OSC addresses as on the Mac and kept in the same file
  (`MIDI controls.cson`): `masterchain remote midi on|off | input|output [<port>] |
  learn <address> | forget <address> | controls`.

- `masterchain://` URLs as on the Mac (scene, chain, bypass, effects, rack, menu/overview, start,
  stop, toggle, quit): `masterchain <url>`; `resources/masterchain.desktop` registers the
  scheme (`xdg-mime default masterchain.desktop x-scheme-handler/masterchain`).

- Remote control over OSC in the background service, with the Mac's commands and feedback
  (REAPER's addresses and `/masterchain/…`): volume, mute, chain bypass, effect bypass and
  dry/wet, chains and scenes by name; tracks are the output pairs (track 1 = master = 1/2).
  `masterchain remote osc on|off | port <n> | feedback [<host>] <port> | pattern [<file>]`;
  kept under `remote.osc` in the settings, as on the Mac.

- The interface of the UI prototype (egui-ui) on the real app: Geist and Phosphor icons, the
  landscape with glass panels; the main window laid out like the Mac's menu bar panel (scene,
  outputs as rows with mute, volume and meters, effects per output, messages), the FX window like
  the Mac's effects window (outputs as tabs, the output's fader, the chain, the selected effect).
- Fixed: saving a scene that came from the Mac dropped its parts, settings, overview and channel
  names; they are kept now (as its mixer and windows already were).
- Tests: chains, scenes and preset libraries through real files (save, load, save over, Mac
  scenes, broken files).

- The shared engine measures loudness (EBU R 128) per output pair and mix (no display in the
  Linux app yet).
- The app's window code (`app/src/ui/`: main view, rules, browser, presets, LV2 windows, chain
  views, JSFX graphics) and the service (`app/src/service/`: commands, effects, JSFX graphics)
  split by subject instead of two files of 2,350 and 1,630 lines.

## 1.6 – 2026-11-25 (`rust-foundation`)

- Dry/wet per effect (from chains and scenes made on the Mac; no control for it in the Linux
  app yet), with the dry signal following the effect's latency – in the shared engine.

## 1.5 – 2026-11-25 (`rust-foundation`)

- Aux outputs (a pair following another, after its chain) are gone – the same as on the Mac,
  where the input mixes and the stereo mix have chains of their own now. A pair's "Follows"
  choice is no longer there; scenes that had pairs following others load with each pair on its
  own (with its own routing and chain).

## 1.2 – 2026-11-24 (`rust-foundation`)

- The app runs on the shared engine (crate `engine`) that the macOS version uses too: routing
  per channel, the chains with gain staging, meters and loudness, automatic gain compensation,
  aux outputs, volume – in the same order as on the Mac.
- Shared test files for scenes, chains and preset libraries (`Tests/Fixtures`), read by the Rust
  and the Swift tests.

## 0.1.0 – 2026-11-19

### Audio and outputs

- JACK engine with an effect chain per output pair; MasterChain becomes PipeWire's default
  output, but only once its outputs play to the system output.
- Outputs as pairs with their own destination: 1/2 on the system output, more pairs on any
  device's channel pairs, reconnected without interruption. By default a pair for every channel
  pair of the system's interface; options for only the main output or a fixed main output.
- MasterChain stays the default output, moves playing applications to it and follows a newly
  chosen default card.
- Rules that route applications to outputs.
- The shared core in Rust: routing, mixer, volume, EQ, chains, scenes.

### Effects

- The 10-band EQ, JSFX (ysfx, with graphics and `gfx_showmenu` menus), LV2 (lilv, presets,
  plugin windows for X11, external and GTK 2/3 UIs) and CLAP (with their state and plugin
  windows).
- Presets in REAPER's RPL format for JSFX and the EQ, like on the Mac.
- Effects can run in their own process: a crashing effect passes its audio through and can be
  restarted.
- Effect browser like REAPER's Add FX; FX window per pair like REAPER's; chain presets.

### Application

- Background service with a control socket; main, rack and effect windows as clients; command
  line; systemd user unit.
- Mixer layout like REAPER (channel strips with FX list, routing, fader, meters, mute, name).
- Glass appearance or classic look, adjustable window opacity; Inter as the interface font.
- Configuration as CSON (via cson_edit); the setup is saved every 30 s at most and on quit.
