import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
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
                unlinked ? Text("Link channels") : Text("Unlink channels")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .accessibilityLabel(unlinked ? Text("Channels unlinked") : Text("Channels linked"))
        .help(unlinked
            ? "Channels unlinked: each click sets one point only (also in the menu bar and the routing matrix). Click to link them."
            : "Channels linked: a click routes left and right together, as they are or swapped; a multichannel mix into another mix takes its channels from 3 on along onto the same ones there. Click to unlink them.")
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
/// and MasterChain devices into the mixes) and the output routing (the mixes' L and R onto the
/// output channels; a click sets a pair's left and
/// right together, or – with every point on its own – just that point; ⇄ swaps a pair's left
/// and right). Inputs reach the outputs only through a mix.
@MainActor
struct RoutingMatrixView: View {
    @Environment(RouterModel.self) private var model
    /// Every point on its own; otherwise a click sets a pair's left and right together (as they
    /// are, or swapped).
    @AppStorage(Keys.routingMatrixSinglePoints) private var singlePoints = false
    /// The matrices' size (the window fits it, when it opens), their own widths (the texts wrap
    /// to them), and the room they are shown in (they are centered in it).
    @State private var contentSize = CGSize.zero
    @State private var matrixWidths: [String: CGFloat] = [:]

    var body: some View {
        let channels = model.outputChannelCount
        VStack(alignment: .leading, spacing: 8) {
            // The room it is given, read from outside the scroll view (no feedback into its size).
            GeometryReader { room in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Input routing").font(.headline)
                        Text("Applications, inputs and MasterChain devices into the mixes. “New applications”: the mixes applications without a rule arrive in (several; the tray marks them). “Everything else”: what plays in no mix of its own – system sounds, applications without a strip.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        InputMatrix()
                            .fixedSize()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { matrixWidths["in"] = $0 }
                        Divider()
                        HStack {
                            Text("Output routing").font(.headline)
                            Spacer()
                            StereoLinkButton(unlinked: $singlePoints)
                        }
                        Text("The mixes onto the outputs, through the outputs' chains. A click routes left and right together (as they are or swapped; again: off); with “Unlink channels” (the chain open), only this point; linked, a multichannel mix into another one takes its channels from 3 on along. Both sides on one channel: L+R. ⇄ swaps a pair's left and right. On the right, the mixes as targets: a mix into another one (after its fader and post-fader chain; no loops).")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if channels == 0 {
                            Text("Select an output device first.").foregroundStyle(.secondary)
                        } else {
                            OutputMatrix(channels: 0 ..< channels, mixes: Array(model.inputMixes.indices), showsMixTargets: true)
                                .fixedSize()
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { matrixWidths["out"] = $0 }
                        }
                        Divider()
                        Text("Mute groups").font(.headline)
                        Text("Strips (mixes, sources, outputs) in a mute group get its mute button in their strips: it mutes them all.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        GroupMatrix(kind: .mute)
                            .fixedSize()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { matrixWidths["mute"] = $0 }
                        Divider()
                        Text("Fader links").font(.headline)
                        Text("Linked strips' faders move together, all at the same value.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        GroupMatrix(kind: .link)
                            .fixedSize()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { matrixWidths["link"] = $0 }
                    }
                    // As wide as the matrices (the texts wrap to that), at least a readable width.
                    .frame(width: max(420, matrixWidths.values.max() ?? 0), alignment: .leading)
                    .padding(10)
                    .measuresScrollContent($contentSize)
                    // Narrower than the room: centered.
                    .frame(minWidth: room.size.width, alignment: .top)
                }
                .reportsScrollFit(content: contentSize)
            }
        }
        .padding(12)
        .frame(minWidth: 420, minHeight: 300)
    }
}

/// The input routing: what can be in a mix (applications, inputs, MasterChain devices) down,
/// the mixes across; a click puts a source in or takes it out.
struct InputMatrix: View {
    @Environment(RouterModel.self) private var model

    private let cell: CGFloat = 24
    private let labelWidth: CGFloat = 170
    private let columnWidth: CGFloat = 70

    /// The sources that can be routed, always in the same order (so a row stays where it is when
    /// it goes into a mix or out of one): the applications (playing or in a mix, by name), the
    /// inputs (each pair after its channels), the MasterChain devices (by name), the rest. Each
    /// once: by key, and a row not in any mix that has the name of one that is (an application
    /// under a helper's ID, a device made anew) is left out.
    private var sources: [MixSource.Kind] {
        let inMixes = model.inputMixes.flatMap(\.sources).map(\.kind)
        var seen = Set<String>()
        var apps: [MixSource.Kind] = [], pairs: [MixSource.Kind] = [], devices: [MixSource.Kind] = [], rest: [MixSource.Kind] = []
        for kind in inMixes + model.appsInNoMix().map(\.kind) + MasterChainDevices.usable().map({ .device(uid: $0.uid, name: $0.name) }) {
            guard seen.insert(kind.key).inserted, !model.isGoneMasterChainDevice(kind) else { continue }
            switch kind {
            case .app: apps.append(kind)
            case .inputPair: pairs.append(kind)
            case .device: devices.append(kind)
            case .input: break
            case .others: rest.append(kind)
            }
        }
        let routed = Set(inMixes.map(\.key))
        func tidy(_ kinds: [MixSource.Kind]) -> [MixSource.Kind] {
            let routedNames = Set(kinds.filter { routed.contains($0.key) }.map { model.sourceName($0) })
            return kinds.filter { routed.contains($0.key) || !routedNames.contains(model.sourceName($0)) }
                .sorted { model.sourceName($0).localizedStandardCompare(model.sourceName($1)) == .orderedAscending }
        }
        var inputs: [MixSource.Kind] = []
        for channel in model.inputNames.indices {
            inputs.append(.input(channel: channel))
            if channel % 2 == 1, let pair = pairs.first(where: { $0.key == MixSource.Kind.inputPair(firstChannel: channel - 1).key }) {
                inputs.append(pair)
            }
        }
        // Pairs beyond the inputs there are now (another interface): at the end of the inputs.
        inputs += pairs.filter { pair in !inputs.contains { $0.key == pair.key } }
        // Everything else first: where the applications without a mix of their own play.
        return rest + tidy(apps) + inputs + tidy(devices)
    }

    /// The inputs that would feed back (read afresh: the combined interfaces can change).
    private var feedbackInputs: Set<Int> {
        InterfaceCombination.current?.feedbackInputs(isLoopback: CA.isLoopback(uid:)) ?? []
    }

    var body: some View {
        let kinds = sources
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(model.inputMixes.indices, id: \.self) { index in
                    column(model.mixName(index), color: model.pairColor(RouterModel.mixChainBase + index), mix: model.inputMixes[index].id)
                }
            }
            .padding(.bottom, 4)
            newAppsRow
            ForEach(kinds, id: \.key) { kind in
                let feedback = RouterModel.source(kind, uses: feedbackInputs)
                HStack(spacing: 0) {
                    HStack(spacing: 4) {
                        if feedback {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.orange)
                                .accessibilityLabel(Text("Would feed back"))
                        }
                        Text(model.sourceName(kind))
                            .font(.callout)
                            .lineLimit(1)
                            .helpWhenTruncated(model.sourceName(kind))
                            .truncationMode(.middle)
                    }
                    .frame(width: labelWidth, alignment: .leading)
                    .help(kind == .others ? Text(RouterModel.everythingElseHelp) : feedback ? Text("This input is a loopback device's (BlackHole, a MasterChain device …) that MasterChain also plays on: it would feed MasterChain back into itself, so it stays silent. Take it out, or the device out of the combined interfaces.") : Text(""))
                    ForEach(model.inputMixes.indices, id: \.self) { index in
                        let mix = model.inputMixes[index]
                        let on = mix.sources.contains { $0.kind.key == kind.key }
                        // Everything else stays in one mix at least.
                        let lastMain = kind == .others && on && model.everythingElseMixes.count <= 1
                        cellButton(on: on, color: feedback ? .orange : model.pairColor(RouterModel.mixChainBase + index),
                                   blocked: (feedback && !on) || lastMain)
                        {
                            if on {
                                if let source = mix.sources.first(where: { $0.kind.key == kind.key }) {
                                    model.removeSource(source.id, from: mix.id)
                                }
                            } else {
                                model.addSource(kind, to: mix.id)
                            }
                        }
                        .help(cellHelp(kind, mix: model.mixName(index), on: on, feedback: feedback, lastMain: lastMain))
                    }
                }
                // The two rows that aren't single sources (new applications, everything else) set
                // apart from the sources below.
                .background(kind == .others ? RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.06))
                    : model.mixerState.highlightsUnassigned && model.isUnassigned(kind)
                    ? RoundedRectangle(cornerRadius: 4).fill(Color.orange.opacity(0.25)) : nil)
                .animation(.easeInOut(duration: 0.3), value: model.mixerState.highlightsUnassigned)
                .padding(.bottom, kind == .others ? 4 : 0)
                .overlay(alignment: .bottom) {
                    if kind == .others {
                        Divider()
                    }
                }
                .padding(.bottom, kind == .others ? 4 : 0)
            }
        }
    }

    /// Where applications that start playing without a rule arrive: not a source, a choice of
    /// mixes (several; one stays) – above the sources, set apart.
    private var newAppsRow: some View {
        HStack(spacing: 0) {
            Label("New applications", systemImage: "tray.and.arrow.down.fill")
                .font(.callout)
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: labelWidth, alignment: .leading)
                .help("Applications that start playing without a rule of their own arrive in the marked mixes – a strip in each, the same chain")
            ForEach(model.inputMixes.indices, id: \.self) { index in
                let id = model.inputMixes[index].id
                let on = model.isNewAppMix(id)
                let last = on && model.newAppMixes.count <= 1
                cellButton(on: on, color: model.pairColor(RouterModel.mixChainBase + index), blocked: last) {
                    model.setNewAppMix(id, !on)
                }
                .help(last ? Text("New applications arrive in one mix at least – mark another mix first")
                    : on ? Text("New applications arrive in \(model.mixName(index)) – click: not any more")
                    : Text("New applications arrive in \(model.mixName(index)) as well"))
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.06)))
        .padding(.bottom, 2)
    }

    private func cellHelp(_ kind: MixSource.Kind, mix: String, on: Bool, feedback: Bool, lastMain: Bool) -> Text {
        if lastMain {
            return Text("Everything else plays in one mix at least – route it into another mix first")
        }
        if kind == .others {
            return on ? Text("Everything else (what plays in no mix of its own) plays in \(mix) – click: out")
                : Text("Everything else (what plays in no mix of its own) into \(mix) as well")
        }
        if feedback {
            return on ? Text("In \(mix), silent: it would feed back – click: out") : Text("Would feed back into MasterChain")
        }
        return on ? Text("In \(mix) – click: out") : Text("Into \(mix)")
    }

    private func column(_ title: String, color: Color?, mix: UUID) -> some View {
        MatrixColumnTitle(title: title, color: color, mix: mix)
            .frame(width: columnWidth)
    }

    private func cellButton(on: Bool, color: Color?, blocked: Bool = false, action: @escaping () -> Void) -> some View {
        MatrixCell(on: on, color: color, width: columnWidth, height: cell, action: action)
            .disabled(blocked)
            .opacity(blocked ? 0.4 : 1)
    }
}

/// The mute groups or fader links down, every fader strip across (mixes, sources, outputs); a click puts a mix in or takes it out.
struct GroupMatrix: View {
    @Environment(RouterModel.self) private var model
    let kind: MixerGroup.Kind
    /// The mix whose sources' popover is open.
    @State private var sourcesOf: UUID?

    private let cell: CGFloat = 24
    private let labelWidth: CGFloat = 170
    private let columnWidth: CGFloat = 70

    var body: some View {
        let groups = model.mixerGroups.filter { $0.kind == kind }
        let all = model.groupableStrips
        // Sources stay out of the columns (there can be many): each mix has them in a popover.
        let strips = all.filter { $0.inMix == nil }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(strips) { strip in
                    MatrixColumnTitle(title: strip.shortTitle ?? strip.title, color: strip.color)
                        .frame(width: columnWidth)
                        // Outputs show only their numbers: the name on hover.
                        .help(strip.shortTitle == nil ? Text(verbatim: "") : Text(verbatim: strip.title))
                }
            }
            // A mix's sources: shown or folded, with how many of them are in a group.
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(strips) { strip in
                    Group {
                        if strip.sources > 0 {
                            let sources = all.filter { $0.inMix == strip.id }
                            let inGroups = sources.filter { source in groups.contains { $0.members.contains(source.id) } }.count
                            Button {
                                sourcesOf = strip.id
                            } label: {
                                Label(inGroups > 0 ? "\(strip.sources) (\(inGroups))" : "\(strip.sources)", systemImage: "chevron.down")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .help(Text("The mix's sources in these groups (in brackets: how many are in one)"))
                            .popover(isPresented: Binding(get: { sourcesOf == strip.id }, set: { if !$0 { sourcesOf = nil } })) {
                                SourceGroupList(sources: sources, groups: groups)
                            }
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: columnWidth, height: 16)
                }
            }
            .padding(.bottom, 4)
            ForEach(groups) { group in
                HStack(spacing: 0) {
                    HStack(spacing: 4) {
                        TextField("Name", text: Binding(get: { group.name },
                                                        set: { name in model.updateGroup(group.id) { $0.name = name } }))
                            .textFieldStyle(.plain)
                            .font(.callout)
                        Button {
                            model.removeGroup(group.id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete this group")
                    }
                    .padding(.trailing, 6)
                    .frame(width: labelWidth, alignment: .leading)
                    ForEach(strips) { strip in
                        let on = group.members.contains(strip.id)
                        MatrixCell(on: on, color: strip.color, width: columnWidth, height: cell) {
                            model.toggleMember(strip.id, of: group.id)
                        }
                        .help(on ? Text("\(strip.title) is in \(group.name) – click: out") : Text("\(strip.title) into \(group.name)"))
                    }
                }
            }
            Button {
                model.addGroup(kind)
            } label: {
                Label(kind == .mute ? "New mute group" : "New fader link", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .padding(.top, 4)
        }
    }
}

/// A mix's sources down, the groups across (in a popover: the matrix stays narrow).
private struct SourceGroupList: View {
    @Environment(RouterModel.self) private var model
    let sources: [RouterModel.GroupableStrip]
    let groups: [MixerGroup]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            GridRow {
                Color.clear.frame(width: 1, height: 1)
                ForEach(groups) { group in
                    Text(group.name).font(.caption.weight(.semibold))
                }
            }
            ForEach(sources) { source in
                GridRow {
                    Text(source.title.split(separator: ": ", maxSplits: 1).last.map(String.init) ?? source.title)
                        .lineLimit(1)
                        .helpWhenTruncated(source.title)
                    ForEach(groups) { group in
                        // The current state from the model (the popover's copy would be stale).
                        let on = model.mixerGroups.first { $0.id == group.id }?.members.contains(source.id) ?? false
                        MatrixCell(on: on, color: source.color, width: 24, height: 20) {
                            model.toggleMember(source.id, of: group.id)
                        }
                    }
                }
            }
        }
        .padding(10)
    }
}

/// The output routing: the mixes' L and R down, output channels across
/// (grouped by pair). Also small, for one pair, in the menu.
struct OutputMatrix: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.routingMatrixSinglePoints) private var singlePoints = false
    /// The matrices' size (to grow the window to, when it opens).
    @State private var contentSize = CGSize.zero
    /// The channels shown (a pair's two in the menu).
    let channels: Range<Int>
    /// The mixes shown (indices).
    let mixes: [Int]
    var cell: CGFloat = 24
    var labelWidth: CGFloat = 150
    var showsHeader = true
    /// The channels down and the mixes' sides across (the menu: wide and
    /// low), instead of the other way round.
    var transposed = false
    /// The mixes as targets too, after the channels (a mix into another one: nested).
    var showsMixTargets = false

    /// The mixes a mix can play into (the engine runs 16).
    private var targetMixes: [Int] {
        showsMixTargets && model.inputMixes.count > 1
            ? Array(model.inputMixes.indices.prefix(InputMix.maxMixes))
            : []
    }

    /// All of the interface's channels (a single last one plays L+R).
    private var channelCount: Int {
        model.outputChannelCount
    }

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
            mixes.filter { $0 < model.inputMixes.count }.map { (model.mixName($0), model.pairColor(RouterModel.mixChainBase + $0), $0, model.inputMixes[$0].id) }
        return VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                HStack(spacing: 0) {
                    Color.clear.frame(width: labelWidth, height: 1)
                    ForEach(entities.indices, id: \.self) { i in
                        HStack(spacing: 2) {
                            if let color = entities[i].color {
                                Circle().fill(color).frame(width: 6, height: 6)
                            }
                            FirstContactBadge(mix: entities[i].id)
                            Text(entities[i].title).font(.caption2.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                            .helpWhenTruncated(entities[i].title)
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
                        }
                    }
                }
            }
        }
    }

    private var normalBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                header()
            }
            ForEach(mixes, id: \.self) { index in
                if index < model.inputMixes.count {
                    mixRow(index, right: false)
                    mixRow(index, right: true)
                    // A surround mix: a row for each of its further channels (stereo ones keep two).
                    let mix = model.inputMixes[index]
                    ForEach(2 ..< max(2, mix.channels), id: \.self) { channel in
                        channelRow(index, channel: channel)
                    }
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
                        // The numbers; the name in the tooltip (the columns are narrow).
                        Text(model.pairLabel(pair)).font(.caption2.weight(.semibold)).monospacedDigit()
                            .help(model.outputPairTitle(pair))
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
                ForEach(targetMixes, id: \.self) { target in
                    HStack(spacing: 2) {
                        if let color = model.pairColor(RouterModel.mixChainBase + target) {
                            Circle().fill(color).frame(width: 7, height: 7)
                        }
                        Text(model.mixName(target)).font(.caption2.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                        .helpWhenTruncated(model.mixName(target))
                    }
                    .frame(width: CGFloat(targetWidth(target)) * cell)
                    .help(Text("Into \(model.mixName(target)) (nested, after the fader)"))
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
                ForEach(targetMixes, id: \.self) { target in
                    let count = targetWidth(target)
                    ForEach(0 ..< count, id: \.self) { channel in
                        Text(verbatim: InputMix.channelName(channel, of: count)).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.6).frame(width: cell)
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    /// An input mix's left or right side: a cell per channel – its four points on each pair.
    private func mixRow(_ index: Int, right: Bool) -> some View {
        let color = model.pairColor(RouterModel.mixChainBase + index)
        let title = model.mixName(index) + (right ? " R" : " L")
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color {
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                if index < model.inputMixes.count {
                    FirstContactBadge(mix: model.inputMixes[index].id)
                }
                Text(title).font(cell < 22 ? .caption : .callout).lineLimit(1).truncationMode(.middle)
                .helpWhenTruncated(title)
                // On the left side's row: the mix on all outputs at once (again: on none).
                if !right, index < model.inputMixes.count, model.pairCount > 1 {
                    let mix = model.inputMixes[index]
                    let all = (0 ..< model.pairCount).allSatisfy { mix.outputPairs.contains($0) }
                    Spacer(minLength: 0)
                    Button {
                        model.setMixOnAllOutputs(mix.id)
                    } label: {
                        Image(systemName: all ? "arrow.right.square.fill" : "arrow.right.square")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help(all ? Text("\(model.mixName(index)) plays on all outputs – click: on none") : Text("Play \(model.mixName(index)) on all outputs"))
                    .accessibilityLabel(Text("All outputs"))
                }
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(Array(channels), id: \.self) { channel in
                mixCell(index, right: right, channel: channel, groupStart: channel % 2 == 0)
            }
            ForEach(targetMixes, id: \.self) { target in
                nestCell(index, right: right, target: target, toRight: false)
                nestCell(index, right: right, target: target, toRight: true)
                ForEach(2 ..< targetWidth(target), id: \.self) { to in
                    channelNestCell(index, channel: right ? 1 : 0, target: target, to: to)
                }
            }
        }
    }

    /// A further channel of a surround mix (3 on): a cell per output channel and per channel of
    /// the other mixes, each on its own.
    private func channelRow(_ index: Int, channel: Int) -> some View {
        let mix = model.inputMixes[index]
        let color = model.pairColor(RouterModel.mixChainBase + index)
        let title = model.mixName(index) + " " + InputMix.channelName(channel, of: mix.channels)
        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let color {
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                Text(title).font(cell < 22 ? .caption : .callout).lineLimit(1).truncationMode(.middle)
                    .helpWhenTruncated(title)
            }
            .frame(width: labelWidth, alignment: .leading)
            ForEach(Array(channels), id: \.self) { output in
                let on = mix.outputs(ofChannel: channel).contains(output)
                matrixCell(on: on, color: color, pairStart: output % 2 == 0) {
                    model.updateMix(mix.id) { $0.setOutput(output, ofChannel: channel, !on) }
                }
                .help(on ? Text("\(title) plays on \(output + 1) – click: off") : Text("Play \(title) on \(output + 1)"))
            }
            ForEach(targetMixes, id: \.self) { target in
                ForEach(0 ..< targetWidth(target), id: \.self) { to in
                    channelNestCell(index, channel: channel, target: target, to: to)
                }
            }
        }
    }

    /// The columns of a mix as a target: its channels (at least its two).
    private func targetWidth(_ target: Int) -> Int {
        target < model.inputMixes.count ? model.inputMixes[target].channels : 2
    }

    /// One channel of a mix into one channel of another (each point on its own). Not into
    /// itself, nor into one that plays into it.
    @ViewBuilder
    private func channelNestCell(_ index: Int, channel: Int, target: Int, to: Int) -> some View {
        if index < model.inputMixes.count, target < model.inputMixes.count, index != target {
            let mixes = model.inputMixes
            let mix = mixes[index], other = mixes[target]
            let title = model.mixName(index) + " " + InputMix.channelName(channel, of: mix.channels)
            let into = model.mixName(target) + " " + InputMix.channelName(to, of: other.channels)
            let on = mix.targets(ofChannel: channel, intoMix: other.id, of: other.channels).contains(to)
            let loop = !mix.intoMixes.contains(other.id) && mixes.wouldNest(mix.id, into: other.id)
            matrixCell(on: on, color: model.pairColor(RouterModel.mixChainBase + target), pairStart: to % 2 == 0) {
                model.updateMix(mix.id) { $0.setTarget(to, ofChannel: channel, intoMix: other.id, of: other.channels, !on) }
            }
            .modifier(nestLook(index, target: target, on: on, loop: loop, title: title, into: into))
        } else {
            Color.secondary.opacity(0.03).frame(width: cell, height: cell)
        }
    }

    /// A point of a mix into another: greyed and disabled where it would make a loop, its tooltip.
    private func nestLook(_ index: Int, target: Int, on: Bool, loop: Bool, title: String, into: String) -> NestLook {
        NestLook(loop: loop, help: loop ? Text("\(model.mixName(target)) plays into \(model.mixName(index)): that would be a loop")
            : on ? Text("\(title) plays into \(into) – click: off") : Text("Play \(title) into \(into)"))
    }

    /// A mix's side into another mix's left or right (nested). Not into itself, nor into one
    /// that plays into it.
    @ViewBuilder
    private func nestCell(_ index: Int, right: Bool, target: Int, toRight: Bool) -> some View {
        if index < model.inputMixes.count, target < model.inputMixes.count, index != target {
            let mixes = model.inputMixes
            let mix = mixes[index], other = mixes[target]
            let title = model.mixName(index) + (right ? " R" : " L")
            let into = model.mixName(target) + (toRight ? " R" : " L")
            let point = Self.point(right: right, toRight: toRight)
            let bits = mix.routes(intoMix: other.id)
            let on = bits & point != 0
            let loop = bits == 0 && mixes.wouldNest(mix.id, into: other.id)
            matrixCell(on: on, color: model.pairColor(RouterModel.mixChainBase + target), pairStart: !toRight) {
                let new: Int
                if singlePoints {
                    new = bits ^ point
                } else {
                    let wanted = toRight == right ? InputMix.RouteBit.straight : InputMix.RouteBit.swapped
                    new = bits == wanted ? 0 : wanted
                }
                model.updateMix(mix.id) { mix in
                    if singlePoints {
                        mix.setRoutes(intoMix: other.id, new)
                    } else {
                        // Linked: its other channels come and go with left and right.
                        mix.intoChannels[other.id.uuidString] = nil
                        mix.setRoutes(intoMix: other.id, new)
                        mix.linkChannels(intoMix: other.id, of: other.channels)
                    }
                }
            }
            .modifier(nestLook(index, target: target, on: on, loop: loop, title: title, into: into))
        } else {
            Color.secondary.opacity(0.03).frame(width: cell, height: cell)
                .overlay(alignment: .leading) {
                    if !toRight { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1) }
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
        case (false, false): InputMix.RouteBit.leftToLeft
        case (false, true): InputMix.RouteBit.leftToRight
        case (true, false): InputMix.RouteBit.rightToLeft
        case (true, true): InputMix.RouteBit.rightToRight
        }
    }

    /// A cell: a filled dot when on; a line at the start of each pair.
    private func matrixCell(on: Bool, color: Color?, pairStart: Bool, width: CGFloat? = nil,
                            action: @escaping () -> Void) -> some View
    {
        MatrixCell(on: on, color: color, width: width ?? cell, height: cell, inset: cell < 22 ? 3 : 5,
                   leadingLine: pairStart, action: action)
    }
}

/// A matrix point: a dot filled in its color when on (outlined when off), on a light cell with
/// a line at its left (where a column or pair starts). The input, group and output matrices'.
struct MatrixCell: View {
    let on: Bool
    let color: Color?
    let width: CGFloat
    let height: CGFloat
    /// The dot's distance from the cell's edges (at most the cell's height).
    var inset: CGFloat = 5
    var leadingLine = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Rectangle().fill(Color.secondary.opacity(0.07))
                RoundedRectangle(cornerRadius: 4)
                    .fill(on ? (color ?? Color.accentColor) : Color.clear)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(on ? 0 : 0.35), lineWidth: 1))
                    .frame(width: height - 2 * inset, height: height - 2 * inset)
            }
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                if leadingLine {
                    Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A matrix column's title: its color, the new-applications mark (for a mix), its name.
struct MatrixColumnTitle: View {
    let title: String
    let color: Color?
    var mix: UUID?

    var body: some View {
        HStack(spacing: 3) {
            if let color {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            if let mix {
                FirstContactBadge(mix: mix)
            }
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            .helpWhenTruncated(title)
        }
    }
}

/// Marks the mixes applications without a rule arrive in.
struct FirstContactBadge: View {
    @Environment(RouterModel.self) private var model
    let mix: UUID

    var body: some View {
        if model.isNewAppMix(mix) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .help("Applications that start playing without a rule arrive here")
        }
    }
}

/// A tooltip with the whole text when a one-line text is cut (names in the matrices).
struct HelpWhenTruncated: ViewModifier {
    let text: String
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shown = $0 }
            // Its width uncut, measured unseen.
            .background(alignment: .leading) {
                content.fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 }
            }
            .help(full > shown + 0.5 ? Text(verbatim: text) : Text(verbatim: ""))
    }
}

extension View {
    func helpWhenTruncated(_ text: String) -> some View {
        modifier(HelpWhenTruncated(text: text))
    }
}

/// See `nestLook`.
private struct NestLook: ViewModifier {
    let loop: Bool
    let help: Text

    func body(content: Content) -> some View {
        content
            .disabled(loop)
            .opacity(loop ? 0.35 : 1)
            .help(help)
    }
}
