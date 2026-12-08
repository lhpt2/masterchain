import MasterChainCore
import SwiftUI

extension RouterModel {
    /// The chains next to a chain, to switch to under its name in the effects window: an
    /// output's mixes and post-fader chain, a mix's sources, a source's mixes.
    func relatedChains(of index: Int) -> [Int] {
        if let pair = pair(ofPostChain: index) {
            return [pair] + mixes(onPair: pair).map { Self.mixChainBase + $0 }
        }
        if let mix = mix(ofChain: index) {
            let keys = Set(mix.sources.map(\.chainKey))
            return mixSources.indices.filter { keys.contains(mixSources[$0].chainKey) }.map { sourceChain($0) }
        }
        if let source = sourceIndex(ofChain: index) {
            let key = mixSources[source].chainKey
            return mixChainIndices.filter { mix(ofChain: $0)?.sources.contains { $0.chainKey == key } == true }
        }
        guard index < pairCount else { return [] }
        return mixes(onPair: index).map { Self.mixChainBase + $0 }.filter { $0 - Self.mixChainBase < EffectEngine.maxMixes }
            + [postChain(index)]
    }
}

/// Under the chain's name: the chains that belong with it, one click away.
struct RelatedChainsBar: View {
    @Environment(RouterModel.self) private var model
    @Binding var chain: Int

    var body: some View {
        let related = model.relatedChains(of: chain)
        if !related.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(related, id: \.self) { index in
                        Button {
                            chain = index
                        } label: {
                            HStack(spacing: 3) {
                                PairColorDot(pair: index)
                                Text(title(index)).lineLimit(1)
                            }
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .help(Text(model.chain(for: index).isEmpty ? "No effects" : model.chainSummary(for: index)))
                    }
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
        }
    }

    private func title(_ index: Int) -> String {
        let count = model.chain(for: index).count
        let name = index < model.pairCount ? model.outputPairTitle(index) : model.pairLabel(index)
        return count > 0 ? "\(name) · \(count)" : name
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
