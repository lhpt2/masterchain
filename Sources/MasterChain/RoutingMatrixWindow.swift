import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// Whether a click in the routing routes a stereo pair (left and right together) or one point:
/// a chain, closed (linked) or open with a slash (unlinked).
struct StereoLinkButton: View {
    @Binding var unlinked: Bool

    var body: some View {
        Button {
            unlinked.toggle()
        } label: {
            HStack(spacing: 4) {
                chain
                unlinked ? Text("Link stereo pairs") : Text("Unlink stereo pairs")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .accessibilityLabel(unlinked ? Text("Stereo pairs unlinked") : Text("Stereo pairs linked"))
        .help(unlinked
              ? "Stereo pairs unlinked: each click sets one point only (also in the menu bar and the routing matrix). Click to link them."
              : "Stereo pairs linked: a click routes left and right together, as they are or swapped. Click to unlink them.")
    }

    /// Closed (linked) or with a slash (unlinked).
    private var chain: some View {
            Image(systemName: "link")
                .foregroundStyle(unlinked ? Color.secondary : Color.accentColor)
                .overlay {
                    if unlinked {
                        // Broken: a slash across it.
                        Rectangle()
                            .frame(width: 1.5)
                            .rotationEffect(.degrees(45))
                            .foregroundStyle(.secondary)
                            .padding(-2)
                    }
                }
                .frame(width: 18, height: 18)
    }
}

/// A small routing matrix, as in REAPER, in two parts: the input routing (applications, inputs
/// and MasterChain devices into the mixes and the stereo mix) and the output routing (the
/// stereo mix's and the mixes' L and R onto the output channels; a click sets a pair's left and
/// right together, or – with every point on its own – just that point; ⇄ swaps a pair's left
/// and right). Inputs reach the outputs only through a mix.
@MainActor
final class RoutingMatrixWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Follows "Glass windows".
    private var glass: AnyCancellable?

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
            glass = WindowGlass.follow(window, model: model)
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

    var body: some View {
        let channels = model.outputChannelCount
        VStack(alignment: .leading, spacing: 8) {
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Input routing").font(.headline)
                    Text("Applications, inputs and MasterChain devices into the mixes (an application in no mix plays in the main mix; the tray marks the main mix, where applications without a rule arrive).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    InputMatrix()
                    Divider()
                    HStack {
                        Text("Output routing").font(.headline)
                        Spacer()
                        StereoLinkButton(unlinked: $singlePoints)
                    }
                    Text("The mixes onto the outputs, through the outputs' chains. A click routes left and right together (as they are or swapped; again: off); with “Unlink stereo pairs” (the chain open), only this point. Both sides on one channel: L+R. ⇄ swaps a pair's left and right.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if channels == 0 {
                        Text("Select an output device first.").foregroundStyle(.secondary)
                    } else {
                        OutputMatrix(channels: 0..<channels, mixes: Array(model.inputMixes.indices))
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(10)
            }
        }
        .padding(12)
        .frame(minWidth: 420, minHeight: 300)
    }
}

/// The input routing: what can be in a mix (applications, inputs, MasterChain devices) down,
/// the stereo mix and the mixes across; a click puts a source in or takes it out.
struct InputMatrix: View {
    @EnvironmentObject private var model: RouterModel

    private let cell: CGFloat = 24
    private let labelWidth: CGFloat = 170
    private let columnWidth: CGFloat = 70

    /// The sources that can be routed: the applications playing or in a mix, the inputs, the
    /// MasterChain devices.
    private var sources: [MixSource.Kind] {
        var kinds: [MixSource.Kind] = []
        var seen = Set<String>()
        func add(_ kind: MixSource.Kind) {
            if seen.insert(kind.key).inserted { kinds.append(kind) }
        }
        for source in model.stereoMixApps() { add(source.kind) }
        for mix in model.inputMixes { for source in mix.sources { add(source.kind) } }
        for (index, _) in model.inputNames.enumerated() { add(.input(channel: index)) }
        for device in MasterChainDevices.usable() { add(.device(uid: device.uid, name: device.name)) }
        return kinds
    }

    var body: some View {
        let kinds = sources
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                column(model.stereoMixName, color: model.pairColor(RouterModel.stereoMixChain), mix: model.stereoMix.id)
                ForEach(model.inputMixes.indices, id: \.self) { index in
                    column(model.mixName(index), color: model.pairColor(RouterModel.mixChainBase + index), mix: model.inputMixes[index].id)
                }
            }
            .padding(.bottom, 4)
            ForEach(kinds, id: \.key) { kind in
                HStack(spacing: 0) {
                    Text(model.sourceName(kind))
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: labelWidth, alignment: .leading)
                    let inStereo = playsInStereoMix(kind)
                    cellButton(on: inStereo, color: model.pairColor(RouterModel.stereoMixChain)) { toStereoMix(kind, on: inStereo) }
                        .help(inStereo ? Text("In \(model.stereoMixName) (it takes what plays in no other mix)") : Text("Into \(model.stereoMixName) (out of its mixes)"))
                    ForEach(model.inputMixes.indices, id: \.self) { index in
                        let mix = model.inputMixes[index]
                        let on = mix.sources.contains { $0.kind.key == kind.key }
                        cellButton(on: on, color: model.pairColor(RouterModel.mixChainBase + index)) {
                            if on {
                                if let source = mix.sources.first(where: { $0.kind.key == kind.key }) { model.removeSource(source.id, from: mix.id) }
                            } else {
                                model.addSource(kind, to: mix.id)
                            }
                        }
                        .help(on ? Text("In \(model.mixName(index)) – click: out") : Text("Into \(model.mixName(index))"))
                    }
                }
            }
        }
    }

    private func column(_ title: String, color: Color?, mix: UUID) -> some View {
        HStack(spacing: 3) {
            if let color { Circle().fill(color).frame(width: 7, height: 7) }
            FirstContactBadge(mix: mix)
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: columnWidth)
    }

    /// An application plays in the stereo mix while it is in no mix; an input or a device when
    /// the stereo mix has it.
    private func playsInStereoMix(_ kind: MixSource.Kind) -> Bool {
        let inMixes = model.inputMixes.contains { $0.sources.contains { $0.kind.key == kind.key } }
        if case .app = kind { return !inMixes }
        return model.effectiveStereoMix.sources.contains { $0.kind.key == kind.key }
    }

    /// Into the stereo mix: out of the mixes it is in. Out of it: an application needs a mix
    /// (it stays); an input or a device leaves it.
    private func toStereoMix(_ kind: MixSource.Kind, on: Bool) {
        if on {
            if case .app = kind { return }
            if let source = model.stereoMix.sources.first(where: { $0.kind.key == kind.key }) {
                model.removeSource(source.id, from: model.stereoMix.id)
            }
            return
        }
        let memberships = model.inputMixes.compactMap { mix in mix.sources.first { $0.kind.key == kind.key }.map { (mix.id, $0) } }
        if let first = memberships.first {
            model.moveSource(first.1.id, from: first.0, to: model.stereoMix.id)
            for other in memberships.dropFirst() { model.removeSource(other.1.id, from: other.0) }
        } else {
            model.addSource(kind, to: model.stereoMix.id)
        }
    }

    private func cellButton(on: Bool, color: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Rectangle().fill(Color.secondary.opacity(0.07))
                RoundedRectangle(cornerRadius: 4)
                    .fill(on ? (color ?? Color.accentColor) : Color.clear)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(on ? 0 : 0.35), lineWidth: 1))
                    .frame(width: cell - 10, height: cell - 10)
            }
            .frame(width: columnWidth, height: cell)
            .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The output routing: the stereo mix's and the mixes' L and R down, output channels across
/// (grouped by pair). Also small, for one pair, in the menu.
struct OutputMatrix: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("routingMatrixSinglePoints") private var singlePoints = false
    /// The channels shown (a pair's two in the menu).
    let channels: Range<Int>
    /// The mixes shown (indices).
    let mixes: [Int]
    var cell: CGFloat = 24
    var labelWidth: CGFloat = 150
    var showsHeader = true
    /// The channels down and the stereo mix's and the mixes' sides across (the menu: wide and
    /// low), instead of the other way round.
    var transposed = false

    /// All of the interface's channels (a single last one plays L+R).
    private var channelCount: Int { model.outputChannelCount }

    var body: some View {
        if transposed {
            transposedBody
        } else {
            normalBody
        }
    }

    /// Channels down, sides across: a column pair per entity (its L and R) under its name.
    private var transposedBody: some View {
        let entities: [(title: String, color: Color?, mix: Int?, id: UUID)] =
            [(model.stereoMixName, model.pairColor(RouterModel.stereoMixChain), nil, model.stereoMix.id)]
            + mixes.filter { $0 < model.inputMixes.count }.map { (model.mixName($0), model.pairColor(RouterModel.mixChainBase + $0), $0, model.inputMixes[$0].id) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(entities.indices, id: \.self) { i in
                    HStack(spacing: 2) {
                        if let color = entities[i].color { Circle().fill(color).frame(width: 6, height: 6) }
                        FirstContactBadge(mix: entities[i].id)
                        Text(entities[i].title).font(.caption2.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(width: 2 * cell)
                    .help(Text(entities[i].title))
                }
            }
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(entities.indices, id: \.self) { _ in
                    Text(verbatim: "L").font(.caption2).foregroundStyle(.secondary).frame(width: cell)
                    Text(verbatim: "R").font(.caption2).foregroundStyle(.secondary).frame(width: cell)
                }
            }
            ForEach(Array(channels), id: \.self) { channel in
                HStack(spacing: 0) {
                    Text(channelCount == 1 || 2 * (channel / 2) + 1 >= channelCount ? "\(channel + 1)"
                         : (channel % 2 == 0 ? "L \(channel + 1)" : "R \(channel + 1)"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: labelWidth, alignment: .leading)
                    ForEach(entities.indices, id: \.self) { i in
                        if let mix = entities[i].mix {
                            mixCell(mix, right: false, channel: channel, groupStart: true)
                            mixCell(mix, right: true, channel: channel, groupStart: false)
                        } else {
                            stereoCell(right: false, channel: channel, groupStart: true)
                            stereoCell(right: true, channel: channel, groupStart: false)
                        }
                    }
                }
            }
        }
    }

    private var normalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader { header() }
            stereoRow(right: false)
            stereoRow(right: true)
            ForEach(mixes, id: \.self) { index in
                if index < model.inputMixes.count {
                    mixRow(index, right: false)
                    mixRow(index, right: true)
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
        let title = model.stereoMixName + (right ? " R" : " L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color = model.pairColor(RouterModel.stereoMixChain) { Circle().fill(color).frame(width: 7, height: 7) }
                FirstContactBadge(mix: model.stereoMix.id)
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
        let title = model.stereoMixName + (right ? " R" : " L")
        let on = Self.sides(model.source(for: channel)).contains(right)
        return matrixCell(on: on, color: model.pairColor(RouterModel.stereoMixChain), pairStart: groupStart) {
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

    /// An input mix's left or right side: a cell per channel – its four points on each pair.
    private func mixRow(_ index: Int, right: Bool) -> some View {
        let color = model.pairColor(RouterModel.mixChainBase + index)
        let title = model.mixName(index) + (right ? " R" : " L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color { Circle().fill(color).frame(width: 7, height: 7) }
                if index < model.inputMixes.count { FirstContactBadge(mix: model.inputMixes[index].id) }
                Text(title).font(cell < 22 ? .caption : .callout).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(Array(channels), id: \.self) { channel in
                mixCell(index, right: right, channel: channel, groupStart: channel % 2 == 0)
            }
        }
    }

    /// A mix's side on a channel: one of its four points on the channel's pair.
    /// (A mix that is gone meanwhile – the list of mixes shown may lag a moment behind: an empty
    /// cell.)
    @ViewBuilder
    private func mixCell(_ index: Int, right: Bool, channel: Int, groupStart: Bool) -> some View {
        if index < model.inputMixes.count {
            liveMixCell(index, right: right, channel: channel, groupStart: groupStart)
        } else {
            Color.clear.frame(width: cell, height: cell)
        }
    }

    private func liveMixCell(_ index: Int, right: Bool, channel: Int, groupStart: Bool) -> some View {
        let mix = model.inputMixes[index]
        let color = model.pairColor(RouterModel.mixChainBase + index)
        let title = model.mixName(index) + (right ? " R" : " L")
        let pair = channel / 2
        let point = Self.point(right: right, toRight: channel % 2 == 1)
        let bits = mix.routes(onPair: pair)
        let on = bits & point != 0
        return matrixCell(on: on, color: color, pairStart: groupStart) {
            let single = 2 * pair + 1 >= channelCount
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

/// Marks the main mix (where applications without a rule arrive).
struct FirstContactBadge: View {
    @EnvironmentObject private var model: RouterModel
    let mix: UUID

    var body: some View {
        if model.defaultMix == mix {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .help("Main mix: applications without a rule arrive here")
        }
    }
}
