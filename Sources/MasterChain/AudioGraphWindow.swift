import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// The audio flow as a graph (like qpwgraph): the sources (applications, inputs, MasterChain
/// devices) → the mixes and the stereo mix → the output pairs, each with how many effects its
/// chain runs. Drag a source onto a mix to move it there (⌥: add it there too), a mix onto an
/// output pair to play it there; the nodes' menus take connections away again.
@MainActor
final class AudioGraphWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Follows "Glass windows".
    private var glass: AnyCancellable?

    func show(model: RouterModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: AudioGraphView().environmentObject(model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Audio Graph")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 860, height: 520))
            window.setFrameAutosaveName("MasterChainAudioGraph")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            glass = WindowGlass.follow(window, model: model)
            self.window = window
        }
        DockIcon.set(true, for: "graph")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DockIcon.set(false, for: "graph")
    }
}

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
    var id: String { "source:" + kind.key }
}

/// A connection: from a node's right edge to another's left edge.
private struct GraphEdge: Hashable {
    let from: String
    let to: String
    /// The color it is drawn in: the mix's or the pair's (none: the accent color).
    let colorKey: Int?
}

struct AudioGraphView: View {
    @EnvironmentObject private var model: RouterModel
    /// The mixer's "Show idle MasterChain devices": here too.
    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false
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
            Text("Drag a source onto a mix to move it there (⌥: add it there too), a mix onto outputs to play it there. Right-click a node to take connections away, double-click it for its effects.")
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
                        // The stereo mix first: always there (it can't be removed).
                        MixNode(mix: model.stereoMix)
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
                        ForEach(0..<model.pairCount, id: \.self) { pair in PairNode(pair: pair) }
                        if model.pairCount == 0 {
                            Text("Select an output device first.").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(20)
                .backgroundPreferenceValue(NodeBoundsKey.self) { anchors in
                    GeometryReader { geo in
                        ForEach(Array(edges), id: \.self) { edge in
                            if let from = anchors[edge.from], let to = anchors[edge.to] {
                                connection(from: geo[from], to: geo[to], color: edge.colorKey.flatMap { model.pairColor($0) })
                            }
                        }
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
            }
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

    private func column<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .frame(width: 200, alignment: .leading)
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
            for source in mix.sources { add(source, in: mix.id) }
        }
        for source in model.stereoMixApps() { add(source, in: model.stereoMix.id) }
        var sources = order.compactMap { byKey[$0] }
        if showsIdleDevices {
            // Every MasterChain device, also one in no mix (to drag into one).
            for device in MasterChainDevices.usable() {
                let kind = MixSource.Kind.device(uid: device.uid, name: device.name)
                if byKey[kind.key] == nil { sources.append(GraphSource(kind: kind, memberships: [])) }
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
        for pair in 0..<model.pairCount where model.playsMainMix(onPair: pair) {
            edges.insert(GraphEdge(from: "mix:" + model.stereoMix.id.uuidString, to: "pair:\(pair)",
                                   colorKey: RouterModel.stereoMixChain))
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
    /// Always there (the stereo mix): a lock and a stronger frame.
    var permanent = false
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
            if permanent {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Always there: the stereo mix can't be removed")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .windowBackgroundColor)))
        .background(RoundedRectangle(cornerRadius: 8).fill((color ?? Color.secondary).opacity(permanent ? 0.12 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(targeted ? Color.accentColor : (color ?? Color.secondary).opacity(permanent ? 0.9 : 0.5),
                    lineWidth: targeted ? 2.5 : (permanent ? 2 : 1)))
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .anchorPreference(key: NodeBoundsKey.self, value: .bounds) { [id: $0] }
    }
}

private extension RouterModel {
    /// "3 FX", or "No effects", for a chain.
    func effectsLine(_ chain: Int?) -> String {
        guard let chain else { return String(localized: "No effects") }
        let count = self.chain(for: chain).filter { !$0.bypassed }.count
        if isChainBypassed(chain), count > 0 { return String(localized: "\(count) FX (bypassed)") }
        return count == 0 ? String(localized: "No effects") : String(localized: "\(count) FX")
    }
}

private enum GraphDrag {
    static let sourcePrefix = "masterchain-graph-source:"
    static let mixPrefix = "masterchain-graph-mix:"
}

private struct SourceNode: View {
    @EnvironmentObject private var model: RouterModel
    let source: GraphSource

    /// A MasterChain device: renamed with a double-click on its name.
    private var deviceRename: (() -> Void)? {
        guard case .device(let uid, let name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil else { return nil }
        return { [model] in askToRenameMasterChainDevice(uid, name: name, model: model) }
    }

    var body: some View {
        let first = source.memberships.first
        NodeBox(id: source.id, title: model.sourceName(source.kind),
                subtitle: subtitle(first?.source), rename: deviceRename) {
            GraphSourceIcon(kind: source.kind)
        }
        .draggable(GraphDrag.sourcePrefix + source.kind.key)
        .onTapGesture(count: 2) {
            if let first { model.openSourceChain(first.source, in: first.mix) }
        }
        .contextMenu {
            if case .device(let uid, let name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil {
                Button(String(localized: "Rename “\(name)”…")) { askToRenameMasterChainDevice(uid, name: name, model: model) }
                Divider()
            }
            if let first {
                Button("Effects…") { model.openSourceChain(first.source, in: first.mix) }
            }
            Divider()
            ForEach(source.memberships.filter { $0.mix != model.stereoMix.id }, id: \.source.id) { membership in
                Button(String(localized: "Remove from \(mixName(membership.mix))")) {
                    model.removeSource(membership.source.id, from: membership.mix)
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
        if id == model.stereoMix.id { return String(localized: "Stereo mix") }
        return model.inputMixes.firstIndex { $0.id == id }.map { model.mixName($0) } ?? ""
    }
}

private struct GraphSourceIcon: View {
    @EnvironmentObject private var model: RouterModel
    let kind: MixSource.Kind

    var body: some View {
        switch kind {
        case .app(let bundleID, _):
            if let image = model.appIcon(bundleID) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit()
            }
        case .input:
            Image(systemName: "mic").resizable().scaledToFit()
        case .inputPair:
            Image(systemName: "mic.and.signal.meter").resizable().scaledToFit()
        case .device:
            Image(systemName: "hifispeaker.and.appletv").resizable().scaledToFit()
        }
    }
}

private struct MixNode: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix
    @State private var targeted = false

    private var isStereo: Bool { mix.id == model.stereoMix.id }

    private func renameMix() {
        if let name = askForNewName(String(localized: "Rename “\(title)”"), current: mix.name) {
            model.updateMix(mix.id) { $0.name = name }
        }
    }

    var body: some View {
        let chain = model.mixChain(of: mix.id)
        NodeBox(id: "mix:" + mix.id.uuidString, title: title,
                subtitle: isStereo ? String(localized: "Always there · \(model.effectsLine(chain))") : model.effectsLine(chain),
                color: chain.flatMap { model.pairColor($0) }, targeted: targeted, permanent: isStereo,
                rename: isStereo ? nil : renameMix) {
            Image(systemName: isStereo ? "desktopcomputer" : "slider.vertical.3").resizable().scaledToFit()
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
                Button(String(localized: "Off outputs \(model.pairLabel(pair))")) { setOutput(pair, false) }
            }
            if !isStereo {
                Divider()
                Button("Rename…") { renameMix() }
                Button("Delete the mix", role: .destructive) { model.removeMix(mix.id) }
            }
        }
    }

    private var title: String {
        isStereo ? String(localized: "Stereo mix") : (model.inputMixes.firstIndex { $0.id == mix.id }.map { model.mixName($0) } ?? mix.name)
    }

    private var outputs: [Int] {
        isStereo ? (0..<model.pairCount).filter { model.playsMainMix(onPair: $0) } : mix.outputPairs.filter { $0 < model.pairCount }
    }

    private func setOutput(_ pair: Int, _ on: Bool) {
        if isStereo {
            model.setMainMix(onPair: pair, on)
        } else if let index = model.inputMixes.firstIndex(where: { $0.id == mix.id }) {
            model.setMix(index, onPair: pair, on)
        }
    }

    /// A source dropped on it: moved here from its mixes (⌥: added here, kept in the others).
    private func take(_ item: String) -> Bool {
        guard item.hasPrefix(GraphDrag.sourcePrefix) else { return false }
        let key = String(item.dropFirst(GraphDrag.sourcePrefix.count))
        var memberships: [(mix: UUID, source: MixSource)] = []
        for other in model.inputMixes {
            for source in other.sources where source.kind.key == key { memberships.append((other.id, source)) }
        }
        for source in model.stereoMixApps() where source.kind.key == key { memberships.append((model.stereoMix.id, source)) }
        let others = memberships.filter { $0.mix != mix.id }
        guard let first = others.first else {
            // A MasterChain device in no mix: added here.
            guard memberships.isEmpty, !isStereo,
                  let device = MasterChainDevices.usable().first(where: { MixSource.Kind.device(uid: $0.uid, name: $0.name).key == key })
            else { return false }
            model.addSource(.device(uid: device.uid, name: device.name), to: mix.id)
            return true
        }
        if NSEvent.modifierFlags.contains(.option), !isStereo {
            model.addSource(first.source.kind, to: mix.id)
            return true
        }
        // Moved: here, and out of the other mixes it is in.
        model.moveSource(first.source.id, from: first.mix, to: mix.id)
        for other in others.dropFirst() where other.mix != model.stereoMix.id {
            model.removeSource(other.source.id, from: other.mix)
        }
        return true
    }
}

private struct PairNode: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    @State private var targeted = false

    var body: some View {
        NodeBox(id: "pair:\(pair)", title: String(localized: "Outputs \(model.pairLabel(pair))"),
                subtitle: model.effectsLine(pair), color: model.pairColor(pair), targeted: targeted) {
            Image(systemName: "hifispeaker.2").resizable().scaledToFit()
        }
        .opacity(model.activePairs.contains(pair) ? 1 : 0.55)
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
        if id == model.stereoMix.id {
            model.setMainMix(onPair: pair, true)
        } else if let index = model.inputMixes.firstIndex(where: { $0.id == id }) {
            model.setMix(index, onPair: pair, true)
        } else {
            return false
        }
        return true
    }
}
