import AppKit
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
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
                set: { level in model.updateVolume(for: pair) { $0.level = level; $0.muted = false } },
            ), in: 0 ... 1)
                .controlSize(.small)
                .disabled(volume.muted)
                .accessibilityLabel(Text(String(localized: "Outputs \(model.entityLabel(pair))")))

            Text("\(Int((volume.level * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)

            // In a fader link: it moves the others too.
            if !model.linkedMixes(of: RouterModel.outputStripID(pair)).isEmpty {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .help("Its fader is linked: it moves with the others of its link")
            }

            if model.volumeKeysEnabled {
                Toggle(isOn: Binding(
                    get: { volume.followsVolumeKeys },
                    set: { follows in model.updateVolume(for: pair) { $0.followsVolumeKeys = follows } },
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
            DeviceButtonsPicker()
            // What the keys and buttons move takes its fader links along.
            LinkedFadersNote()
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
                #if !MINIMAL
                    Button {
                        model.showRoutingMatrix()
                    } label: {
                        Label("Matrix", systemImage: "square.grid.3x3")
                    }
                    .buttonStyle(.borderless)
                    .help("The routing as a matrix: sources down, output channels across (swap left and right there too)")
                #endif
                // The same switch as in the routing matrix.
                StereoLinkButton(unlinked: $singleChannels)
                    .controlSize(.small)
                // Where the mixes that play everything else play.
                Menu("Everything else") {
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
            if showsAll, channelCount > 12 {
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

    private var channelCount: Int {
        min(device.outputChannels, StereoRouter.maxChannels)
    }

    private var shownChannels: Int {
        showsAll ? channelCount : min(channelCount, Self.collapsedChannels)
    }

    /// How many mixes each pair's card shows (the others: in the routing matrix).
    private static let mixesInMenu = 6
    /// The menu's matrix: a column per mix (its name once, above all pairs), the pairs' labels
    /// before it.
    private static let labelWidth: CGFloat = 44
    /// The menu's content width (see `ContentView`) and the room the volume needs beside the
    /// matrix.
    private static let menuWidth: CGFloat = 442
    private static let volumeWidth: CGFloat = 158
    private static let minColumn: CGFloat = 48
    private static let maxColumn: CGFloat = 96

    private var shownPairs: Int {
        (shownChannels + 1) / 2
    }

    private var mixCount: Int {
        min(model.inputMixes.count, Self.mixesInMenu)
    }

    /// Where the cards' matrices start (their padding and color bar).
    private var cardLeading: CGFloat {
        6 + (model.audioState.colorCodePairs ? 10 : 0)
    }

    /// The room for the mixes' columns: with the volume beside, or the whole width.
    private func room(beside: Bool) -> CGFloat {
        Self.menuWidth - cardLeading - 6 - Self.labelWidth - (beside ? Self.volumeWidth : 0)
    }

    /// The volume beside the matrix while the columns fit at their smallest.
    private var volumeBeside: Bool {
        CGFloat(mixCount) * (singleChannels ? 2 * Self.unlinkedCell : Self.minColumn) <= room(beside: true)
    }

    /// The cells of the unlinked matrices (a channel per line, a side per cell): as small as
    /// they always were.
    private static let unlinkedCell: CGFloat = 22

    /// The columns as wide as there is room (the names get it), within bounds; unlinked: two
    /// small cells per mix.
    private var column: CGFloat {
        if singleChannels {
            return 2 * Self.unlinkedCell
        }
        guard mixCount > 0 else { return Self.minColumn }
        return min(Self.maxColumn, max(Self.minColumn, (room(beside: volumeBeside) / CGFloat(mixCount)).rounded(.down)))
    }

    /// The mixes' names once, above all pairs; then one card per output pair: one line (two with
    /// unlinked stereo pairs) – its label, a cell per mix, its volume.
    private var rows: some View {
        VStack(alignment: .leading, spacing: 4) {
            if mixCount > 0 {
                mixHeader
            }
            ForEach(0 ..< shownPairs, id: \.self) { pair in
                pairCard(pair)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var mixHeader: some View {
        HStack(alignment: .bottom, spacing: 0) {
            Color.clear.frame(width: cardLeading + Self.labelWidth, height: 1)
            ForEach(0 ..< mixCount, id: \.self) { index in
                VStack(spacing: 1) {
                    HStack(spacing: 2) {
                        if let color = model.pairColor(RouterModel.mixChainBase + index) {
                            Circle().fill(color).frame(width: 7, height: 7)
                        }
                        FirstContactBadge(mix: model.inputMixes[index].id)
                    }
                    Text(model.mixName(index))
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    if singleChannels {
                        HStack(spacing: 0) {
                            Text(verbatim: "L").frame(maxWidth: .infinity)
                            Text(verbatim: "R").frame(maxWidth: .infinity)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(width: column)
                .help(Text(model.mixName(index)))
            }
            if model.inputMixes.count > Self.mixesInMenu {
                Button(String(localized: "+\(model.inputMixes.count - Self.mixesInMenu) mixes: matrix…")) { model.showRoutingMatrix() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .padding(.leading, 6)
            }
        }
    }

    private func pairCard(_ pair: Int) -> some View {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < shownChannels }
        let off = channels.allSatisfy { model.source(for: $0) == .off } && model.mixes(onPair: pair).isEmpty
        let beside = volumeBeside
        // What it plays, with the interface's names of its channels: on its name and matrix only
        // (on the whole card it would cover the volume controls' own tooltips).
        let help = Text([model.outputPairName(pair), summary(pair, channels: channels)].compactMap(\.self).joined(separator: " · "))
        return HStack(spacing: 0) {
            // The pair's color (when color coding is on).
            if model.audioState.colorCodePairs {
                PairColorBar(pair: pair, width: 4)
                    .padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let text = model.outputPairName(pair) {
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .help(help)
                }
                HStack(alignment: .center, spacing: 8) {
                    pairMatrix(pair, channels: channels)
                        .help(help)
                    if beside {
                        Spacer(minLength: 0)
                        PairVolumeControls(pair: pair)
                            .frame(minWidth: 150)
                    }
                }
                if !beside {
                    PairVolumeControls(pair: pair)
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(off ? 0.04 : 0.09)))
        .opacity(off ? 0.65 : 1)
    }

    /// Linked stereo pairs: one line – the pair's label and a cell per mix (on: plays on the pair,
    /// ⇄ swapped). Unlinked: a line per channel, a cell per side of each mix.
    @ViewBuilder
    private func pairMatrix(_ pair: Int, channels: [Int]) -> some View {
        if singleChannels || channels.count < 2 {
            HStack(alignment: .top, spacing: 0) {
                OutputMatrix(channels: channels.first! ..< (channels.last! + 1), mixes: Array(0 ..< mixCount),
                             cell: Self.unlinkedCell, labelWidth: Self.labelWidth, showsHeader: false, transposed: true)
            }
        } else {
            HStack(spacing: 0) {
                Text(model.pairLabel(pair))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .frame(width: Self.labelWidth, alignment: .leading)
                ForEach(0 ..< mixCount, id: \.self) { index in
                    mixOnPairCell(index, pair: pair)
                }
            }
        }
    }

    private func mixOnPairCell(_ index: Int, pair: Int) -> some View {
        let bits = index < model.inputMixes.count ? model.inputMixes[index].routes(onPair: pair) : 0
        let on = bits != 0
        let swapped = bits == InputMix.RouteBit.swapped
        let color = model.pairColor(RouterModel.mixChainBase + index) ?? Color.accentColor
        let name = model.mixName(index)
        return Button {
            model.setMixRoutes(index, onPair: pair, on ? 0 : InputMix.RouteBit.straight)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(on ? color : Color.clear)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(on ? 0 : 0.35), lineWidth: 1))
                    .frame(width: 26, height: 16)
                if swapped {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: column, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? Text("\(name) plays on \(model.entityLabel(pair)) – click: off") : Text("Play \(name) on \(model.entityLabel(pair))"))
        .accessibilityLabel(Text(name))
        .accessibilityValue(on ? Text("On") : Text("Off"))
    }

    /// What a pair plays, in one line: inputs, the mixes on it, and how many effects its chain
    /// runs.
    private func summary(_ pair: Int, channels: [Int]) -> String {
        let sources = channels.map { model.source(for: $0) }
        var parts: [String] = []
        let inputs = sources.compactMap(\.inputIndex).map { String(localized: "In \($0 + 1)") }
        if !inputs.isEmpty {
            parts.append(inputs.joined(separator: "/"))
        }
        let mixes = model.mixes(onPair: pair).map { model.mixName($0) }
        parts += mixes
        if parts.isEmpty {
            return String(localized: "Off")
        }
        let effects = model.chain(for: pair).filter { !$0.bypassed }.count
        var line = parts.joined(separator: " + ")
        if effects > 0 {
            line += " · " + String(localized: "\(effects) FX")
        }
        return line
    }
}
