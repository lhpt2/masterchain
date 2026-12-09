import MasterChainCore
import SwiftUI

/// Under the chain's name: what plays into it, chosen in a menu – the mixes on an output
/// (also for its post-fader chain), the sources in a mix. A source has nothing playing into it.
struct ChainInputsMenu: View {
    @Environment(RouterModel.self) private var model
    let chain: Int

    var body: some View {
        if let pair = model.outputPair(ofChain: chain) {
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

/// Left of the chain list, as in the mixer: the fader of whose chain it is – an output's
/// volume (also for its post-fader chain), a mix's volume, a source's level in its mix – with its
/// meters (a source's with RMS and loudness when chosen in Settings → Mixer).
struct ChainEntityFader: View {
    @Environment(RouterModel.self) private var model
    let chain: Int

    var body: some View {
        VStack(spacing: 6) { content }
            .frame(maxHeight: .infinity)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.trailing, 8)
    }

    @ViewBuilder
    private var content: some View {
        if let pair = model.outputPair(ofChain: chain) {
            // As in the mixer's output strip.
            OutputControls(pair: pair)
            labeled(String(format: "%.1f dB", OutputFader.db(model.volume(for: pair).level))) {
                OutputFader(pair: pair)
            }
        } else if let mix = model.mix(ofChain: chain), let index = model.inputMixes.firstIndex(where: { $0.id == mix.id }) {
            // As in the mixer's mix strip: pan, mute, solo.
            PanControl(pan: mix.pan, stereo: true, name: model.displayName(ofMix: mix.id)) { pan in
                model.updateMix(mix.id) { $0.pan = pan }
            }
            .midiLearnable(.mix(mix.id), .pan)
            HStack(spacing: 4) {
                MuteButton(muted: mix.muted) {
                    model.updateMix(mix.id) { $0.muted.toggle() }
                }
                .midiLearnable(.mix(mix.id), .mute)
                SoloButton(solo: mix.solo, help: Text("Solo: only the soloed mixes play")) {
                    model.updateMix(mix.id) { $0.solo.toggle() }
                }
            }
            labeled(String(format: "%.1f dB", mix.volumeDB)) {
                MixFader(mix: mix, index: index)
            }
        } else if let source = model.sourceIndex(ofChain: chain) {
            // As in the strip of the first mix that has it: pan, mute, solo and its fader – its
            // level in that mix – with its meters (its input gain is the chain's first entry).
            let key = model.mixSources[source].chainKey
            if let mix = model.inputMixes.first(where: { $0.sources.contains { $0.chainKey == key } }),
               let entry = mix.sources.first(where: { $0.chainKey == key })
            {
                Text("in \(model.displayName(ofMix: mix.id))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                PanControl(pan: entry.pan, stereo: entry.kind.isStereo, name: model.sourceName(entry.kind)) { pan in
                    model.updateSource(entry.id, in: mix.id) { $0.pan = pan }
                }
                .midiLearnable(.source(entry.id, mix: mix.id), .pan)
                HStack(spacing: 4) {
                    MuteButton(muted: entry.muted) {
                        model.updateSource(entry.id, in: mix.id) { $0.muted.toggle() }
                    }
                    .midiLearnable(.source(entry.id, mix: mix.id), .mute)
                    SoloButton(solo: entry.solo, help: Text("Solo in this mix: it plays only its soloed sources")) {
                        model.updateSource(entry.id, in: mix.id) { $0.solo.toggle() }
                    }
                }
                labeled(String(format: "%.1f dB", entry.gainDB)) {
                    SourceFader(mixID: mix.id, source: entry)
                }
            }
        }
    }

    private func labeled(_ value: String, @ViewBuilder _ fader: () -> some View) -> some View {
        VStack(spacing: 4) {
            // Bottoms aligned, as in the mixer's strips: the meters (taller, over the fader's
            // top) on the fader's dB scale.
            HStack(alignment: .bottom, spacing: 4) {
                fader()
            }
            .frame(maxHeight: .infinity)
            Text(value)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Next to the gain staging button: an output's chain before its fader, or the one after it.
struct PrePostToggle: View {
    @Environment(RouterModel.self) private var model
    @Binding var chain: Int

    var body: some View {
        let pre = model.postFaderChain(of: chain) != nil ? chain : model.preFaderChain(of: chain)
        if let pre, let post = model.postFaderChain(of: pre) {
            Picker("Chain", selection: $chain) {
                Text("Pre").tag(pre)
                Text("Post").tag(post)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("The chain before the fader (Pre) or after it (Post: a meter, say)")
        }
    }
}
