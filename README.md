<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/masterchain_banner_dark.svg">
    <img src="docs/masterchain_banner.svg" alt="MasterChain" width="640">
  </picture>
</p>

[![CI](https://github.com/lhpt2/masterchain/actions/workflows/ci.yml/badge.svg)](https://github.com/lhpt2/masterchain/actions/workflows/ci.yml)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
![Platform: macOS 14.2+](https://img.shields.io/badge/platform-macOS%2014.2%2B-lightgrey.svg)

**Play your Mac's audio on several outputs of an audio interface at once – with mixes, routing
and effect chains.**

MasterChain is a macOS menu bar app. It takes everything your Mac plays (music, browser, videos,
system sounds) and routes it freely to the outputs of an audio interface – for example the same
stereo signal on outputs 1/2 and 3/4 for studio monitors and a headphone amp. macOS can't do
this on its own: Multi-Output Devices only combine *different* devices, not several channel
pairs of the same one.

No driver, no kernel extension, no reboot: it is a regular app that you delete like any other.
It is available in English and German.

<p align="center">
  <img src="docs/images/overview.png" alt="The overview: effect columns on top, the mixer below" width="900">
</p>

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/images/mixer.png" alt="The mixer"><br><sub><b>Mixer</b> – mixes, their sources and the output pairs, each with its effects and fader.</sub></td>
    <td width="50%"><img src="docs/images/effects.png" alt="The effects window"><br><sub><b>Effects</b> – an output's chain, here a JSFX equalizer with its own graphics.</sub></td>
  </tr>
  <tr>
    <td valign="top"><img src="docs/images/matrix.png" alt="The routing matrix"><br><sub><b>Matrix</b> – apps and inputs into mixes, mixes onto outputs, mute groups and fader links.</sub></td>
    <td valign="top"><img src="docs/images/menubar.png" alt="The menu bar menu" width="60%"><br><sub><b>Menu bar</b> – scenes, outputs and their levels, and the post-fader effects at a glance.</sub></td>
  </tr>
</table>

## Features

- **Output matrix** – route the stereo mix and your mixes to any output (L, R, L+R, swapped,
  point by point), with volume and mute per output pair
- **Input mixer** – make mixes of running applications, interface inputs and virtual
  MasterChain devices; rules put applications into mixes automatically
- **Effect chains** on every output pair, mix and source: built-in 10-band EQ, JSFX plugins,
  Audio Units and CLAP effects, with gain staging, dry/wet and automatic gain compensation
- **Scenes** – save and recall the whole setup, including windows; chains and presets in
  REAPER's formats (`.RfxChain`, `.rpl`)
- **Views** – mixer, rack, effects window, routing graph and matrix, all reachable from the menu bar
- **Volume keys** control chosen output pairs instead of the system volume
- **Remote control** via OSC (REAPER-compatible) and MIDI, plus a `masterchain` command-line tool
- **Backup** of settings and plugins to move MasterChain to another Mac

JSFX plugins that work well in MasterChain, for example:

- [Tukan Studios plugins](https://github.com/TukanStudios/TUKAN_STUDIOS_PLUGINS) – compressors, EQs, reverbs and more
- [ReEQ](https://github.com/Justin-Johnson/ReJJ) – a parametric EQ with a spectrum analyzer
- [luneo's REAPository](https://codeberg.org/luneo/luneo_reapository) – among others a loudness meter

With REAPER, the easiest way is [ReaPack](https://reapack.com): add the plugin's repository there and install them, and MasterChain finds them too. Otherwise put them in REAPER's Effects folder (`~/Library/Application Support/REAPER/Effects`, searched by default) or add their folder under Settings → Effects → JSFX.

### Surround (5.1, 7.1)

MasterChain's devices – "MasterChain System" among them – have as many channels as the device
they are made on, and applications play surround only to a device with enough channels. On a
Mac without such a device they are stereo. For surround, install a virtual multichannel device
such as [BlackHole 16ch](https://github.com/ExistentialAudio/BlackHole) and choose it under
Settings → Audio → **Made on**.

Best use a device of its own for this that nothing else plays to: what plays to it counts as
playing to "MasterChain System". `Tools/build-base-device.sh` builds and
installs such a BlackHole of its own ("MasterChainBase 16ch"; `--channels`, `--name`,
`--uninstall`), next to the BlackHole 16ch you record with.

## Editions

| Edition | What it has |
|---|---|
| **Full** | everything: EQ, JSFX, Audio Units, CLAP, multichannel mixes, separate clock interface |
| **Basic** | EQ, JSFX and Audio Units, mixer and rack – no CLAP, multichannel or separate clock interface |
| **Minimal** | menu bar and built-in EQ only – no plugins, rack or mixer |

Chains and scenes load in every edition; effects an edition lacks pass audio through. Details
in [docs/BUILDING.md](docs/BUILDING.md).

## Requirements

- macOS **14.2 (Sonoma)** or later
- To build: Xcode 15.2+ or the Command Line Tools (`xcode-select --install`), and
  [Rust](https://rustup.rs)

## Installation

### Homebrew

```bash
brew install --cask lhpt2/tap/masterchain
```

This installs the release download (Apple silicon and Intel) in `/Applications` and the
`masterchain` command. Later versions come with `brew upgrade --cask masterchain`;
`brew uninstall --cask masterchain` removes the app (`--zap` its settings and caches too).

### From source

This builds MasterChain from source and installs it in `/Applications`:

```bash
curl -fsSL https://raw.githubusercontent.com/lhpt2/masterchain/main/install.sh | bash
```

Another edition: append `-s -- --variant basic` (or `minimal`).

Or clone it and build with `make` (it needs the Command Line Tools and
[Rust](https://rustup.rs); the submodules are fetched by the build):

```bash
git clone https://github.com/lhpt2/masterchain.git
cd masterchain
make install
```

| Command | What it does |
|---|---|
| `make` | builds `build/MasterChain.app` |
| `make install` / `make uninstall` | installs it in `/Applications` with the `masterchain` command, or removes both |
| `make run` | builds and opens the app |
| `make test` | runs the Rust and Swift tests |
| `make EDITION=basic` | another edition (`full`, `basic`, `minimal`; also with `install`) |
| `make DEBUG=1` | a quicker debug build |
| `make help` | all targets and options |

All build options are in [docs/BUILDING.md](docs/BUILDING.md).

On first launch, allow **System Audio Recording** (otherwise MasterChain receives silence). The
volume-key feature also needs **Accessibility**. Ad-hoc signed builds may need these permissions
granted again after a rebuild; a build downloaded from someone else must be opened with
right-click → *Open* the first time.

> **Coming from MultiStereo?** Settings, chains and presets are taken over on first launch.
> Grant the permissions again and remove the old MultiStereo entries.

## Quick start

1. Click the speaker icon in the menu bar.
2. Choose your audio interface under **Output**.
3. Pick a source for each output, or choose a **preset**.
4. Set the volume per pair; optionally add effects under **Effects**.
5. Turn MasterChain on with the switch at the top right.

## Documentation

- [User guide](docs/USER_GUIDE.md) – every feature in detail
- [How it works](docs/HOW_IT_WORKS.md) – audio path, latency, settings and state files, backup
- [Building and development](docs/BUILDING.md) – build commands, editions, tests, translations
- [Own aggregate](docs/OWN_AGGREGATE.md) – MasterChain's own output combination
- [Architecture](docs/ARCHITECTURE.md) and [code map](docs/CODE_MAP.md)
- [Changelog](CHANGELOG.md)

## Known limitations

- Keep the **system output** on the interface itself, not on an aggregate device (MasterChain
  would get silence; the menu warns and offers a fix).
- Applications whose audio comes from a helper process with another bundle ID (e.g. Safari's
  web content) can't be captured on their own.
- Volume keys from some Bluetooth headsets or remotes are not intercepted.
- The tap adds about one audio buffer of latency – fine for listening, not for live playing.

## Contributing

Bug reports, ideas and pull requests are welcome – please open an
[issue](https://github.com/lhpt2/masterchain/issues) first for larger changes. See
[docs/BUILDING.md](docs/BUILDING.md) for building and running the tests (`make test`). Security problems: please report them privately, see [SECURITY.md](SECURITY.md).

## License

MasterChain is licensed under the [GPL-3.0](LICENSE).
The modue plugin is in its own repository, [lhpt2/masterchain-modue](https://github.com/lhpt2/masterchain-modue) (MIT-licensed).

Bundled third-party code (licenses are copied into the app under
`Contents/Resources/ThirdPartyLicenses`):

- [ysfx](https://github.com/JoepVanlier/ysfx): Apache-2.0
- [WDL / EEL2](https://www.cockos.com/wdl/) (part of ysfx), LICE and SWELL: zlib license
- [dr_libs](https://github.com/mackron/dr_libs) (part of ysfx): public domain or MIT-0
- [stb](https://github.com/nothings/stb) image loaders (part of ysfx): public domain or MIT
