import AppKit
import MasterChainCore
import SwiftUI

/// Volume slider, mute and "follows volume keys" switch per output pair.
/// A pair's volume in its card in the menu: mute, the level, its value, whether the volume keys
/// change it.
struct PairVolumeControls: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        let volume = model.volume(for: pair)
        HStack(spacing: 6) {
            Button {
                model.updateVolume(for: pair) { $0.muted.toggle() }
            } label: {
                Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 20)
                    .foregroundStyle(volume.muted ? Color.red : Color.primary)
            }
            .buttonStyle(.borderless)
            .help(volume.muted ? Text("Unmute") : Text("Mute"))

            Slider(value: Binding(
                get: { volume.level },
                set: { level in model.updateVolume(for: pair) { $0.level = level; $0.muted = false } }
            ), in: 0...1)
            .controlSize(.small)
            .disabled(volume.muted)
            .accessibilityLabel(Text(String(localized: "Outputs \(model.pairLabel(pair))")))

            Text("\(Int((volume.level * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)

            if model.volumeKeysEnabled {
                Toggle(isOn: Binding(
                    get: { volume.followsVolumeKeys },
                    set: { follows in model.updateVolume(for: pair) { $0.followsVolumeKeys = follows } }
                )) {
                    Image(systemName: "keyboard")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Control this pair with the volume keys")
            }
        }
    }
}

/// Below the outputs: whether the volume keys control MasterChain (each pair's own switch is in
/// its card).
struct VolumeKeysView: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Control with volume keys", isOn: Bindable(model).volumeKeysEnabled)
                .toggleStyle(.checkbox)
            if model.audioState.needsAccessibilityPermission {
                Text("MasterChain needs the Accessibility permission to use the volume keys.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                    .controlSize(.small)
            }
        }
    }
}

/// List of all outputs of the selected device with a source picker per channel.
struct RoutingView: View {
    @Environment(RouterModel.self) private var model
    let device: OutputDevice
    /// Interfaces with many outputs: show all, or only the first pairs (no scroll bar in the menu).
    @AppStorage(Keys.routingShowsAllOutputs) private var showsAll = false
    /// Routing one channel at a time instead of stereo pairs (shared with the routing matrix).
    @AppStorage(Keys.routingMatrixSinglePoints) private var singleChannels = false
    /// The pairs the menu shows unless all are (also its volumes and effects).
    static let collapsedPairs = 3
    private static let collapsedChannels = 2 * collapsedPairs

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Outputs").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.showRoutingMatrix()
                } label: {
                    Label("Matrix", systemImage: "square.grid.3x3")
                }
                .buttonStyle(.borderless)
                .help("The routing as a matrix: sources down, output channels across (swap left and right there too)")
                // The same switch as in the routing matrix.
                StereoLinkButton(unlinked: $singleChannels)
                    .controlSize(.small)
                // Where the main mix plays.
                Menu("Main mix") {
                    Button("On all pairs (1/2, 3/4, …)") { model.apply(.stereoAllPairs) }
                    Button("Only on 1/2") { model.apply(.firstPairOnly) }
                    Button("Mono (L+R) on all") { model.apply(.monoAll) }
                    Divider()
                    Button("Off all outputs") { model.apply(.allOff) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            // The first 3 pairs, and the rest on request. All of them: scrollable above 12 channels
            // (a fixed height – an unbounded ScrollView would collapse in the menu bar window).
            if showsAll && channelCount > 12 {
                ScrollView { rows.padding(.trailing, 8) }
                    .frame(height: 320)
            } else {
                rows
            }
            if channelCount > Self.collapsedChannels {
                Button {
                    showsAll.toggle()
                } label: {
                    Label(showsAll ? String(localized: "Show fewer outputs")
                                   : String(localized: "Show all outputs (\(channelCount))"),
                          systemImage: showsAll ? "chevron.up" : "chevron.down")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .onAppear { model.ensureRoutes() }
    }

    private var channelCount: Int { min(device.outputChannels, StereoRouter.maxChannels) }
    private var shownChannels: Int { showsAll ? channelCount : min(channelCount, Self.collapsedChannels) }

    /// How many mixes each pair's card shows (the others: in the routing matrix).
    private static let mixesInMenu = 6
    /// Up to this many mixes in the card's matrix, its volume fits beside it.
    private static let mixesBesideVolume = 4

    private var shownPairs: Int { (shownChannels + 1) / 2 }

    /// One card per output pair: its label (and the driver's names), what it plays in one line,
    /// the mixes on it; below, a row per channel with its source.
    private var rows: some View {
        VStack(spacing: 6) {
            ForEach(0..<shownPairs, id: \.self) { pair in
                pairCard(pair)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pairCard(_ pair: Int) -> some View {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < shownChannels }
        let off = channels.allSatisfy { model.source(for: $0) == .off } && model.mixes(onPair: pair).isEmpty
        return HStack(spacing: 0) {
            // The pair's color (when color coding is on).
            if model.audioState.colorCodePairs {
                PairColorBar(pair: pair, width: 4)
                    .padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.pairLabel(pair))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                    if let names = pairNames(2 * pair) {
                        Text(names)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(summary(pair, channels: channels))
                        .font(.caption)
                        .foregroundStyle(off ? .tertiary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                // A small output matrix, wide and low: the pair's channels down, the stereo mix
                // and the first mixes across (all of them in the routing matrix).
                // The pair's volume beside it while there is room (up to 4 mixes: each makes the
                // matrix 2 cells wider), else below it.
                let mixes = min(model.inputMixes.count, Self.mixesInMenu)
                let matrix = HStack(spacing: 10) {
                    OutputMatrix(channels: channels.first!..<(channels.last! + 1),
                                 mixes: Array(0..<mixes),
                                 cell: 22, labelWidth: 36, showsHeader: false, transposed: true)
                    if model.inputMixes.count > Self.mixesInMenu {
                        Button(String(localized: "+\(model.inputMixes.count - Self.mixesInMenu) mixes: matrix…")) { model.showRoutingMatrix() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
                if mixes <= Self.mixesBesideVolume {
                    HStack(alignment: .center, spacing: 10) {
                        matrix
                        Spacer(minLength: 0)
                        PairVolumeControls(pair: pair)
                            .frame(maxWidth: 230)
                    }
                } else {
                    matrix
                    PairVolumeControls(pair: pair)
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(off ? 0.04 : 0.09)))
        .opacity(off ? 0.65 : 1)
    }

    /// What a pair plays, in one line: inputs, the mixes on it, and how many effects its chain
    /// runs.
    private func summary(_ pair: Int, channels: [Int]) -> String {
        let sources = channels.map { model.source(for: $0) }
        var parts: [String] = []
        let inputs = sources.compactMap(\.inputIndex).map { String(localized: "In \($0 + 1)") }
        if !inputs.isEmpty { parts.append(inputs.joined(separator: "/")) }
        let mixes = model.mixes(onPair: pair).map { model.mixName($0) }
        parts += mixes
        if parts.isEmpty { return String(localized: "Off") }
        let effects = model.chain(for: pair).filter { !$0.bypassed }.count
        var line = parts.joined(separator: " + ")
        if effects > 0 { line += " · " + String(localized: "\(effects) FX") }
        return line
    }

    /// The driver's own names of a pair's channels (without "5: "), e.g. "Line Out 5/6";
    /// `nil` when they are only the numbers.
    private func pairNames(_ first: Int) -> String? {
        func own(_ channel: Int) -> String? {
            guard channel < device.channelNames.count else { return nil }
            var name = device.channelNames[channel]
            let prefix = "\(channel + 1): "
            if name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
            name = name.trimmingCharacters(in: .whitespaces)
            return name.isEmpty || name == "\(channel + 1)" ? nil : name
        }
        let names = [own(first), first + 1 < channelCount ? own(first + 1) : nil].compactMap { $0 }
        return names.isEmpty ? nil : names.joined(separator: " / ")
    }

    private func name(_ channel: Int) -> String {
        channel < device.channelNames.count ? device.channelNames[channel] : String(localized: "Output \(channel + 1)")
    }
}
