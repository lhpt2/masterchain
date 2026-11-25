import AppKit
import MasterChainCore
import SwiftUI

/// A small routing matrix, as in REAPER: the output channels across (grouped by pair), what
/// can play on them down – the stereo mix's L and R (both on a channel: L+R) and the
/// interface's inputs. A click sets a pair's left and right together (as they are, or
/// swapped), or – with every point on its own – just that point. ⇄ swaps a pair's left and right.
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
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

struct RoutingMatrixView: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("routingMatrixSinglePoints") private var singlePoints = false

    var body: some View {
        let channels = model.outputChannelCount
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Route channels individually", isOn: $singlePoints)
                .toggleStyle(.checkbox)
                .help("Off: a click routes a stereo pair – left and right together, as they are or swapped. On: each click sets one point only.")
            if channels == 0 {
                Text("Select an output device first.").foregroundStyle(.secondary)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    OutputMatrix(channels: 0..<channels).padding(10)
                }
            }
            Text("A channel plays the stereo mix (its L, its R, or both: L+R) or an input. A click routes left and right together (as they are or swapped; again: off); with “Route channels individually”, only this point. ⇄ swaps a pair's left and right.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
        .padding(12)
        .frame(minWidth: 360, minHeight: 220)
    }
}

/// The routing: the stereo mix's L and R and the inputs down, output channels across.
struct OutputMatrix: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("routingMatrixSinglePoints") private var singlePoints = false
    /// The channels shown (a pair's two in the menu).
    let channels: Range<Int>
    var cell: CGFloat = 24
    var labelWidth: CGFloat = 150
    var showsHeader = true

    /// All of the interface's channels (a single last one plays L+R).
    private var channelCount: Int { model.outputChannelCount }

    var body: some View { normalBody }

    private var normalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header() }
            stereoRow(right: false)
            stereoRow(right: true)
            if !model.inputNames.isEmpty {
                Text("Inputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8).padding(.bottom, 2)
                ForEach(Array(model.inputNames.enumerated()), id: \.offset) { index, name in
                    inputRow(name, index)
                }
            }
        }
    }

    /// The pairs (with their color and ⇄), then the channels' numbers.
    private func header() -> some View {
        let pairs = Array(Set(channels.map { $0 / 2 })).sorted()
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(pairs, id: \.self) { pair in
                    let width = cell * CGFloat(min(2, channelCount - 2 * pair))
                    HStack(spacing: 2) {
                        if let color = model.pairColor(pair) {
                            Circle().fill(color).frame(width: 7, height: 7)
                        }
                        Text(model.pairLabel(pair)).font(.caption2.weight(.semibold)).monospacedDigit()
                        if 2 * pair + 1 < channelCount {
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
                ForEach(Array(channels), id: \.self) { channel in
                    Text("\(channel + 1)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: cell)
                }
            }
        }
        .padding(.bottom, 4)
    }

    /// The stereo mix's left or right side: a cell per channel (both on a channel: L+R).
    private func stereoRow(right: Bool) -> some View {
        let title = right ? String(localized: "Stereo mix R") : String(localized: "Stereo mix L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                
                Text(title).font(cell < 22 ? .caption : .callout).lineLimit(1)
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(Array(channels), id: \.self) { channel in
                stereoCell(right: right, channel: channel, groupStart: channel % 2 == 0)
            }
        }
    }

    /// The stereo mix's side on a channel.
    private func stereoCell(right: Bool, channel: Int, groupStart: Bool) -> some View {
        let title = right ? String(localized: "Stereo mix R") : String(localized: "Stereo mix L")
        let on = Self.sides(model.source(for: channel)).contains(right)
        return matrixCell(on: on, color: Color.accentColor, pairStart: groupStart) {
            stereoClick(right: right, channel: channel, on: on)
        }
        .help(on ? Text("\(title) plays on \(channel + 1) – click: off") : Text("Play \(title) on \(channel + 1)"))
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

    private func stereoClick(right: Bool, channel: Int, on: Bool) {
        let pair = channel / 2
        let left = 2 * pair
        let single = left + 1 >= channelCount
        if singlePoints || single {
            // This point alone: the side on or off this channel (both: L+R).
            var sides = Self.sides(model.source(for: channel))
            if on { sides.remove(right) } else { sides.insert(right) }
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

    /// One of the interface's inputs: a cell per channel (the channel's one source; click
    /// again: off).
    private func inputRow(_ title: String, _ index: Int) -> some View {
        HStack(spacing: 0) {
            Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
                .frame(width: labelWidth, alignment: .leading)
            ForEach(Array(channels), id: \.self) { channel in
                let on = model.source(for: channel) == .input(index)
                matrixCell(on: on, color: model.pairColor(channel / 2), pairStart: channel % 2 == 0) {
                    model.setSource(on ? .off : .input(index), for: channel)
                }
                .help(on ? Text("\(title) plays on \(channel + 1) – click: off") : Text("Play \(title) on \(channel + 1)"))
            }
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
                    .padding(cell < 22 ? 3 : 5)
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
