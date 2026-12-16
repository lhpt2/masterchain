import MasterChainCore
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

    /// The fader's scale in dB: up to +1 for room on the meters above 0 dB (the level stops at
    /// 0 dB, a gain of 1).
    static let range: ClosedRange<Double> = -60 ... 1

    static func db(_ level: Double) -> Double {
        level <= 0 ? range.lowerBound : max(40 * log10(level), range.lowerBound)
    }

    static func level(_ db: Double) -> Double {
        db <= range.lowerBound + 0.01 ? 0 : min(pow(10, db / 40), 1)
    }

    var body: some View {
        Group {
            VerticalFader(db: Self.db(model.volume(for: pair).level), range: Self.range,
                          help: model.pairUsesHardwareVolume(pair)
                              ? Text("Volume of the outputs – the interface's own level, in its driver (as the volume keys set it; double-click: 0 dB)")
                              : Text("Volume of the outputs (as the volume keys set it; double-click: 0 dB)"),
                          name: model.outputPairTitle(pair),
                          retroAccent: model.pairColor(pair) ?? .red)
            { db in
                let new = Self.level(db)
                model.updateVolume(for: pair) { $0.level = new }
            }
            .midiLearnable(.output(pair), .volume)
            Ticking(.meter) {
                let levels = model.outputMeters(pair)
                let rms = model.outputRMS(pair)
                VStack(spacing: 2) {
                    PeakReadout(level: max(levels.left, levels.right), key: "out-\(pair)")
                    HStack(spacing: 2) {
                        VerticalLevelMeter(level: levels.left, width: 6, rms: rms.left)
                        VerticalLevelMeter(level: levels.right, width: 6, rms: rms.right)
                        if model.mixerState.mixerShowsLoudness {
                            let loudness = model.router.pairLoudness(pair)
                            LoudnessMeter(momentary: loudness.momentary, shortTerm: loudness.shortTerm)
                        }
                    }
                    .meterTopExtra(14)
                }
            }
            .frame(minHeight: 120)
        }
        .meterScale(Self.range, retro: true)
    }
}

/// An output pair's mute, mono and brickwall limiter, in one row.
struct OutputControls: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        let volume = model.volume(for: pair)
        HStack(spacing: 4) {
            MuteButton(muted: volume.muted) {
                model.updateVolume(for: pair) { $0.muted.toggle() }
            }
            .midiLearnable(.output(pair), .mute)
            Toggle(isOn: Binding(get: { volume.mono }, set: { on in model.updateVolume(for: pair) { $0.mono = on } })) {
                Text("Mono").font(.caption2.weight(.semibold))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .tint(.orange)
            .help("Hear these outputs in mono ((L + R) / 2 on both), to check the mix – the routing stays as it is")
            LimiterMenu(pair: pair)
            // Its mute groups and whether its fader is linked (as with the mixes).
            let member = RouterModel.outputStripID(pair)
            ForEach(model.muteGroups(of: member)) { group in
                MuteGroupButton(group: group)
            }
            if !model.linkedMixes(of: member).isEmpty {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Its fader is linked: it moves with the others of its link")
            }
        }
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
                          retroAccent: model.mixChain(of: mix.id).flatMap { model.pairColor($0) } ?? .red)
            { db in
                model.updateMix(mix.id) { $0.volumeDB = db }
            }
            .midiLearnable(.mix(mix.id), .volume)
            MixMeters(index: index)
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
                          name: model.sourceName(source.kind))
            { db in
                model.updateSource(source.id, in: mixID) { $0.gainDB = db }
            }
            .midiLearnable(.source(source.id, mix: mixID), .volume)
            SourceMeters(mixID: mixID, source: source)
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

/// A mix's mute and solo, its mute groups' buttons and whether its fader is linked.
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
            ForEach(model.muteGroups(of: mix.id)) { group in
                MuteGroupButton(group: group)
            }
            if !model.linkedMixes(of: mix.id).isEmpty {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Its fader is linked: it moves with the others of its link")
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
            // Its mute groups and whether its fader is in a link (as with the mixes).
            ForEach(model.muteGroups(of: source.id)) { group in
                MuteGroupButton(group: group)
            }
            if !model.linkedMixes(of: source.id).isEmpty {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Its fader is linked: it moves with the others of its link")
            }
        }
    }
}
