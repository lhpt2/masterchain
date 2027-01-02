import AppKit
import MasterChainAudio
import MasterChainCore
import MasterChainModel
import SwiftUI

// The strips' controls, the same in the mixer's strips and beside a chain in the effects window:
// the faders with their meters (an output pair's volume, a mix's volume, a source's level in a
// mix; each on its own dB scale, the meters' too), the pans and buttons above them. Laid out by
// whoever shows them (side by side, bottoms aligned).

/// An output pair's volume (as the volume keys and the menu set it) with its peak, RMS and
/// loudness meters.
struct OutputFader: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        Group {
            VerticalFader(db: Volume.decibels(forLevel: model.volume(for: pair).level), range: Volume.decibelRange,
                          help: model.pairUsesHardwareVolume(pair)
                              ? Text("Volume of the outputs – the interface's own level, in its driver (as the volume keys set it; double-click: 0 dB)")
                              : Text("Volume of the outputs (as the volume keys set it; double-click: 0 dB)"),
                          name: model.outputPairTitle(pair),
                          retroAccent: model.pairColor(pair) ?? .red)
            { db in
                let new = Volume.level(forDecibels: db)
                model.updateVolume(for: pair) { $0.level = new }
            }
            .midiLearnable(.output(pair), .volume)
            Ticking(.meter) {
                let levels = model.outputMeters(pair)
                let rms = model.outputRMS(pair)
                VStack(spacing: 2) {
                    PeakReadout(level: max(levels.left, levels.right), key: "out-\(pair)")
                    HStack(spacing: 2) {
                        // A mono output: one channel, one meter.
                        if model.isMonoOutput(pair) {
                            VerticalLevelMeter(level: levels.left, width: 8, rms: rms.left)
                        } else {
                            VerticalLevelMeter(level: levels.left, width: 6, rms: rms.left)
                            VerticalLevelMeter(level: levels.right, width: 6, rms: rms.right)
                        }
                        if model.mixerState.mixerShowsLoudness {
                            let loudness = model.router.pairLoudness(pair)
                            LoudnessMeter(momentary: loudness.momentary, shortTerm: loudness.shortTerm)
                        }
                    }
                    .meterTopExtra(14)
                }
            }
            .frame(minHeight: 120)
            GroupColumn(member: RouterModel.outputStripID(pair))
        }
        .meterScale(Volume.decibelRange, retro: true)
    }
}

/// An output pair's mute, mono and brickwall limiter: in one row, or – in a narrow strip – the
/// limiter in a second row. (Its mute groups are beside its meters: `GroupColumn`.)
struct OutputControls: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                muteAndMono
                LimiterMenu(pair: pair)
            }
            VStack(spacing: 3) {
                HStack(spacing: 4) { muteAndMono }
                LimiterMenu(pair: pair)
            }
        }
    }

    @ViewBuilder
    private var muteAndMono: some View {
        let volume = model.volume(for: pair)
        MuteButton(muted: volume.muted) {
            model.updateVolume(for: pair) { $0.muted.toggle() }
        }
        .midiLearnable(.output(pair), .mute)
        // A mono output of its own (Settings → Audio): always mono.
        let monoOutput = model.isMonoOutput(pair)
        Toggle(isOn: Binding(get: { monoOutput || volume.mono }, set: { on in model.updateVolume(for: pair) { $0.mono = on } })) {
            Text("Mono").font(.caption2.weight(.semibold))
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .tint(.orange)
        .disabled(monoOutput)
        .help(monoOutput
            ? Text("A mono output (Settings → Audio, the channel list): it plays its left side on its one channel")
            : Text("Hear these outputs in mono ((L + R) / 2 on both), to check the mix – the routing stays as it is"))
    }
}

/// A mix's volume with its meters.
struct MixFader: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    /// Its place among the mixes (its meters').
    let index: Int

    var body: some View {
        Group {
            VerticalFader(db: mix.volumeDB, range: InputMix.volumeRange,
                          help: Text("Volume of the mix (double-click: 0 dB)"),
                          name: model.displayName(ofMix: mix.id),
                          retroAccent: model.mixChain(of: mix.id).flatMap { model.pairColor($0) } ?? .red,
                          live: { model.liveMixVolume(mix.id, $0) })
            { db in
                model.updateMix(mix.id) { $0.volumeDB = db }
            }
            .midiLearnable(.mix(mix.id), .volume)
            MixMeters(index: index)
            GroupColumn(member: mix.id)
        }
        .meterScale(InputMix.volumeRange, retro: true)
    }
}

/// A source's level in a mix with its meters (after its chain).
struct SourceFader: View {
    @Environment(RouterModel.self) private var model
    let mixID: UUID
    let source: MixSource

    var body: some View {
        Group {
            VerticalFader(db: source.gainDB, range: MixSource.gainRange,
                          help: Text("Level in the mix (double-click: 0 dB)"),
                          name: model.sourceName(source.kind),
                          live: { model.liveSourceGain(source.id, in: mixID, $0) })
            { db in
                model.updateSource(source.id, in: mixID) { $0.gainDB = db }
            }
            .midiLearnable(.source(source.id, mix: mixID), .volume)
            SourceMeters(mixID: mixID, source: source)
            GroupColumn(member: source.id)
        }
        .meterScale(MixSource.gainRange, retro: false)
    }
}

// The controls above the faders, also the same in both places.

/// A mix's pan.
struct MixPan: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        PanControl(pan: mix.pan, stereo: true, name: model.displayName(ofMix: mix.id)) { pan in
            model.updateMix(mix.id) { $0.pan = pan }
        }
        .midiLearnable(.mix(mix.id), .pan)
    }
}

/// A mix's mute and solo (its mute groups are beside its meters: `GroupColumn`).
struct MixButtons: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        HStack(spacing: 4) {
            MuteButton(muted: mix.muted) {
                model.updateMix(mix.id) { $0.muted.toggle() }
            }
            .midiLearnable(.mix(mix.id), .mute)
            SoloButton(solo: mix.solo, help: Text("Solo: only the soloed mixes play")) {
                model.updateMix(mix.id) { $0.solo.toggle() }
            }
        }
    }
}

/// A source's pan in a mix.
struct SourcePan: View {
    @Environment(RouterModel.self) private var model
    let mixID: UUID
    let source: MixSource

    var body: some View {
        PanControl(pan: source.pan, stereo: source.kind.isStereo, name: model.sourceName(source.kind)) { pan in
            model.updateSource(source.id, in: mixID) { $0.pan = pan }
        }
        .midiLearnable(.source(source.id, mix: mixID), .pan)
    }
}

/// A source's mute and solo in a mix, and – in several mixes – its fader's link with theirs.
struct SourceButtons: View {
    @Environment(RouterModel.self) private var model
    let mixID: UUID
    let source: MixSource

    var body: some View {
        HStack(spacing: 4) {
            MuteButton(muted: source.muted) {
                model.updateSource(source.id, in: mixID) { $0.muted.toggle() }
            }
            .midiLearnable(.source(source.id, mix: mixID), .mute)
            SoloButton(solo: source.solo, help: Text("Solo in this mix: it plays only its soloed sources")) {
                model.updateSource(source.id, in: mixID) { $0.solo.toggle() }
            }
            if model.mixes(containing: source.kind.key).count > 1 {
                Button {
                    model.setGainLinked(!source.linkedGain, source: source.id, in: mixID)
                } label: {
                    Image(systemName: source.linkedGain ? "link" : "link.badge.plus")
                        .font(.caption)
                        .foregroundStyle(source.linkedGain ? Color.accentColor : Color.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .help(source.linkedGain ? Text("Fader linked: it moves with this source's linked faders in the other mixes (click: unlink)")
                    : Text("Link the fader with this source's linked faders in the other mixes"))
            }
        }
    }
}

/// A fader strip's mute groups' buttons and whether its fader is linked – the same for mixes,
/// sources and outputs: a column beside the meters, from the top down (room for any number of
/// groups, out of the way of mute and solo). Nothing when it is in no group.
struct GroupColumn: View {
    @Environment(RouterModel.self) private var model
    let member: UUID

    var body: some View {
        let groups = model.muteGroups(of: member)
        let linked = !model.linkedMixes(of: member).isEmpty
        if !groups.isEmpty || linked {
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    ForEach(groups) { group in
                        MuteGroupButton(group: group)
                    }
                    if linked {
                        // Click: mimic (to its value) or VCA (the others by as many dB). ⌥-click:
                        // off for one movement, its mode kept.
                        let vca = model.isVCA(member)
                        let off = model.linksSuspended.contains(member)
                        Button {
                            if NSEvent.modifierFlags.contains(.option) {
                                model.toggleLinkSuspended(member)
                            } else if off {
                                model.toggleLinkSuspended(member)
                            } else {
                                model.setVCA(member, !vca)
                            }
                        } label: {
                            VStack(spacing: 0) {
                                Image(systemName: off ? "personalhotspot.slash" : "link").font(.caption2)
                                Text(off ? "OFF" : vca ? "VCA" : "=").font(.system(size: 7, weight: .bold))
                            }
                            .foregroundStyle(off ? Color.orange : vca ? Color.accentColor : .secondary)
                            .frame(width: MuteGroupButton.width, height: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Picker("Link", selection: Binding(get: { vca }, set: { model.setVCA(member, $0) })) {
                                Text("Mimic: the others to its value").tag(false)
                                Text("VCA: the others by as many dB").tag(true)
                            }
                            .pickerStyle(.inline)
                            Button(off ? "Link on again" : "Off for the next movement") { model.toggleLinkSuspended(member) }
                            Divider()
                            Button("Leave the link", role: .destructive) { model.leaveLinks(member) }
                        }
                        .help(off
                            ? Text("Link off for the next movement of this fader: it moves alone, then the link is back as it was. Click: on again")
                            : vca
                            ? Text("Linked as VCA: moving this fader moves the others by as many dB, keeping their distances. Click: mimic; ⌥-click: off for one movement")
                            : Text("Linked (mimic): moving this fader sets the others to its value. Click: VCA; ⌥-click: off for one movement"))
                        .accessibilityLabel(off ? Text("Fader link: off for one movement") : vca ? Text("Fader link: VCA") : Text("Fader link: mimic"))
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(width: MuteGroupButton.width)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }
}
