import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// Where each node is drawn (by its ID), for the connections between them.
private struct NodeBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// A source in the graph: one node per application, input or device, with the mixes it is in.
private struct GraphSource: Identifiable {
    let kind: MixSource.Kind
    /// The mixes it is in (the stereo mix included), with its ID there.
    var memberships: [(mix: UUID, source: MixSource)]
    var id: String {
        "source:" + kind.key
    }
}

/// A connection: from a node's right edge to another's left edge.
private struct GraphEdge: Hashable {
    let from: String
    let to: String
    /// The color it is drawn in: the mix's or the pair's (none: the accent color).
    let colorKey: Int?
}

/// The audio flow as a graph (like qpwgraph): the sources (applications, inputs, MasterChain
/// devices) → the mixes → the output pairs, each with how many effects its
/// chain runs. Drag a source onto a mix to move it there (⌥: add it there too), a mix onto an
/// output pair to play it there; the nodes' menus take connections away again.
/// (A view of the mixer window.)
@MainActor
struct AudioGraphView: View {
    @Environment(RouterModel.self) private var model
    /// The mixer's "Show idle MasterChain devices": here too.
    @AppStorage(Keys.mixerShowsIdleDevices) private var showsIdleDevices = false
    /// The graph's size at 100 %.
    @State private var graphSize: CGSize = .zero

    var body: some View {
        // The applications playing in the stereo mix change on their own: read every 2 s.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            graph
        }
        .frame(minWidth: 640, minHeight: 360)
    }

    private var graph: some View {
        let sources = graphSources()
        let edges = graphEdges(sources)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Drag a source onto a mix to move it there (⌥: add it there too), a mix onto outputs to play it there. Dragged onto each other once more, two connected nodes come apart. Right-click a node to take connections away, double-click it for its effects.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // The graph grows with the window (up to 250 %); a window smaller than the graph at
            // 100 % scrolls.
            GeometryReader { space in
                let scale = fitScale(graphSize, into: space.size)
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 120) {
                        column(String(localized: "Sources")) {
                            ForEach(sources) { source in SourceNode(source: source) }
                            if sources.isEmpty {
                                Text("Nothing plays").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        column(String(localized: "Mixes")) {
                            ForEach(model.inputMixes) { mix in MixNode(mix: mix) }
                            Button {
                                model.addMix()
                            } label: {
                                Label("New mix", systemImage: "plus")
                            }
                            .buttonStyle(.borderless)
                            .disabled(model.inputMixes.count >= InputMix.maxMixes)
                        }
                        column(String(localized: "Outputs")) {
                            ForEach(0 ..< model.pairCount, id: \.self) { pair in PairNode(pair: pair) }
                            if model.pairCount == 0 {
                                Text("Select an output device first.").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .padding(20)
                    .backgroundPreferenceValue(NodeBoundsKey.self) { anchors in
                        GeometryReader { geo in
                            connections(of: Array(edges), anchors: anchors, in: geo)
                        }
                    }
                    .fixedSize()
                    // Its size at 100 %, read directly (a preference didn't get out of the scroll view).
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { graphSize = g.size }
                            .onChange(of: g.size) { graphSize = g.size }
                    })
                    .scaleEffect(scale, anchor: .topLeading)
                    // The scaled size, so the scroll view knows what there is to scroll.
                    .frame(width: max(graphSize.width * scale, 1), height: max(graphSize.height * scale, 1), alignment: .topLeading)
                    // Smaller than the room (it scales up to 250 % only): centered.
                    .frame(minWidth: space.size.width, minHeight: space.size.height)
                }
                // The window fits the graph at 100 % when it opens.
                .reportsScrollFit(content: graphSize)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(14)
    }

    /// The scale that fits the graph into the space: never below 100 % (then it scrolls), up
    /// to 250 %.
    private func fitScale(_ size: CGSize, into space: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, space.width > 0, space.height > 0 else { return 1 }
        return min(max(min(space.width / size.width, space.height / size.height), 1), 2.5)
    }

    private func column(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .frame(width: 200, alignment: .leading)
    }

    /// The curves between the nodes (a function of its own: inside the preference closure the
    /// compiler took too long over it).
    private func connections(of edges: [GraphEdge], anchors: [String: Anchor<CGRect>], in geo: GeometryProxy) -> some View {
        ForEach(edges, id: \.self) { (edge: GraphEdge) in
            let color: Color? = edge.colorKey.flatMap { model.pairColor($0) }
            if let from = anchors[edge.from], let to = anchors[edge.to] {
                connection(from: geo[from], to: geo[to], color: color)
            }
        }
    }

    /// A curve from a node's right edge to another's left edge.
    private func connection(from: CGRect, to: CGRect, color: Color?) -> some View {
        Path { path in
            let start = CGPoint(x: from.maxX, y: from.midY)
            let end = CGPoint(x: to.minX, y: to.midY)
            let bend = max(40, (end.x - start.x) / 2)
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y), control2: CGPoint(x: end.x - bend, y: end.y))
        }
        .stroke((color ?? .accentColor).opacity(0.75), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    // MARK: What is shown

    /// Every source of the mixes and the stereo mix's applications, once each (in order of first
    /// appearance), with the mixes they are in.
    private func graphSources() -> [GraphSource] {
        var order: [String] = []
        var byKey: [String: GraphSource] = [:]
        func add(_ source: MixSource, in mix: UUID) {
            let key = source.kind.key
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = GraphSource(kind: source.kind, memberships: [])
            }
            byKey[key]?.memberships.append((mix, source))
        }
        for mix in model.inputMixes {
            for source in mix.sources where source.kind != .others {
                add(source, in: mix.id)
            }
        }
        var sources = order.compactMap { byKey[$0] }.filter { !model.isGoneMasterChainDevice($0.kind) }
        // Applications that play in no mix of their own (in "Everything else"):
        // there to drag into a mix.
        for source in model.appsInNoMix() where byKey[source.kind.key] == nil {
            sources.append(GraphSource(kind: source.kind, memberships: []))
        }
        if showsIdleDevices {
            // Every MasterChain device, also one in no mix (to drag into one).
            for device in MasterChainDevices.usable() {
                let kind = MixSource.Kind.device(uid: device.uid, name: device.name)
                if byKey[kind.key] == nil {
                    sources.append(GraphSource(kind: kind, memberships: []))
                }
            }
        } else {
            // As in the mixer: MasterChain devices nothing plays to are left out.
            sources.removeAll { model.isIdleDevice($0.kind) }
        }
        return sources
    }

    private func graphEdges(_ sources: [GraphSource]) -> Set<GraphEdge> {
        var edges: Set<GraphEdge> = []
        for source in sources {
            for membership in source.memberships {
                edges.insert(GraphEdge(from: source.id, to: "mix:" + membership.mix.uuidString,
                                       colorKey: model.mixChain(of: membership.mix)))
            }
        }
        for mix in model.inputMixes {
            for pair in mix.outputPairs where pair < model.pairCount {
                edges.insert(GraphEdge(from: "mix:" + mix.id.uuidString, to: "pair:\(pair)", colorKey: model.mixChain(of: mix.id)))
            }
        }
        return edges
    }
}

// MARK: Nodes

/// A node's box: icon, name, a line below, its color on the left; it reports where it is.
private struct NodeBox<Icon: View>: View {
    let id: String
    let title: String
    let subtitle: String
    var color: Color?
    var targeted = false
    /// A mix new applications arrive in: marked.
    var newApps = false
    /// A double-click on the title renames it (a mix, a MasterChain device).
    var rename: (() -> Void)?
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 8) {
            if let color {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
            }
            icon().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    .modifier(RenameOnDoubleClick(rename: rename))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if newApps {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Applications that start playing without a rule arrive here")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .background(RoundedRectangle(cornerRadius: 8).fill((color ?? Color.secondary).opacity(newApps ? 0.12 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(targeted ? Color.accentColor : (color ?? Color.secondary).opacity(newApps ? 0.9 : 0.5),
                    lineWidth: targeted ? 2.5 : (newApps ? 2 : 1)))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .anchorPreference(key: NodeBoundsKey.self, value: .bounds) { [id: $0] }
    }
}

private extension RouterModel {
    /// "3 FX", or "No effects", for a chain.
    func effectsLine(_ chain: Int?) -> String {
        guard let chain else { return String(localized: "No effects") }
        let count = self.chain(for: chain).filter { !$0.bypassed }.count
        if isChainBypassed(chain), count > 0 {
            return String(localized: "\(count) FX (bypassed)")
        }
        return count == 0 ? String(localized: "No effects") : String(localized: "\(count) FX")
    }
}

private enum GraphDrag {
    static let sourcePrefix = "masterchain-graph-source:"
    static let mixPrefix = "masterchain-graph-mix:"
    static let pairPrefix = "masterchain-graph-pair:"
}

private struct SourceNode: View {
    @Environment(RouterModel.self) private var model
    let source: GraphSource
    @State private var targeted = false

    private func takeMix(_ item: String) -> Bool {
        guard item.hasPrefix(GraphDrag.mixPrefix), source.kind != .others,
              let mix = UUID(uuidString: String(item.dropFirst(GraphDrag.mixPrefix.count))) else { return false }
        if let membership = source.memberships.first(where: { $0.mix == mix }) {
            model.removeSource(membership.source.id, from: mix)
        } else if let first = source.memberships.first {
            model.copySource(first.source, to: mix)
        } else {
            model.addSource(source.kind, to: mix)
        }
        return true
    }

    /// A MasterChain device: renamed with a double-click on its name.
    private var deviceRename: (() -> Void)? {
        guard case let .device(uid, name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil else { return nil }
        return { [model] in askToRenameMasterChainDevice(uid, name: name, model: model) }
    }

    var body: some View {
        let first = source.memberships.first
        NodeBox(id: source.id, title: model.sourceName(source.kind),
                subtitle: subtitle(first?.source), targeted: targeted, rename: deviceRename)
        {
            SourceIcon(kind: source.kind, dimsStopped: false)
        }
        .draggable(GraphDrag.sourcePrefix + source.kind.key)
        // A mix dropped on it: the source goes into it – or out, if it is in it already.
        .dropDestination(for: String.self) { items, _ in
            items.contains { takeMix($0) }
        } isTargeted: { targeted = $0 }
        .onTapGesture(count: 2) {
            if let first {
                model.openSourceChain(first.source, in: first.mix)
            }
        }
        .contextMenu {
            if case let .device(uid, name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil {
                Button(String(localized: "Rename “\(name)”…")) { askToRenameMasterChainDevice(uid, name: name, model: model) }
                Divider()
            }
            if let first {
                Button("Effects…") { model.openSourceChain(first.source, in: first.mix) }
            }
            Divider()
            // Into further mixes (a strip of its own there, the same chain).
            let others = model.inputMixes.filter { mix in !source.memberships.contains { $0.mix == mix.id } }
            if source.kind != .others, !others.isEmpty {
                Menu("Also in mix") {
                    ForEach(others) { mix in
                        Button(model.displayName(ofMix: mix.id)) {
                            if let first {
                                model.copySource(first.source, to: mix.id)
                            } else {
                                model.addSource(source.kind, to: mix.id)
                            }
                        }
                    }
                }
            }
            if source.kind != .others {
                ForEach(source.memberships, id: \.source.id) { membership in
                    Button(String(localized: "Remove from \(mixName(membership.mix))")) {
                        model.removeSource(membership.source.id, from: membership.mix)
                    }
                }
            }
        }
        .help(Text(source.memberships.map { mixName($0.mix) }.joined(separator: ", ")))
    }

    private func subtitle(_ first: MixSource?) -> String {
        guard let first else { return "" }
        return model.effectsLine(model.sourceChain(of: first))
    }

    private func mixName(_ id: UUID) -> String {
        model.displayName(ofMix: id)
    }
}

private struct MixNode: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    @State private var targeted = false

    /// New applications arrive here.
    private var arrivesNewApps: Bool {
        model.isNewAppMix(mix.id)
    }

    private func renameMix() {
        if let name = askForNewName(String(localized: "Rename “\(title)”"), current: mix.name) {
            model.updateMix(mix.id) { $0.name = name }
        }
    }

    var body: some View {
        let chain = model.mixChain(of: mix.id)
        NodeBox(id: "mix:" + mix.id.uuidString, title: title,
                subtitle: model.effectsLine(chain),
                color: chain.flatMap { model.pairColor($0) }, targeted: targeted, newApps: arrivesNewApps,
                rename: renameMix)
        {
            Image(systemName: model.playsEverythingElse(mix.id) ? "desktopcomputer" : "slider.vertical.3").resizable().scaledToFit()
        }
        .draggable(GraphDrag.mixPrefix + mix.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            items.contains { take($0) }
        } isTargeted: { targeted = $0 }
        .onTapGesture(count: 2) { model.openMixChain(mix.id) }
        .contextMenu {
            Button("Effects…") { model.openMixChain(mix.id) }
            Button("Input mixer…") { model.showMixer() }
            Divider()
            ForEach(outputs, id: \.self) { pair in
                Button(String(localized: "Off outputs \(model.entityLabel(pair))")) { setOutput(pair, false) }
            }
            Divider()
            Button("Rename…") { renameMix() }
            Button("Delete the mix", role: .destructive) { model.removeMix(mix.id) }
                .disabled(model.inputMixes.count <= 1)
        }
    }

    private var title: String {
        model.displayName(ofMix: mix.id)
    }

    private var outputs: [Int] {
        mix.outputPairs.filter { $0 < model.pairCount }
    }

    private func setOutput(_ pair: Int, _ on: Bool) {
        if let index = model.inputMixes.firstIndex(where: { $0.id == mix.id }) {
            model.setMix(index, onPair: pair, on)
        }
    }

    /// A source dropped on it: moved here from its mixes (⌘ or ⌥: added here, kept in the others).
    private func take(_ item: String) -> Bool {
        // Outputs dropped on it: it plays there – or no longer, if it did.
        if item.hasPrefix(GraphDrag.pairPrefix), let pair = Int(item.dropFirst(GraphDrag.pairPrefix.count)) {
            setOutput(pair, !outputs.contains(pair))
            return true
        }
        guard item.hasPrefix(GraphDrag.sourcePrefix) else { return false }
        let key = String(item.dropFirst(GraphDrag.sourcePrefix.count))
        var memberships: [(mix: UUID, source: MixSource)] = []
        for other in model.inputMixes {
            for source in other.sources where source.kind.key == key {
                memberships.append((other.id, source))
            }
        }
        // Already in this mix (they are connected): dropped once more, it comes out.
        if let here = memberships.first(where: { $0.mix == mix.id }) {
            guard here.source.kind != .others else { return false }
            model.removeSource(here.source.id, from: mix.id)
            return true
        }
        let others = memberships.filter { $0.mix != mix.id }
        guard let first = others.first else {
            guard memberships.isEmpty else { return false }
            // In no mix yet (an application playing in "Everything else", a MasterChain device):
            // added here.
            if let app = model.appsInNoMix().first(where: { $0.kind.key == key }) {
                model.addSource(app.kind, to: mix.id)
                return true
            }
            guard let device = MasterChainDevices.usable().first(where: { MixSource.Kind.device(uid: $0.uid, name: $0.name).key == key })
            else { return false }
            model.addSource(.device(uid: device.uid, name: device.name), to: mix.id)
            return true
        }
        guard first.source.kind != .others else { return false }
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) || flags.contains(.option) {
            model.copySource(first.source, to: mix.id)
            return true
        }
        // Moved: here, and out of the other mixes it is in.
        model.moveSource(first.source.id, from: first.mix, to: mix.id)
        for other in others.dropFirst() {
            model.removeSource(other.source.id, from: other.mix)
        }
        return true
    }
}

private struct PairNode: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    @State private var targeted = false

    var body: some View {
        NodeBox(id: "pair:\(pair)", title: model.outputPairTitle(pair),
                subtitle: model.effectsLine(pair), color: model.pairColor(pair), targeted: targeted)
        {
            Image(systemName: "hifispeaker.2").resizable().scaledToFit()
        }
        .opacity(model.activePairs.contains(pair) ? 1 : 0.55)
        .draggable(GraphDrag.pairPrefix + String(pair))
        .dropDestination(for: String.self) { items, _ in
            items.contains { take($0) }
        } isTargeted: { targeted = $0 }
        .onTapGesture(count: 2) { model.showEffectsEditor(pair: pair) }
        .contextMenu {
            Button("Effects…") { model.showEffectsEditor(pair: pair) }
            #if !MINIMAL
                Button("Single view…") { model.showRack(pair: pair) }
            #endif
        }
    }

    /// A mix dropped on it: it plays here (through the pair's chain).
    private func take(_ item: String) -> Bool {
        guard item.hasPrefix(GraphDrag.mixPrefix), let id = UUID(uuidString: String(item.dropFirst(GraphDrag.mixPrefix.count))) else {
            return false
        }
        if let index = model.inputMixes.firstIndex(where: { $0.id == id }) {
            // Already playing here (they are connected): dropped once more, it stops.
            let on = model.inputMixes[index].outputPairs.contains(pair)
            model.setMix(index, onPair: pair, !on)
        } else {
            return false
        }
        return true
    }
}
