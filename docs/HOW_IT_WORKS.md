# How it works

The audio path, its latency, and the files MasterChain keeps. The code layout is in [ARCHITECTURE.md](ARCHITECTURE.md) and [CODE_MAP.md](CODE_MAP.md).

```
 Apps ──► Core Audio ──► process tap (global, stereo) ──┐
                         original output muted          │
                                                        ▼
                         private aggregate device = audio interface + tap
                                                        │  IOProc: per-channel routing
                                                        ▼
                         interface: out 1 = L, out 2 = R, out 3 = L, out 4 = R, …
```

1. A **process tap** (`CATapDescription`, macOS 14.2+) captures what the apps play to the
   system output device, taken directly from that device's output stream, without a stereo
   mixdown. (A mixdown would average a multichannel device's channels and, on a 4-channel
   interface, cost 6 dB.) MasterChain itself is excluded. When you change the system output
   device, MasterChain follows it.
2. While the tap runs, the **apps' original output is muted** (`mutedWhenTapped`). This way
   nothing plays twice or delayed on 1/2.
3. A **private aggregate device** made of the interface and the tap provides the tap as an
   input. A real-time callback writes L, R or L+R to each output, runs each pair's effect
   chain in stereo, and then applies the pair's volume. The EQ uses one peaking filter per
   band (RBJ Audio EQ Cookbook). The callback runs without memory allocations and never waits
   for a lock: new chains and settings are handed to the audio thread with a `trylock`, so
   editing can't cause dropouts.

The aggregate device is private, so it never shows up in any device list. macOS removes it
automatically when you quit the app.

## Latency

Going through the tap adds about one extra audio buffer. With common buffer sizes, that is a
few milliseconds. This is fine for listening to music, watching videos and monitoring. If you
play live through a DAW, route to the outputs directly in the DAW instead.

## Why not a virtual audio device?

A virtual audio driver (like BlackHole) would not lower the latency. The app would still have
to read from the virtual device and write to the real interface. A driver also needs admin
rights to install and a restart of the audio system, and signing and notarizing it is more
work. The process tap needs none of that.

## Settings and state files

In `~/Library/Application Support/MasterChain`, CSON files to read and edit by hand – read at
launch, written a few seconds after a change of a setting and at most every 30 seconds for the current scene, at once when MasterChain quits or goes to the background (updated in place, so your comments and layout stay),
read again when you save one in an editor (what MasterChain reads live takes effect at once, the
rest at the next launch):

| File | What it holds |
|---|---|
| `settings.cson` | How MasterChain behaves: `general`, `audio`, `routing`, `display`, `effects` (plugin folders …), `chains`, `scenes`, `rules`, `remote`, `launch` (the scene and the chains MasterChain starts with) |
| `current.mcscene` | What plays now, as a scene: routing, volumes, chains, the mixer (with where new applications go, the docked mix, the sources' polarity), colors, windows, overview, channel names, where its outputs play (`outputs`), and what MasterChain notes beside it (`state`: the mixer's layout, the scene loaded, markers). Edit it, or open it in the Finder like any scene |
| `scenes/*.mcscene` | Scenes (CSON; the extension lets the Finder open them in MasterChain) |
| `plugin-states/` | Plugins' own states, which can't be read: an Audio Unit's as `.aupreset` (a property list), a JSFX's `@serialize` data as `.jsfxdata` – named by plugin and content, shared by every file that uses them |

Chains – in `current.mcscene` and in scenes – are readable: each effect with its plugin, gains, dry/wet
and its changed parameters as `params` – a JSFX's sliders `[{ slider: 3, name: "Threshold (dB)",
value: -12 }]`, an Audio Unit's parameters that differ from its defaults `[{ id: "gain", name:
"Gain", value: -3 }]`, a CLAP effect's values `[{ id: 7, name: "Drive", value: 0.25 }]`. The `params` count over the plugin's saved state: change a value and save,
and it is used. The
plugin's opaque state is a reference (`state: "plugin-states/Luftikus-3f9a2c41.aupreset"`).

```
# settings.cson
version: 3
audio: {
  buffer_frames: 128
  safety_limit_db: -0.3
}
remote: {
  osc: { enabled: true, port: 8000 }
}

```

**Scenes name no hardware.** MasterChain plays on outputs of its own ("MasterChain Combined"):
a scene's routing, volumes and chains are for those. Which interface and channel each of them
plays on is this Mac's choice (Settings → Audio, in `settings.cson`). A scene notes where its
outputs played – `outputs: [{ device: "Scarlett 2i2", channel: 0 }, …]`, per output pair, the
same as a Linux scene's – and loaded on other hardware, an output that plays on no interface there
goes on the interface of that name if it is connected; what can't be placed is named, to put on an
interface in Settings → Audio. Outputs already on an interface stay where this Mac has them.

Where each setting goes is declared next to the state it belongs to (`settingFields` in
`Model/RouterState.swift`, `System/RemoteControl.swift`). A `settings.cson` of another format
is neither read nor changed. A scene saved with all its parts holds the whole state: its part
*All other settings* is everything of `settings.cson` that no other part holds; loading it offers
to restart MasterChain for the settings read at launch.

## Backup: MasterChain on another computer

Settings → Advanced → *Back up everything…* packs one file (`.tar.xz`, LZMA – `tar -xJf` unpacks
it anywhere): the folder above (settings, current state, scenes, chains, presets, plugin states)
and the plugins they use, as the system you choose runs them – for a Mac the Audio Units
(`.component`; AUv3 come with their app and are listed as missing), the CLAP effects (`.clap`)
and the JSFX with what they import, for Linux the JSFX (a Mac's CLAP builds don't run there). `backup.cson` in it lists what is in it and what isn't.
*Restore a backup…* on the other Mac puts the folder in place (yours is kept beside it), installs
the Audio Units into ~/Library/Audio/Plug-Ins/Components, the CLAP effects into
~/Library/Audio/Plug-Ins/CLAP and the JSFX into your JSFX folder
(plugins you have stay), changes the JSFX paths in the files to where they are now, and restarts.
