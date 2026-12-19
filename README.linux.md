# MasterChain for Linux

Routes the system's stereo output to several outputs of an audio interface, each pair with its
own effect chain. Rust + egui, runs as a JACK client on PipeWire (pipewire-jack).

This branch holds only the Linux version. The macOS app (Swift) lives on the branches `main`
(Basic), `jsfx-graphics` (Graphics), `au_support` (Full) and `minimal`; scene and chain files
are shared between both.

While running, MasterChain adds a virtual output **“MasterChain Input”** and makes it the
default output, so every application plays to it. Its monitor feeds MasterChain, which runs
each pair's effect chain and plays to the selected interface's outputs. Quitting gives the
default output back.

Effects: the built-in 10-band EQ, JSFX (via ysfx) with their own graphics – drawn by the
background service and shown in the FX window or rack – or as sliders, and LV2 effects (via
lilv; their controls as sliders, switches and choices). The browser (`masterchain browser`, or
"+" → Browse effects…) lists them all (JSFX, CLAP, LV2) by kind and folder/class/feature, with search; FX chains too.

CLAP effects are found in `$CLAP_PATH`, `~/.clap`, `/usr/lib/clap` and `/usr/local/lib/clap`.
Their parameters are offered as sliders and choices; their whole state (CLAP state extension)
is saved with scenes and chains as well. Their own windows ("Plugin window") are shown by the
background service, which runs the plugins (CLAP needs that), on a CLAP main thread with
timers and file-descriptor support as Linux plugins expect.

LV2 plugins with their own window open it with "Plugin window" in the FX window or rack.
X11 windows (DPF, x42, LSP, …) and external ones are shown by the window process; GTK 2/3
windows (Calf, Guitarix, eq10q, …) by a small helper process each (`masterchain lv2-ui`),
through suil. Either way they talk to the plugin in the background service through its
control values (meters included). Windows that need direct access to the plugin's memory,
and Qt windows, aren't supported; the controls are always available as sliders.

LV2 presets: the ones that come with a plugin and your own, saved as preset bundles in `~/.lv2`
(where Ardour, Carla and other hosts find them too). They hold control values.

Presets of the 10-band EQ and of JSFX are REAPER's, as on the Mac: the presets that come with a
JSFX (the `.rpl` next to it) and your own in REAPER's preset files (`js-<plugin>.ini`) – in
REAPER's `~/.config/REAPER/presets` if REAPER is set up, else `~/.local/share/masterchain/presets`;
both are read.

**Own process** (FX window, per effect; or `masterchain separate <output> <n> on|off`): the
plugin runs in a process of its own, like REAPER's bridging. If it crashes, only that effect
stops – its audio passes through, the rest of the chain and the service keep running – and
"Restart" starts it again. Audio goes through shared memory within the audio callback, so
there's no extra latency. Its window, graphics, menus and presets work as usual. The setting
is saved with scenes and chains.

FX chains (presets of a whole chain) are chosen, saved, renamed and deleted at the top of the FX
window; ✱ marks a chain changed since it was loaded or saved.
JSFX files are found in `~/.local/share/masterchain/jsfx` and REAPER's `~/.config/REAPER/Effects`.

Scenes (`~/.local/share/masterchain/scenes`) and chains (`…/FXChains`, REAPER FX chains) use the same files as
the macOS app; JSFX paths from a Mac are found again in the JSFX folders by their relative path.
Audio Units are kept in the files and pass audio through.

MasterChain's whole state – `~/.config/masterchain/settings.cson`, a scene: the current setup
and, under `allSettings`, the settings (outputs, rules, appearance) – is written as CSON (bare
keys, no commas) with
[cson_edit](https://github.com/lhpt2/cson_edit): edits by hand, comments and layout are kept when
MasterChain writes the files again; a saved scene holds the same, so it covers the whole state.
Scenes are CSON too (the same files as on the Mac).

## Outputs

Each output is a pair of channels with its own effect chain, routing, volume and meters,
playing to where you choose: **System output** – the device that was the default output
before MasterChain – or a device's channel pair (e.g. Scarlett 3/4).

By default (first start, or Outputs → "Set up outputs from defaults") there's an output for
every channel pair of the system's audio interface: 1/2 is the pair the system plays to by
default, then the rest of that device in order, then the interface's other sinks by name.
Outputs → Default outputs / Main output change that rule (only the main output; the main
output on a chosen device pair) – the result is always the same for the same devices.
"＋ Add output" adds one (the next free channel pair), ✕ removes one; the menu next to an
output's name changes where it plays.

MasterChain stays the system's default output: applications play into it, not straight to
the card – including those already playing when it starts. If another output is chosen as
the default (say, a sound card in the desktop's settings; PipeWire announces that, MasterChain
listens through `pactl subscribe`), it becomes the system output and MasterChain the default
again. On quit, applications get the card back. Changing where an output plays doesn't
interrupt the sound. Scenes from the Mac (one device, many channels) become one output per
channel pair of that device, the first on the system output.

## Background and windows

MasterChain runs as a background service (`masterchain daemon`, or the systemd user unit in
`masterchain.service`); the sound doesn't depend on any window. Windows open on demand and
can be closed again:

    masterchain                 main window (starts the service if needed)
    masterchain rack 3/4        all effects of output 3/4 side by side
    masterchain fx 3/4 [2]      FX window of 3/4: its chain on the left, the (second) effect on the right
    masterchain scene Live      masterchain chain 3/4 Vocal      masterchain bypass 3/4
    masterchain status | start | stop | quit | list scenes|chains|devices|outputs

The main window is a mixer like REAPER's: one strip per output pair with its FX list, routing,
fader and meters. Clicking an effect opens the pair's FX window; racks open from there too.

Appearance (View menu, or `masterchain appearance …`): **Glass** – translucent material, light
edges and capsule controls after macOS' Liquid Glass – or **Classic**; follows the system's
light/dark setting. **Transparent windows** lets the desktop show through (opacity adjustable;
needs a compositing desktop, which may also blur behind the windows, e.g. KDE).

## Install

From a checkout of the `linux` branch (Rust from https://rustup.rs needed):

    ./install-linux.sh --deps            # system libraries, release build to /usr/bin, menu entry and icon
    ./install-linux.sh --deps --service  # … and the background service with the session
    ./install-linux.sh --user            # for this user only (~/.local/bin, no sudo)

Without a checkout:

    curl -fsSL https://raw.githubusercontent.com/lhpt2/masterchain/linux/install-linux.sh | bash -s -- --deps

`./install-linux.sh --uninstall` removes it again (settings stay).

## Build

Needs the ysfx submodule and its dr_libs (not the rest of ysfx's submodules, which are only
for its own plugin):

    git submodule update --init ThirdParty/ysfx
    git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs

    sudo apt install libjack-jackd2-dev libfreetype-dev libfontconfig-dev liblilv-dev libsuil-dev pipewire-jack pulseaudio-utils   # Debian/Ubuntu
    cargo install --path app      # → ~/.cargo/bin/masterchain

Engine test against a running JACK server: `cargo test -p masterchain -- --ignored`.
