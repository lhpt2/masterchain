import AppKit
import MasterChainCore
import SwiftUI

/// A small routing matrix, as in REAPER: the output channels across (grouped by pair), what
/// can play on them down – the stereo mix's L, R and L+R and the interface's inputs (one per
/// channel: a click chooses it, another click turns the channel off), and the input mixes' L
/// and R (on a pair as they are, or swapped). ⇄ swaps a pair's left and right.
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

    private let cell: CGFloat = 24
    private let labelWidth: CGFloat = 150

    var body: some View {
        let channels = model.outputChannelCount
        let pairs = (channels + 1) / 2
        VStack(alignment: .leading, spacing: 8) {
            if channels == 0 {
                Text("Select an output device first.").foregroundStyle(.secondary)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        header(pairs: pairs, channels: channels)
                        section(String(localized: "Stereo mix"))
                        sourceRow(String(localized: "Stereo mix L"), .left, channels: channels)
                        sourceRow(String(localized: "Stereo mix R"), .right, channels: channels)
                        sourceRow(String(localized: "Stereo mix L+R"), .mono, channels: channels)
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
            Text("A channel plays one source of the stereo mix or an input (click again: off); mixes are added on the pair (as they are or swapped), through its chain. ⇄ swaps a pair's left and right.")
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

    /// An input mix's left or right side: a cell per channel. On a pair it plays as it is (its
    /// left on the left channel) or swapped; a click chooses that, another click takes it off
    /// the pair.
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
                let single = 2 * pair + 1 >= channels
                // This side on this channel: as it is (L on the pair's left) or swapped.
                let wantsSwapped = !single && (channel % 2 == 0) == right
                let routed = mix.outputPairs.contains(pair)
                let on = routed && (single || mix.isSwapped(onPair: pair) == wantsSwapped)
                matrixCell(on: on, color: color, pairStart: channel % 2 == 0) {
                    if on {
                        model.setMix(index, onPair: pair, false)
                    } else {
                        model.setMixSwapped(index, onPair: pair, wantsSwapped)
                    }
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
