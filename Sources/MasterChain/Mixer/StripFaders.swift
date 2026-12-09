import MasterChainCore
import SwiftUI

// The faders with their meters, the same in the mixer's strips and beside a chain in the
// effects window: an output pair's volume, a mix's volume, a source's level in a mix. Each on its
// own dB scale (the meters' too); laid out by whoever shows them (side by side, bottoms aligned).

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
            TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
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
