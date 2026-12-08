import MasterChainCore
import SwiftUI

/// Under the chain's name: what plays into it, chosen in a menu – the mixes on an output
/// (also for its post-fader chain), the sources in a mix. A source has nothing playing into it.
struct ChainInputsMenu: View {
    @Environment(RouterModel.self) private var model
    let chain: Int

    var body: some View {
        if let pair = chain < model.pairCount ? chain : model.pair(ofPostChain: chain) {
            PairSourcesMenu(pair: pair)
                .fixedSize()
        } else if let mix = model.mix(ofChain: chain) {
            MixSourcesMenu(mix: mix)
        }
    }
}

/// The sources playing in a mix, switched on or off: every source the mixes know.
struct MixSourcesMenu: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        let kinds = Array(Dictionary(model.mixSources.map { ($0.kind.key, $0.kind) }, uniquingKeysWith: { a, _ in a }).values)
            .sorted { model.sourceName($0) < model.sourceName($1) }
        Menu {
            ForEach(kinds, id: \.key) { kind in
                let present = mix.sources.first { $0.kind.key == kind.key }
                Button {
                    if let present {
                        model.removeSource(present.id, from: mix.id)
                    } else {
                        model.addSource(kind, to: mix.id)
                    }
                } label: {
                    if present != nil {
                        Label(model.sourceName(kind), systemImage: "checkmark")
                    } else {
                        Text(model.sourceName(kind))
                    }
                }
            }
        } label: {
            Text(title).font(.caption).lineLimit(2)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("What plays in this mix: its sources")
    }

    private var title: String {
        let names = mix.sources.map { model.sourceName($0.kind) }
        return names.isEmpty ? String(localized: "Nothing") : names.joined(separator: ", ")
    }
}

/// Left of the chain list: the level of whose chain it is – an output's volume (also for its
/// post-fader chain), a mix's volume, a source's input gain.
struct ChainEntityFader: View {
    @Environment(RouterModel.self) private var model
    let chain: Int

    private static let outputRange: ClosedRange<Double> = -60 ... 0

    var body: some View {
        VStack(spacing: 4) {
            fader
                .frame(maxHeight: .infinity)
        }
        .frame(width: 48)
        .padding(.trailing, 8)
    }

    @ViewBuilder
    private var fader: some View {
        if let pair = chain < model.pairCount ? chain : model.pair(ofPostChain: chain) {
            let level = model.volume(for: pair).level
            let db = level <= 0 ? Self.outputRange.lowerBound : max(40 * log10(level), Self.outputRange.lowerBound)
            labeled(String(format: "%.1f dB", db)) {
                VerticalFader(db: db, range: Self.outputRange, help: Text("Volume of the outputs (double-click: 0 dB)"),
                              name: model.outputPairTitle(pair), retroAccent: model.pairColor(pair) ?? .red)
                { new in
                    let value = new <= Self.outputRange.lowerBound + 0.01 ? 0 : min(pow(10, new / 40), 1)
                    model.updateVolume(for: pair) { $0.level = value }
                }
            }
        } else if let mix = model.mix(ofChain: chain) {
            labeled(String(format: "%.1f dB", mix.volumeDB)) {
                VerticalFader(db: mix.volumeDB, range: InputMix.volumeRange, help: Text("Volume of the mix (double-click: 0 dB)"),
                              name: model.displayName(ofMix: mix.id), retroAccent: model.pairColor(chain) ?? .red)
                { db in
                    model.updateMix(mix.id) { $0.volumeDB = db }
                }
            }
        } else if let source = model.sourceIndex(ofChain: chain) {
            let key = model.mixSources[source].chainKey
            let db = model.sourceInputGain(key)
            labeled(String(format: "%+.1f dB", db)) {
                VerticalFader(db: db, range: RouterModel.sourceInputGainRange,
                              help: Text("Input gain of the source, before its chain (double-click: 0 dB)"),
                              name: model.pairLabel(chain))
                { new in
                    model.setSourceInputGain(new, for: key)
                }
            }
        }
    }

    private func labeled(_ value: String, @ViewBuilder _ fader: () -> some View) -> some View {
        VStack(spacing: 4) {
            fader()
            Text(value)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
