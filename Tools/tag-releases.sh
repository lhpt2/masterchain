#!/usr/bin/env bash
# Sets the release tags (annotated) and pushes them. Run in a clone of the repository.
# From 1.9 on, a release is a branch release/<version> with a commit that sets the version
# (Cargo.toml, Info.plist, CHANGELOG); the tag is on that commit.
# Tags that exist on the right commit are left as they are (RETAG=1: set anew); a tag on another commit is
# deleted (locally and on origin) and set anew on the commit listed here.
# From 4.1 on, the versions follow the history of the branch multichannel (each tag on its
# first-parent line), so some of their commits are merges into it.
set -euo pipefail
# RETAG=1: set every tag anew, also those on the right commit (e.g. after changing the tagger:
# git config user.name / user.email).
RETAG=${RETAG:-}
echo "tagger: $(git config user.name) <$(git config user.email)>"

# --force: local tags that differ from origin's (older ones, set by hand) are replaced, not refused
git fetch --tags --force origin

tags=(
  "v0.1.0-linux b39b7bb MasterChain for Linux 0.1.0"
  "v1.0-au_support 8e5a233 MasterChain 1.0 (Full)"
  "v1.0-basic_jsfx b5aa8f1 MasterChain 1.0 (Basic)"
  "v1.0-jsfx-graphics 7b321b0 MasterChain 1.0 (Graphics)"
  "v1.0-minimal b49d9c1 MasterChain 1.0 (Minimal)"
  "v1.1-swift-fallback 8e2df9d MasterChain 1.1: Rust foundation with the Swift fallback"
  "v1.0.1-jsfx-graphics c44758a MasterChain 1.0.1 (Graphics)"
  "v1.0.1-main bd3db9a MasterChain 1.0.1 (Basic)"
  "v1.0.1-minimal 6a876ba MasterChain 1.0.1 (Minimal)"
  "v1.0.2-au_support d0caff3 MasterChain 1.0.2 (Full)"
  "v0.1.1-linux 339e245 MasterChain for Linux 0.1.1"
  "v1.2 d2a7689 MasterChain 1.2: Rust foundation without the Swift fallback"
  "v1.3 1b1b563 MasterChain 1.3: input mixer"
  "v1.3.1-firefox-tabs 806abb7 MasterChain 1.3.1: 1.3 with MasterChain devices and Firefox tabs"
  "v1.4 aaa771c MasterChain 1.4: MasterChain devices in the main line, mixer improvements, fewer audio restarts"
  "v1.4.1-firefox-tabs 2cf0341 MasterChain 1.4.1: 1.4 with the Firefox extension"
  "v1.5 9c24d7a MasterChain 1.5: mixes and the stereo mix with chains of their own, aux outputs removed"
  "v1.5.1-firefox-tabs 528d8ff MasterChain 1.5.1: 1.5 with the Firefox extension"
  "v1.6 55f0478 MasterChain 1.6: input and output routing, dry/wet with latency compensation, settings window, graph"
  "v1.6.1-firefox-tabs 342407d MasterChain 1.6.1: 1.6 with the Firefox extension"
  "v1.6-au_support f06595c MasterChain 1.6 (Full) on the Rust foundation"
  "v1.6-jsfx-graphics fcf071a MasterChain 1.6 (Graphics) on the Rust foundation"
  "v1.6-main 40e416d MasterChain 1.6 (Basic) on the Rust foundation"
  "v1.0.2-minimal c6fca87 MasterChain 1.0.2 (Minimal)"
  "v1.7 69f7058 MasterChain 1.7: effects by drag and drop in the mixer, Audio Unit interfaces moving between places, scene parts, sample rate followed live"
  "v1.8 2a14e5c MasterChain 1.8: overview window, rules for applications, plugin windows alike across formats, interface or controls per place"
  "v1.8-au_support ab0d689 MasterChain 1.8 (Full) on the Rust foundation"
  "v1.8-jsfx-graphics b4b4f44 MasterChain 1.8 (Graphics) on the Rust foundation"
  "v1.8-main e8a1220 MasterChain 1.8 (Basic) on the Rust foundation"
  "v1.8.1-firefox-tabs 4db2fa2 MasterChain 1.8.1: 1.8 with the Firefox extension"
  "v1.8.2-clap 60985fd MasterChain 1.8.2: 1.8 with CLAP effects on clack-host"
  "v1.9 4e844b7 MasterChain 1.9: overview overlay, reloading plugins, overview and rack handling"
  "v1.10 97ea3e8 MasterChain 1.10: Audio Unit interface scaling, combined interfaces, Quit in the Dock"
  "v1.11 5bd050a MasterChain 1.11: channel names, sample rate, effects moved and duplicated between chains, single views"
  "v1.12 4a258b9 MasterChain 1.12: audio first and real-time mode, output strips, JSFX scanner in the Rust foundation, observation"
  "v2.0 7b0f931 MasterChain 2.0: without the migration code of earlier versions (breaking), editions as a build option"
  "v2.1 d0918df MasterChain 2.1: remote control (OSC, MIDI, MIDI learn), REAPER preset libraries"
  "v3.0 6205bac MasterChain 3.0: files as CSON in new formats (breaking), scenes hold the whole state, Linux reads the chains the Mac writes"
  "v3.1 00b1d19 MasterChain 3.1: CLAP effects in the main line (Full)"
  "v3.2 deb7b2b MasterChain 3.2: cson_edit from crates.io, current.mcscene, masterchain-convert"
  "v3.2.1 e4723f5 MasterChain 3.2.1: CLAP presets, JSFX presets of plugins that set their own sliders"
  "v3.3 125a5dd MasterChain 3.3: MIDI learn on controls, operating safety, delay compensation, interfaces on any USB port"
  "v3.3.1 a5f528f MasterChain 3.3.1: JSFX state with file_avail, buffer sizes 1024/2048, MasterChain devices not made anew"
  "v3.4 7252f80 MasterChain 3.4: outgoing level under the faders, chain for all other applications, no freeze with JSFX menus"
  "v3.5 94bade5 MasterChain 3.5: delay compensation per interface and output, clock priority, output volume on the interface"
  "v3.6 068d51c MasterChain 3.6: brickwall limiter, post-fader effects per output, LUFS/RMS meters"
  "v3.7 2a3f398 MasterChain 3.7: menu effects view per output, silence while audio starts, fallback for combined interfaces"
  "v3.8 71d2416 MasterChain 3.8: meters on the fader scale, mute groups and fader links, Recall Safe"
  "v3.9 7201803 MasterChain 3.9: Rules/Defaults, nested mixes, post-fader chains for mixes"
  "v3.10 21dff3d MasterChain 3.10: effects tab in the mixer window"
  "v3.11 a0414a4 MasterChain 3.11: load without audio restart, combined interfaces' Then add"
  "v3.12 6d33e1c MasterChain 3.12: code: typed settings, dialogs out of the model, shared strip controls"
  "v3.13 6491be9 MasterChain 3.13: code: AudioPhase, Failover, DelayMath, combined interfaces in MasterChainCore"
  "v3.14 d8a0bdc MasterChain 3.14: code: services in MasterChainCore, model files split by subject"
  "v3.15 fa46533 MasterChain 3.15: scene crossfade"
  "v4.0 fa75182 MasterChain 4.0: without the code for files of earlier versions (breaking)"
  "v4.1 6a5f9fd MasterChain 4.1: Mixes fold, Linux backup, architecture docs, release tooling"
  "v5.0 cb310b6 MasterChain 5.0: Chains and presets in REAPER's formats (own CLAP preset format removed – breaking), chain folders, CLAP windows"
  "v5.1 a35085f MasterChain 5.1: Interfaces' own volume, speaker buttons, mixes in the menu bar"
  "v5.2 e3202e6 MasterChain 5.2: UI and build performance, mix on all outputs, own-aggregate probe"
  "v6.0 f51f2b6 MasterChain 6.0: Own clock per interface: clock bridge, interfaces on their own clock (experimental)"
  "v6.1 5d5ddc6 MasterChain 6.1: Delay compensation corrections, mute groups and fader links for sources and outputs, groups bar"
  "v7.0 6a26a32 MasterChain 7.0: Overview with docked plugins, mixer and matrix (older saved views not loaded – breaking)"
  "v7.1 4042ce2 MasterChain 7.1: Own streams: uninterrupted (dis)connects, fallback stream, interface inputs, “MasterChain System”, on by default"
  "v8.0 81e9994 MasterChain 8.0: Multichannel: per-channel mix routing (earlier mix routing not read – breaking), surround sources and mixes"
  "v8.1 f619e6c MasterChain 8.1: Multichannel strips, seamless audio restarts, strip marking"
  "v8.2 8dcc367 MasterChain 8.2: Multichannel: stereo-output mixes, channels into other mixes"
  "v8.3 efb34df MasterChain 8.3: Minimal edition and compile-time switches for single parts"
  "v8.4 a61f815 MasterChain 8.4: modue control decks (plugin 1.0.0), OSC and URL remote control extensions"
  "v8.5 f0b0964 MasterChain 8.5: multichannel sources choose their two channels in stereo mixes; faster release builds"
  "v8.5.1 67b531e MasterChain 8.5.1: a Ko-fi link in About"
  "v9.0 44402b0 MasterChain 9.0: the program logic in modules of its own and its rules tested in Core; release downloads and a Homebrew cask"
  "v9.1 d0dae31 MasterChain 9.1: JSFX plugins embedded in the mixer strips at their own size (like REAPER's mixer or track panel), mute groups beside the meters"
  "v9.1.1 54feb44 MasterChain 9.1.1: the minimal edition builds again"
  "v9.1.2 81da2a3 MasterChain 9.1.2: the mixer strips' + clickable again; the modue plugin in a repository of its own"
  "v9.2 ca574ef MasterChain 9.2: OSC for mixes and sources by number and name; fader links as VCA or mimic; output strips in any order; mono outputs play L; strips as many as channels play"
  "v9.3 28e32e7 MasterChain 9.3: mixer logic in Rust; smooth mix and source faders (dragged live, main thread freed); REAPER mixer export/import removed"
  "v9.4 6f24179 MasterChain 9.4: upmix of stereo to L/R/C/LFE (multiband center, crossover); mix down to stereo; captures follow their device and width; input gain on all channels; channel names in the matrix"
  "v9.4.1 13af15b MasterChain 9.4.1: output meters after the limiter, clip lamp only above 0 dBFS; link groups join as VCA; menu bar clip buttons readable; build for this Mac only fixed"
  "v9.5 f4fda258 MasterChain 9.5: faster mixer and overview (lazy strips, no relayout), spinner naming the view; volume keys group, overlay mute click and linked names; shorter output names; apps on MasterChain System's base device captured; build-base-device.sh for surround"
)

names=()
for entry in "${tags[@]}"; do
  read -r name commit message <<<"$entry"
  # A release with a branch release/<version> gets its tag on the latest commit of that branch.
  if tip=$(git rev-parse -q --verify "refs/remotes/origin/release/${name#v}^{commit}"); then
    commit=$(git rev-parse --short "$tip")
  fi
  if git rev-parse -q --verify "refs/tags/$name" >/dev/null; then
    if [ -z "$RETAG" ] && [ "$(git rev-parse "$name^{commit}")" = "$(git rev-parse "$commit^{commit}")" ]; then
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
