#!/usr/bin/env bash
# Sets the release tags (annotated) and pushes them. Run in a clone of the repository.
# From 1.9 on, a release is a branch release/<version> with a commit that sets the version
# (Cargo.toml, Info.plist, CHANGELOG); the tag is on that commit.
# Tags that exist on the right commit are left as they are; a tag on another commit is
# deleted (locally and on origin) and set anew on the commit listed here.
# From 4.1 on, the versions follow the history of the branch multichannel (each tag on its
# first-parent line), so some of their commits are merges into it.
set -euo pipefail

# --force: local tags that differ from origin's (older ones, set by hand) are replaced, not refused
git fetch --tags --force origin

tags=(
  "v1.0.1-jsfx-graphics 4775262 MasterChain 1.0.1 (Graphics)"
  "v1.0.1-main 716718f MasterChain 1.0.1 (Basic)"
  "v1.0.1-minimal 649a592 MasterChain 1.0.1 (Minimal)"
  "v1.0.2-au_support ceb8edb MasterChain 1.0.2 (Full)"
  "v0.1.1-linux bc1c925 MasterChain for Linux 0.1.1"
  "v1.2 2b8c769 MasterChain 1.2: Rust foundation without the Swift fallback"
  "v1.3 bad18b8 MasterChain 1.3: input mixer"
  "v1.3.1-firefox-tabs 82ae405 MasterChain 1.3.1: 1.3 with MasterChain devices and Firefox tabs"
  "v1.4 72f71f5 MasterChain 1.4: MasterChain devices in the main line, mixer improvements, fewer audio restarts"
  "v1.4.1-firefox-tabs a45fd59 MasterChain 1.4.1: 1.4 with the Firefox extension"
  "v1.5 208c9ea MasterChain 1.5: mixes and the stereo mix with chains of their own, aux outputs removed"
  "v1.5.1-firefox-tabs f4fe913 MasterChain 1.5.1: 1.5 with the Firefox extension"
  "v1.6 6e16d56 MasterChain 1.6: input and output routing, dry/wet with latency compensation, settings window, graph"
  "v1.6.1-firefox-tabs 1069131 MasterChain 1.6.1: 1.6 with the Firefox extension"
  "v1.6-au_support 31fc7d0 MasterChain 1.6 (Full) on the Rust foundation"
  "v1.6-jsfx-graphics 1938de2 MasterChain 1.6 (Graphics) on the Rust foundation"
  "v1.6-main 9b5cf29 MasterChain 1.6 (Basic) on the Rust foundation"
  "v1.0.2-minimal 8186fca MasterChain 1.0.2 (Minimal)"
  "v1.7 1264cc8 MasterChain 1.7: effects by drag and drop in the mixer, Audio Unit interfaces moving between places, scene parts, sample rate followed live"
  "v1.8 163d246 MasterChain 1.8: overview window, rules for applications, plugin windows alike across formats, interface or controls per place"
  "v1.8-au_support 9dac38e MasterChain 1.8 (Full) on the Rust foundation"
  "v1.8-jsfx-graphics 3d39253 MasterChain 1.8 (Graphics) on the Rust foundation"
  "v1.8-main d3db4a6 MasterChain 1.8 (Basic) on the Rust foundation"
  "v1.8.1-firefox-tabs a8e3f25 MasterChain 1.8.1: 1.8 with the Firefox extension"
  "v1.8.2-clap 933d943 MasterChain 1.8.2: 1.8 with CLAP effects on clack-host"
  "v1.9 94c1ec9 MasterChain 1.9: overview overlay, reloading plugins, overview and rack handling"
  "v1.10 50c1d0d MasterChain 1.10: Audio Unit interface scaling, combined interfaces, Quit in the Dock"
  "v1.11 76ca6d9 MasterChain 1.11: channel names, sample rate, effects moved and duplicated between chains, single views"
  "v1.12 e904449 MasterChain 1.12: audio first and real-time mode, output strips, JSFX scanner in the Rust foundation, observation"
  "v2.0 aeadb98 MasterChain 2.0: without the migration code of earlier versions (breaking), editions as a build option"
  "v2.1 7221036 MasterChain 2.1: remote control (OSC, MIDI, MIDI learn), REAPER preset libraries"
  "v3.0 5f8a133 MasterChain 3.0: files as CSON in new formats (breaking), scenes hold the whole state, Linux reads the chains the Mac writes"
  "v3.1 90d0a1b MasterChain 3.1: CLAP effects in the main line (Full)"
  "v3.2 f69a872 MasterChain 3.2: cson_edit from crates.io, current.mcscene, masterchain-convert"
  "v3.2.1 4db79d5 MasterChain 3.2.1: CLAP presets, JSFX presets of plugins that set their own sliders"
  "v3.3 44c6869 MasterChain 3.3: MIDI learn on controls, operating safety, delay compensation, interfaces on any USB port"
  "v3.3.1 8e6c830 MasterChain 3.3.1: JSFX state with file_avail, buffer sizes 1024/2048, MasterChain devices not made anew"
  "v3.4 0abbe95 MasterChain 3.4: outgoing level under the faders, chain for all other applications, no freeze with JSFX menus"
  "v3.5 8148b04 MasterChain 3.5: delay compensation per interface and output, clock priority, output volume on the interface"
  "v3.6 e447e23 MasterChain 3.6: brickwall limiter, post-fader effects per output, LUFS/RMS meters"
  "v3.7 23cfe60 MasterChain 3.7: menu effects view per output, silence while audio starts, fallback for combined interfaces"
  "v3.8 809aca0 MasterChain 3.8: meters on the fader scale, mute groups and fader links, Recall Safe"
  "v3.9 e864be9 MasterChain 3.9: Rules/Defaults, nested mixes, post-fader chains for mixes"
  "v3.10 eca441d MasterChain 3.10: effects tab in the mixer window"
  "v3.11 9993b1e MasterChain 3.11: load without audio restart, combined interfaces' Then add"
  "v3.12 a98e923 MasterChain 3.12: code: typed settings, dialogs out of the model, shared strip controls"
  "v3.13 e97c821 MasterChain 3.13: code: AudioPhase, Failover, DelayMath, combined interfaces in MasterChainCore"
  "v3.14 d229900 MasterChain 3.14: code: services in MasterChainCore, model files split by subject"
  "v3.15 e504d8b MasterChain 3.15: scene crossfade"
  "v4.0 55e6420 MasterChain 4.0: without the code for files of earlier versions (breaking)"
  "v4.1 1079bf9 MasterChain 4.1: Mixes fold, Linux backup, architecture docs, release tooling"
  "v5.0 2010c05 MasterChain 5.0: Chains and presets in REAPER's formats (own CLAP preset format removed – breaking), chain folders, CLAP windows"
  "v5.1 72cfe27 MasterChain 5.1: Interfaces' own volume, speaker buttons, mixes in the menu bar"
  "v5.2 fca0804 MasterChain 5.2: UI and build performance, mix on all outputs, own-aggregate probe"
  "v6.0 dd364df MasterChain 6.0: Own clock per interface: clock bridge, interfaces on their own clock (experimental)"
  "v6.1 f017a8b MasterChain 6.1: Delay compensation corrections, mute groups and fader links for sources and outputs, groups bar"
  "v7.0 45493c6 MasterChain 7.0: Overview with docked plugins, mixer and matrix (older saved views not loaded – breaking)"
  "v7.1 59a205a MasterChain 7.1: Own streams: uninterrupted (dis)connects, fallback stream, interface inputs, “MasterChain System”, on by default"
  "v8.0 a10f17e MasterChain 8.0: Multichannel: per-channel mix routing (earlier mix routing not read – breaking), surround sources and mixes"
  "v8.1 bb681b5 MasterChain 8.1: Multichannel strips, seamless audio restarts, strip marking"
  "v8.2 7fd5ebd MasterChain 8.2: Multichannel: stereo-output mixes, channels into other mixes"
  "v8.3 345534a MasterChain 8.3: Minimal edition and compile-time switches for single parts"
  "v8.4 8a932ca MasterChain 8.4: modue control decks (plugin 1.0.0), OSC and URL remote control extensions"
  "v8.5 1a13b52 MasterChain 8.5: multichannel sources choose their two channels in stereo mixes; faster release builds"
  "v8.5.1 541789d MasterChain 8.5.1: a Ko-fi link in About"
  "v8.6 494d54b MasterChain 8.6: the program logic in modules of its own and its rules tested in Core; release downloads and a Homebrew cask"
)

names=()
for entry in "${tags[@]}"; do
  read -r name commit message <<<"$entry"
  # A release with a branch release/<version> gets its tag on the latest commit of that branch.
  if tip=$(git rev-parse -q --verify "refs/remotes/origin/release/${name#v}^{commit}"); then
    commit=$(git rev-parse --short "$tip")
  fi
  if git rev-parse -q --verify "refs/tags/$name" >/dev/null; then
    if [ "$(git rev-parse "$name^{commit}")" = "$(git rev-parse "$commit^{commit}")" ]; then
      echo "exists:  $name ($(git rev-parse --short "$name^{commit}"))"
    else
      old=$(git rev-parse --short "$name^{commit}")
      git tag -d "$name" >/dev/null
      git push -q origin ":refs/tags/$name" || true
      git tag -a "$name" "$commit" -m "$message"
      echo "moved:   $name $old -> $commit"
    fi
  else
    git tag -a "$name" "$commit" -m "$message"
    echo "tagged:  $name -> $commit"
  fi
  names+=("$name")
done

git push origin "${names[@]}"
