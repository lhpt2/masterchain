import AppKit
import MasterChainCore
import SwiftUI

/// A small routing matrix, as in REAPER: the output channels across (grouped by pair), what
/// can play on them down – the stereo mix's L and R (both on a channel: L+R), the interface's
/// inputs (one per channel), the input mixes' L and R. A click sets a pair's left and right
/// together (as they are, or swapped), or – with every point on its own – just that point.
/// ⇄ swaps a pair's left and right.
@MainActor
final class RoutingMatrixWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(model: RouterModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: RoutingMatrixView().environmentObject(model))
            hosting.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Routing Matrix")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setFrameAutosaveName("MasterChainRoutingMatrix")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        DockIcon.set(true, for: "matrix")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DockIcon.set(false, for: "matrix")
    }
}

struct RoutingMatrixView: View {
    @EnvironmentObject private var model: RouterModel
    /// Every point on its own; otherwise a click sets a pair's left and right together (as they
    /// are, or swapped).
    @AppStorage("routingMatrixSinglePoints") private var singlePoints = false

    private let cell: CGFloat = 24
    private let labelWidth: CGFloat = 150

    var body: some View {
        let channels = model.outputChannelCount
        let pairs = (channels + 1) / 2
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Set every point on its own (not left and right together)", isOn: $singlePoints)
                .toggleStyle(.checkbox)
            if channels == 0 {
                Text("Select an output device first.").foregroundStyle(.secondary)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        header(pairs: pairs, channels: channels)
                        section(String(localized: "Stereo mix"))
                        stereoRow(right: false, channels: channels)
                        stereoRow(right: true, channels: channels)
                        if !model.inputNames.isEmpty {
                            section(String(localized: "Inputs"))
                            ForEach(Array(model.inputNames.enumerated()), id: \.offset) { index, name in
                                sourceRow(name, .input(index), channels: channels)
                            }
                        }
                        if !model.inputMixes.isEmpty {
                            section(String(localized: "Mixes"))
                            ForEach(model.inputMixes.indices, id: \.self) { index in
                                mixRow(index, right: false, channels: channels)
                                mixRow(index, right: true, channels: channels)
                            }
                        }
                    }
                    .padding(10)
                }
            }
            Text("A channel plays the stereo mix (its L, its R, or both: L+R) or an input; the mixes are added on the pair, through its chain. A click sets left and right together (as they are, or swapped; again: off), or – with every point on its own – just this point. ⇄ swaps a pair's left and right.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
        .padding(12)
        .frame(minWidth: 360, minHeight: 220)
    }

    // MARK: Parts

    /// The pairs (with their color and ⇄), then the channels' numbers.
    private func header(pairs: Int, channels: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(0..<pairs, id: \.self) { pair in
                    let width = cell * CGFloat(min(2, channels - 2 * pair))
                    HStack(spacing: 2) {
                        if let color = model.pairColor(pair) {
                            Circle().fill(color).frame(width: 7, height: 7)
                        }
                        Text(model.pairLabel(pair)).font(.caption2.weight(.semibold)).monospacedDigit()
                        if 2 * pair + 1 < channels {
                            Button { model.swapChannels(ofPair: pair) } label: {
                                Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .semibold))
                            }
                            .buttonStyle(.borderless)
                            .help(Text("Swap left and right of \(model.pairLabel(pair))"))
                        }
                    }
                    .frame(width: width)
                }
            }
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(0..<channels, id: \.self) { channel in
                    Text("\(channel + 1)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: cell)
                }
            }
        }
        .padding(.bottom, 4)
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func rowLabel(_ title: String) -> some View {
        Text(title)
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: labelWidth, alignment: .leading)
    }

    /// One source of the stereo mix or an input: a cell per channel (the channel's one source).
    private func sourceRow(_ title: String, _ source: ChannelSource, channels: Int) -> some View {
        HStack(spacing: 0) {
            rowLabel(title)
            ForEach(0..<channels, id: \.self) { channel in
                let on = model.source(for: channel) == source
                matrixCell(on: on, color: model.pairColor(channel / 2), pairStart: channel % 2 == 0) {
                    model.setSource(on ? .off : source, for: channel)
                }
                .help(on ? Text("\(title) plays on \(channel + 1) – click: off") : Text("Play \(title) on \(channel + 1)"))
            }
        }
    }

    /// The stereo mix's left or right side: a cell per channel (both on a channel: L+R).
    private func stereoRow(right: Bool, channels: Int) -> some View {
        let title = right ? String(localized: "Stereo mix R") : String(localized: "Stereo mix L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color = model.pairColor(RouterModel.stereoMixChain) { Circle().fill(color).frame(width: 7, height: 7) }
                Text(title).font(.callout).lineLimit(1)
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(0..<channels, id: \.self) { channel in
                let on = Self.sides(model.source(for: channel)).contains(right)
                matrixCell(on: on, color: model.pairColor(RouterModel.stereoMixChain), pairStart: channel % 2 == 0) {
                    stereoClick(right: right, channel: channel, channels: channels, on: on)
                }
                .help(on ? Text("\(title) plays on \(channel + 1) – click: off") : Text("Play \(title) on \(channel + 1)"))
            }
        }
    }

    /// The stereo mix's sides a channel plays (false: left, true: right).
    private static func sides(_ source: ChannelSource) -> Set<Bool> {
        switch source {
        case .left: return [false]
        case .right: return [true]
        case .mono: return [false, true]
        default: return []
        }
    }

    private static func source(sides: Set<Bool>) -> ChannelSource {
        switch (sides.contains(false), sides.contains(true)) {
        case (true, true): return .mono
        case (true, false): return .left
        case (false, true): return .right
        default: return .off
        }
    }

    private func stereoClick(right: Bool, channel: Int, channels: Int, on: Bool) {
        let pair = channel / 2
        let left = 2 * pair
        let single = left + 1 >= channels
        if singlePoints || single {
            // This point alone: the side on or off this channel (both: L+R).
            var sides = Self.sides(model.source(for: channel))
            if on { sides.remove(right) } else { sides.insert(right) }
            // An input on the channel gives way.
            model.setSource(Self.source(sides: sides), for: channel)
            return
        }
        // Left and right together: as they are, or swapped – again: off.
        let swapped = (channel % 2 == 0) == right
        let wanted: (ChannelSource, ChannelSource) = swapped ? (.right, .left) : (.left, .right)
        if model.source(for: left) == wanted.0 && model.source(for: left + 1) == wanted.1 {
            model.setSource(.off, for: left)
            model.setSource(.off, for: left + 1)
        } else {
            model.setSource(wanted.0, for: left)
            model.setSource(wanted.1, for: left + 1)
        }
    }

    /// An input mix's left or right side: a cell per channel – its four points on each pair.
    private func mixRow(_ index: Int, right: Bool, channels: Int) -> some View {
        let mix = model.inputMixes[index]
        let color = model.pairColor(RouterModel.mixChainBase + index)
        let title = model.mixName(index) + (right ? " R" : " L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(0..<channels, id: \.self) { channel in
                let pair = channel / 2
                let point = Self.point(right: right, toRight: channel % 2 == 1)
                let bits = mix.routes(onPair: pair)
                let on = bits & point != 0
                matrixCell(on: on, color: color, pairStart: channel % 2 == 0) {
                    let single = 2 * pair + 1 >= channels
                    if singlePoints || single {
                        model.setMixRoutes(index, onPair: pair, bits ^ point)
                    } else {
                        // Left and right together: as it is, or swapped – again: off.
                        let swapped = (channel % 2 == 0) == right
                        let wanted = swapped ? InputMix.RouteBit.swapped : InputMix.RouteBit.straight
                        model.setMixRoutes(index, onPair: pair, bits == wanted ? 0 : wanted)
                    }
                }
                .help(on ? Text("\(title) plays on \(channel + 1) – click: off") : Text("Play \(title) on \(channel + 1)"))
            }
        }
    }

    /// A mix's point: its side (`right`) to the pair's left or right channel (`toRight`).
    private static func point(right: Bool, toRight: Bool) -> Int {
        switch (right, toRight) {
        case (false, false): return InputMix.RouteBit.leftToLeft
        case (false, true): return InputMix.RouteBit.leftToRight
        case (true, false): return InputMix.RouteBit.rightToLeft
        case (true, true): return InputMix.RouteBit.rightToRight
        }
    }

    /// A cell: a filled dot when on; a line at the start of each pair.
    private func matrixCell(on: Bool, color: Color?, pairStart: Bool, width: CGFloat? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Rectangle().fill(Color.secondary.opacity(0.07))
                RoundedRectangle(cornerRadius: 4)
                    .fill(on ? (color ?? Color.accentColor) : Color.clear)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(on ? 0 : 0.35), lineWidth: 1))
                    .padding(5)
            }
            .frame(width: width ?? cell, height: cell)
            .overlay(alignment: .leading) {
                if pairStart { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
