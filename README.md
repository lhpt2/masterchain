# MasterChain

*Formerly MultiStereo.*

[![CI](https://github.com/lhpt2/mac-multistereo/actions/workflows/ci.yml/badge.svg)](https://github.com/lhpt2/mac-multistereo/actions/workflows/ci.yml)

**Play your Mac's stereo mix on several outputs of an audio interface at the same time.**

> This is the **`minimal`** branch: routing, volume and the built-in 10-band EQ, without JSFX
> plugin support and without third-party code. The full version is on `main`.

MasterChain is a small macOS menu bar app. It takes everything your Mac plays (music,
browser, videos, system sounds) and routes it freely to the outputs of an audio interface. A
typical case: an interface with 4 outputs should play **the same stereo signal on 1/2 and
3/4**, e.g. for studio monitors and a headphone amp, or for two pairs of speakers.

macOS can't do this on its own. The *Multi-Output Devices* in Audio MIDI Setup only combine
*different* devices, not several channel pairs of the *same* device.

The app is available in English and German. It follows the system language.

## Features

- For **every output** of the interface, you choose what plays there: **Off**, **L**, **R** or
  **L+R** (mono sum)
- **Presets**: stereo on all pairs (1=L, 2=R, 3=L, 4=R …), only 1/2, mono on all, all off
- Channel names come from the driver when it reports them (e.g. "3: Line Out 3")
- **Volume per output pair** (1/2, 3/4, …) with mute. Changes take effect immediately, without
  dropouts
- **Volume keys**: optionally, the keyboard volume keys control MasterChain instead of the
  system volume. You choose which pairs follow the keys (e.g. only 3/4). An on-screen display
  shows the level. Option+Shift gives fine steps, like in macOS
- **Effects window in REAPER style**: the chain on the left, the selected effect on the right
- **Effect chain per output pair**: up to 8 effects in series, each can be bypassed or
  reordered. For example, 1/2 without effects and 3/4 with a bass-boost EQ for a subwoofer
- **Built-in 10-band graphic EQ** (31 Hz – 16 kHz, ±12 dB, adjustable Q per band, preamp) with named profiles that
  can be shared between chains. The editor shows the frequency response and has curve presets
- **Gain staging** (optional): input and output gain per effect (±24 dB) with peak meters,
  to drive an effect at the level it expects and match the level afterwards
- **Automatic gain compensation** per chain: the chain's output is kept as loud as its input
  (RMS over a few seconds, slowly followed, ±24 dB, paused in silence). In gain staging, **Match**
  sets an effect's output gain once so it is as loud as its input
- **Bypass a whole chain** per pair with one click, right in the menu (power button), without
  losing the effects' own on/off settings
- Routing, volume and effect chains are saved **per audio interface**
- If you unplug the interface, the app stops. Plug it back in and it resumes
- Optional launch at login
- **No driver, no kernel extension, no reboot**. It is a regular app that you delete like any
  other

## Requirements

- macOS **14.2 (Sonoma)** or later
- To build: Xcode 15.2 or later, or the Command Line Tools (`xcode-select --install`)

## Installation

There is no prebuilt release yet. Build the app from source:

```bash
git clone https://github.com/lhpt2/mac-multistereo.git
```
```bash
cd mac-multistereo
```
```bash
./build-app.sh
```
```bash
open build/MasterChain.app
```

You can copy the app to `/Applications` if you like. You need to do this for "Launch at
login" to work reliably:

```bash
cp -R build/MasterChain.app /Applications/
```

On first launch, macOS asks for the **"System Audio Recording"** permission. Allow it.
Without it, the app only receives silence. You can change it later under
*System Settings → Privacy & Security → Screen & System Audio Recording*.

If you enable **Control with volume keys**, macOS also asks for the **Accessibility**
permission. MasterChain needs it to intercept the volume keys. It reads no other keys.

> **Note:** For ad-hoc signed apps, macOS ties these permissions to the exact build. After
> rebuilding the app, you may have to remove MasterChain from the list under *Accessibility*
> (and *Screen & System Audio Recording*) and allow it again.

> The app is only ad-hoc signed, not notarized. If you download a build made by someone else,
> Gatekeeper blocks it at first. Right-click the app and choose *Open*. This does not happen
> when you build it yourself.

> **Renamed from MultiStereo:** on the first launch, MasterChain takes over MultiStereo's
> settings, saved chains, presets and window positions. macOS treats it as a new app, though:
> allow *System Audio Recording* (and *Accessibility*, for the volume keys) again, and remove the
> old MultiStereo entries from those lists and from login items.

## Usage

1. Click the speaker icon in the menu bar.
2. Choose your audio interface under **Output**.
3. In the **Outputs** list, pick a source for each channel, or choose a **preset**.
4. Set the **volume** per pair. With the keyboard button next to a slider, you choose whether
   that pair follows the volume keys.
5. Optionally, click a pair under **Effects** to open the effects editor. Add effects to the
   pair's chain, reorder or bypass them, and select one to edit its settings.
6. Turn MasterChain on with the switch at the top right.

It works best if you also set the same interface as the output device in System Settings.
Then system audio and MasterChain share the same clock. This is not required, though.

### Volume keys

With **Control with volume keys** enabled, MasterChain intercepts the volume up, down and mute
keys while it is playing, and changes only the pairs whose keyboard button is on. The system
volume stays untouched. If MasterChain is off, or no pair follows the keys, the keys work as
usual.

## How it works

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

### Latency

Going through the tap adds about one extra audio buffer. With common buffer sizes, that is a
few milliseconds. This is fine for listening to music, watching videos and monitoring. If you
play live through a DAW, route to the outputs directly in the DAW instead.

### Why not a virtual audio device?

A virtual audio driver (like BlackHole) would not lower the latency. The app would still have
to read from the virtual device and write to the real interface. A driver also needs admin
rights to install and a restart of the audio system, and signing and notarizing it is more
work. The process tap needs none of that.

## Known limitations

- If the interface also has inputs, the app assumes the last two input channels of the
  aggregate are the tap. This is how Core Audio orders them.
- The app always captures the **whole** system mix. Routing individual apps separately is not
  supported (yet).
- The volume keys are intercepted with an event tap. Keyboards or remotes that send volume
  commands in a different way (e.g. some Bluetooth headsets) are not covered.

## Development

```
Sources/
  MasterChainCore/   platform-independent logic: routing, mixer, presets (unit tested)
  MasterChain/       macOS app: Core Audio (tap, aggregate, IOProc) and SwiftUI menu
Tests/
  MasterChainCoreTests/
Resources/
  Info.plist         app metadata incl. NSAudioCaptureUsageDescription
  en.lproj, de.lproj localizations (Localizable.strings, InfoPlist.strings)
build-app.sh         builds build/MasterChain.app
```

Run the tests:

```bash
swift test
```

The tests cover the real-time mixer: duplicating to several pairs, mono sum, per-channel gain,
silent channels, multiple output buffers and short input. They also cover the tap channel
mapping, the presets, saving/loading the routing, the volume logic (gain curve, key steps,
mute, which pairs follow the keys), the EQ (filter response at and away from the band
center, processing of real signals, stability near Nyquist, profile storage), and the effect
chains (reordering, storage, migration). The Core Audio part (tap, aggregate device) has
to be tested on real hardware. GitHub Actions runs `swift test` and builds the app on every
push.

### Adding a language

The English source strings are the keys. To add a language, create
`Resources/<language>.lproj/` containing `Localizable.strings` and `InfoPlist.strings` (copy
the German files as a template). Then add the language code to `CFBundleLocalizations` in
`Resources/Info.plist`.

Contributions, bug reports and ideas are welcome, as issues or pull requests.

## License

[GPL-3.0](LICENSE)
