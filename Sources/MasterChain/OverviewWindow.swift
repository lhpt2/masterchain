import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// A column of the overview window: plugins docked into it, shown with their graphics.
struct OverviewColumn: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    /// The effects shown, by slot ID (ones no longer in a chain are left out when shown).
    var slots: [UUID] = []
    /// Its width (dragged at its right edge; missing: the usual one).
    var width: Double?
    /// A whole rack instead of single plugins: an output pair's chain …
    var rackPair: Int?
    /// … or a mixer source's or mix's chain (its key).
    var rackChain: String?

    var showsRack: Bool { rackPair != nil || rackChain != nil }
    /// The rack's gain staging strips (In left, Out right of each effect): its own switch.
    var rackGainStaging: Bool?
    /// The rack compact (only the plugins' graphics and the EQ curves): its own switch.
    var rackCompact: Bool?
    /// The docked effects that show their gain staging strips (each its own switch).
    var gainStaging: [UUID]?
    /// A row: its effects side by side (as high as the space above the mixer), not one below
    /// the other.
    var isRow: Bool?

    /// As wide as the overview (dragging its edge gives it a width of its own again).
    var fillsWidth: Bool?

    var horizontal: Bool { isRow == true }
    var usualWidth: Double { horizontal ? Self.defaultRowWidth : Self.defaultWidth }
    static let defaultRowWidth: Double = 720

    static let defaultWidth: Double = 320
    static let minWidth: Double = 180
}

/// A saved view of the overview: its columns and rows, and its mixer half.
struct SavedOverviewView: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var columns: [OverviewColumn]
    var showsMixer: Bool
    var mixerHeight: Double
}

/// A built-in overview view.
enum OverviewPreset {
    case allMixes, allOutputs
    /// One chain (an output pair's, or a source's or mix's by key) as a full-width row.
    case channelStrip(pair: Int?, chain: String?, title: String)

    var name: String {
        switch self {
        case .allMixes: return String(localized: "All Mixes")
        case .allOutputs: return String(localized: "All Outputs")
        case .channelStrip(_, _, let title): return String(localized: "Single Channel Strip: \(title)")
        }
    }
}

extension RouterModel {
    /// The saved overview views, by name.
    var overviewViews: [SavedOverviewView] {
        get {
            guard let data = defaults.data(forKey: "overviewViews"),
                  let views = try? JSONDecoder().decode([SavedOverviewView].self, from: data) else { return [] }
            return views
        }
        set {
            objectWillChange.send()
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "overviewViews") }
        }
    }

    /// Saves what the overview shows now under `name` (one of that name is replaced).
    func saveOverviewView(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var views = overviewViews
        let view = SavedOverviewView(id: views.first { $0.name == name }?.id ?? UUID(), name: name,
                                     columns: overviewColumns,
                                     showsMixer: defaults.object(forKey: "overviewShowsMixer") as? Bool ?? true,
                                     mixerHeight: defaults.object(forKey: "overviewMixerHeight") as? Double ?? 380)
        if let index = views.firstIndex(where: { $0.name == name }) { views[index] = view } else { views.append(view) }
        overviewViews = views
    }

    /// Shows a saved view: its columns and rows (their interfaces come into them), its mixer half.
    func loadOverviewView(_ view: SavedOverviewView) {
        overviewColumns = view.columns
        defaults.set(view.showsMixer, forKey: "overviewShowsMixer")
        defaults.set(view.mixerHeight, forKey: "overviewMixerHeight")
        for column in view.columns {
            if column.showsRack {
                claimRackInterfaces(column)
            } else {
                claimInterfaces(of: column.slots, place: "overview-\(column.id.uuidString)")
            }
        }
    }

    /// Built-in views: every mix's rack as a column, every output pair's rack as a column, or one
    /// chain across the whole width as a row (a single channel strip).
    func overviewPreset(_ preset: OverviewPreset) -> SavedOverviewView {
        let columns: [OverviewColumn]
        switch preset {
        case .allMixes:
            columns = inputMixes.enumerated().map { index, mix in
                OverviewColumn(title: mixName(index), rackChain: Self.mixChainKey(mix.id))
            }
        case .allOutputs:
            columns = chainPairs.map { pair in
                OverviewColumn(title: String(localized: "Outputs \(pairLabel(pair))"), rackPair: pair)
            }
        case .channelStrip(let pair, let chain, let title):
            columns = [OverviewColumn(title: title, rackPair: chain == nil ? pair : nil, rackChain: chain,
                                      isRow: true, fillsWidth: true)]
        }
        return SavedOverviewView(name: preset.name, columns: columns,
                                 showsMixer: defaults.object(forKey: "overviewShowsMixer") as? Bool ?? true,
                                 mixerHeight: defaults.object(forKey: "overviewMixerHeight") as? Double ?? 380)
    }

    func deleteOverviewView(_ id: UUID) {
        overviewViews.removeAll { $0.id == id }
    }

    /// The overview's columns, kept.
    static func loadOverviewColumns() -> [OverviewColumn] {
        guard let data = UserDefaults.standard.data(forKey: "overviewColumns"),
              let columns = try? JSONDecoder().decode([OverviewColumn].self, from: data) else {
            return [OverviewColumn(title: String(localized: "Plugins"))]
        }
        return columns
    }

    func saveOverviewColumns() {
        if let data = try? JSONEncoder().encode(overviewColumns) { defaults.set(data, forKey: "overviewColumns") }
    }

    /// Docks an effect into a column (before `before`, nil: at the end); it leaves the column it
    /// was in.
    func dock(_ slotID: UUID, in columnID: UUID, before: UUID? = nil) {
        guard before != slotID else { return }
        var columns = overviewColumns
        for index in columns.indices { columns[index].slots.removeAll { $0 == slotID } }
        guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }
        let at = before.flatMap { b in columns[index].slots.firstIndex(of: b) } ?? columns[index].slots.count
        columns[index].slots.insert(slotID, at: at)
        overviewColumns = columns
        // Its interface comes along (shown in the column now).
        claimInterfaces(of: [slotID], place: "overview-\(columnID.uuidString)")
    }

    /// Shows the effects' own interfaces (Audio Units) at `place`, taken from where they were.
    func claimInterfaces(of slotIDs: [UUID], place: String) {
        // Chosen "controls" there before: the interface now.
        for id in slotIDs where rackInterfaceMode(id, place: place) == .controls {
            setRackInterfaceMode(nil, for: id, place: place)
        }
        #if AUDIO_UNITS
        for id in slotIDs where audioUnit(id) != nil {
            claimAudioUnitInterface(id, place: place)
        }
        #endif
        #if CLAP
        for id in slotIDs where clapNode(id)?.hasGUI == true {
            claimCLAPInterface(id, place: place)
        }
        #endif
    }

    /// A column shows a rack now: its effects' interfaces come into it.
    func claimRackInterfaces(_ column: OverviewColumn) {
        let pair = column.rackChain.flatMap { chainIndex(ofSourceChain: $0) } ?? column.rackPair
        guard let pair else { return }
        claimInterfaces(of: chain(for: pair).map(\.id),
                        place: column.horizontal ? "overview-\(column.id.uuidString)" : "overview-rack-\(column.id.uuidString)")
    }

    func undock(_ slotID: UUID) {
        overviewColumns = overviewColumns.map { column in
            var column = column
            column.slots.removeAll { $0 == slotID }
            return column
        }
    }

    /// Every effect of every chain there is now, with the chain it is in (for the dock menu).
    var dockableEffects: [(pair: Int, slot: EffectSlot)] {
        editorPairs.flatMap { pair in chain(for: pair).map { (pair: pair, slot: $0) } }
    }
}

/// The overview: columns of plugins with their graphics on top, the mixer below.
@MainActor
final class OverviewWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var glass: AnyCancellable?
    private weak var model: RouterModel?

    func show(model: RouterModel) {
        self.model = model
        // Its mixer half needs the mixer's meters running.
        model.setMixerVisible(true)
        if window == nil {
            let hosting = NSHostingController(rootView: OverviewView().environmentObject(model))
            // Its size is the window's own (the content never grows it past the screen).
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.contentMinSize = NSSize(width: 700, height: 520)
            window.title = String(localized: "Overview")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 1100, height: 820))
            window.setFrameAutosaveName("MasterChainOverview")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            glass = WindowGlass.follow(window, model: model)
            self.window = window
        }
        if let window { Self.fitOnScreen(window) }
        DockIcon.set(true, for: "overview")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Keeps the window within its screen (a kept frame may be from a larger screen).
    private static func fitOnScreen(_ window: NSWindow) {
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = window.frame
        frame.size.height = min(frame.height, visible.height)
        frame.size.width = min(frame.width, visible.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // Never higher than the screen.
        guard let visible = (sender.screen ?? NSScreen.main)?.visibleFrame else { return frameSize }
        return NSSize(width: frameSize.width, height: min(frameSize.height, visible.height))
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow { Self.fitOnScreen(window) }
    }

    func windowWillClose(_ notification: Notification) {
        if let model { model.setMixerVisible(model.mixerWindow.isVisible) }
        DockIcon.set(false, for: "overview")
    }
}

struct OverviewView: View {
    @EnvironmentObject private var model: RouterModel
    /// The mixer's height (dragged at the bar above it), kept.
    @AppStorage("overviewMixerHeight") private var mixerHeight: Double = 380
    /// The mixer half (hidden: the columns and rows reach the window's bottom).
    @AppStorage("overviewShowsMixer") private var showsMixer = true
    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let height = min(max(mixerHeight, 220), max(geo.size.height - 160, 220))
            VStack(spacing: 0) {
                // The columns take what the mixer leaves (they scroll); never push it out.
                OverviewColumns()
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .clipped()
                if showsMixer {
                ResizeBar(axis: .vertical, help: Text("Drag to change the mixer's height; double-click for its usual height")) { translation in
                    let start = dragStart ?? height
                    dragStart = start
                    mixerHeight = min(max(start - translation, 220), max(geo.size.height - 160, 220))
                } onEnd: {
                    dragStart = nil
                } onReset: {
                    mixerHeight = 380
                }
                InputMixerView()
                    .frame(height: height)
                    .clipped()
                    .layoutPriority(1)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minWidth: 700, minHeight: 520)
    }
}

/// A bar to drag (a column's width, the mixer's height), like the mixer strips' edges: the
/// cursor shows the direction, a double-click goes back to the usual size.
private struct ResizeBar: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    let help: Text
    /// The distance dragged (points, right / down positive).
    let onDrag: (Double) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        let cursor: NSCursor = axis == .vertical ? .resizeUpDown : .resizeLeftRight
        ZStack {
            Color.clear
            Capsule()
                .fill(hovering || dragging ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: axis == .vertical ? 44 : 3, height: axis == .vertical ? 3 : 44)
        }
        .frame(width: axis == .vertical ? nil : 8, height: axis == .vertical ? 8 : nil)
        .frame(maxWidth: axis == .vertical ? .infinity : nil, maxHeight: axis == .vertical ? nil : .infinity)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                cursor.set()
            case .ended:
                hovering = false
                if !dragging { NSCursor.arrow.set() }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                dragging = true
                cursor.set()
                onDrag(Double(axis == .vertical ? drag.translation.height : drag.translation.width))
            }
            .onEnded { _ in
                dragging = false
                onEnd()
                if !hovering { NSCursor.arrow.set() }
            })
        .onTapGesture(count: 2) { onReset() }
        .help(help)
    }
}

/// The upper half: the columns side by side, a button to add one.
private struct OverviewColumns: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("overviewShowsMixer") private var showsMixer = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Plugins").font(.headline)
                Text("Drag effects here (from the mixer, the effects window or another column), or add them with a column's menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.overviewColumns.append(OverviewColumn(title: String(localized: "Column \(model.overviewColumns.count + 1)")))
                } label: {
                    Label("Add column", systemImage: "rectangle.split.1x2")
                }
                .help("A column: its effects one below the other")
                Button {
                    model.overviewColumns.append(OverviewColumn(title: String(localized: "Row \(model.overviewColumns.count + 1)"), isRow: true))
                } label: {
                    Label("Add row", systemImage: "rectangle.split.3x1")
                }
                .help("A row: its effects side by side, as high as the space above the mixer")
                OverviewViewsMenu()
                Toggle(isOn: $showsMixer) {
                    Label("Mixer", systemImage: "slider.vertical.3")
                }
                .toggleStyle(.button)
                .help("Show the mixer in the lower half")
            }
            if model.overviewColumns.isEmpty {
                Text("No columns yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(model.overviewColumns) { column in
                                OverviewColumnView(column: column)
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .environment(\.overviewAvailableWidth, geo.size.width)
                }
            }
        }
        .padding(10)
    }
}

/// Saved views of the overview: load one, save the current one (named), delete one.
private struct OverviewViewsMenu: View {
    @EnvironmentObject private var model: RouterModel
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        let views = model.overviewViews
        Menu {
            Button(OverviewPreset.allMixes.name) { model.loadOverviewView(model.overviewPreset(.allMixes)) }
                .disabled(model.inputMixes.isEmpty)
            Button(OverviewPreset.allOutputs.name) { model.loadOverviewView(model.overviewPreset(.allOutputs)) }
                .disabled(model.chainPairs.isEmpty)
            Menu("Single Channel Strip") {
                ForEach(model.chainPairs, id: \.self) { pair in
                    let title = String(localized: "Outputs \(model.pairLabel(pair))")
                    Button(title) { model.loadOverviewView(model.overviewPreset(.channelStrip(pair: pair, chain: nil, title: title))) }
                }
                let sources = model.mixSources
                if !sources.isEmpty {
                    Divider()
                    ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                        let title = model.sourceName(source.kind)
                        Button(title) { model.loadOverviewView(model.overviewPreset(.channelStrip(pair: nil, chain: source.chainKey, title: title))) }
                    }
                }
                if !model.inputMixes.isEmpty {
                    Divider()
                    ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                        let title = model.mixName(index)
                        Button(title) {
                            model.loadOverviewView(model.overviewPreset(.channelStrip(pair: nil, chain: RouterModel.mixChainKey(mix.id), title: title)))
                        }
                    }
                }
            }
            Divider()
            if views.isEmpty { Text("No saved views yet") }
            ForEach(views) { view in
                Button(view.name) { model.loadOverviewView(view) }
            }
            Divider()
            Button("Save current view…") {
                name = ""
                naming = true
            }
            if !views.isEmpty {
                Menu("Replace") {
                    ForEach(views) { view in
                        Button(view.name) { model.saveOverviewView(named: view.name) }
                    }
                }
                Menu("Delete") {
                    ForEach(views) { view in
                        Button(view.name, role: .destructive) { model.deleteOverviewView(view.id) }
                    }
                }
            }
        } label: {
            Label("Views", systemImage: "rectangle.stack")
        }
        .fixedSize()
        .help("Save the columns, rows and mixer as a view, or show a saved one")
        .alert("Save view", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { model.saveOverviewView(named: name) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The columns and rows with their effects and racks, and the mixer half.")
        }
    }
}

/// One column: its title (renamed in place), a menu to add effects, the effects with their
/// graphics, one below the other (scrolling).
private struct OverviewColumnView: View {
    @EnvironmentObject private var model: RouterModel
    let column: OverviewColumn
    @Environment(\.overviewAvailableWidth) private var availableWidth
    @State private var targeted = false
    /// The width while its edge is dragged.
    @State private var dragWidth: Double?
    @State private var dragStart: Double?

    var body: some View {
        // A row with a rack: the chain's effects side by side.
        let slots = column.showsRack && column.horizontal
            ? (rackIndex.map { pair in model.chain(for: pair).map { (pair: pair, slot: $0) } } ?? [])
            : column.slots.compactMap { id in model.locateSlot(id).map { (pair: $0.pair, slot: $0.slot) } }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: column.horizontal ? "rectangle.split.3x1" : "rectangle.split.1x2")
                    .foregroundStyle(.secondary)
                    .help(column.horizontal ? Text("A row: its effects side by side") : Text("A column: its effects one below the other"))
                TextField("Column", text: Binding(
                    get: { column.title },
                    set: { title in update { $0.title = title } }
                ))
                .textFieldStyle(.plain)
                .font(.callout.weight(.semibold))
                Menu {
                    // A whole rack instead of single plugins.
                    Menu("Show a rack") {
                        ForEach(model.chainPairs, id: \.self) { pair in
                            Button(String(localized: "Outputs \(model.pairLabel(pair))")) {
                                update { $0.rackPair = pair; $0.rackChain = nil }
                                claimRack()
                            }
                        }
                        let sources = model.mixSources
                        if !sources.isEmpty {
                            Divider()
                            ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                                Button(model.sourceName(source.kind)) { update { $0.rackChain = source.chainKey; $0.rackPair = nil }; claimRack() }
                            }
                        }
                        if !model.inputMixes.isEmpty {
                            Divider()
                            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                                Button(model.mixName(index)) { update { $0.rackChain = RouterModel.mixChainKey(mix.id); $0.rackPair = nil }; claimRack() }
                            }
                        }
                    }
                    Button {
                        update { $0.fillsWidth = $0.fillsWidth == true ? nil : true }
                    } label: {
                        if column.fillsWidth == true { Label("Full width", systemImage: "checkmark") } else { Text("Full width") }
                    }
                    if column.showsRack {
                        Button("Single plugins instead of the rack") { update { $0.rackPair = nil; $0.rackChain = nil } }
                    }
                    Divider()
                    let docked = Set(model.overviewColumns.flatMap(\.slots))
                    let effects = model.dockableEffects
                    if effects.isEmpty { Text("No effects in the chains yet") }
                    ForEach(effects, id: \.slot.id) { entry in
                        // Docked elsewhere already: it moves here.
                        Button(model.pluginWindowTitle(entry.slot.id) + (docked.contains(entry.slot.id) ? " ✓" : "")) {
                            model.dock(entry.slot.id, in: column.id)
                        }
                        .disabled(column.slots.contains(entry.slot.id))
                    }
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Add an effect to this column")
                if column.showsRack, !column.horizontal {
                    Toggle(isOn: Binding(get: { !(column.rackCompact ?? model.rackCompact) },
                                         set: { on in update { $0.rackCompact = !on } })) {
                        Image(systemName: "dial.medium")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Show all controls of this rack (off: compact – only the plugins' graphics and the EQ curves)")
                    Toggle(isOn: Binding(get: { column.rackGainStaging ?? model.showGainStaging },
                                         set: { on in update { $0.rackGainStaging = on } })) {
                        Image(systemName: "gauge.with.needle")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Show input/output gain and level meters beside each effect of this rack")
                }
                Button(role: .destructive) {
                    model.overviewColumns.removeAll { $0.id == column.id }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help(column.horizontal ? Text("Remove the row (the effects stay in their chains)") : Text("Remove the column (the effects stay in their chains)"))
            }
            if column.showsRack, column.horizontal, let pair = rackIndex {
                OwnerLabel(pair: pair)
            }
            if column.showsRack, !column.horizontal {
                // Where the rack belongs, in its color.
                if let pair = rackIndex { OwnerLabel(pair: pair) }
                // The whole chain, as in a rack window.
                RackView(pair: column.rackPair, sourceChain: column.rackChain, fillsWidth: true,
                         place: "overview-rack-\(column.id.uuidString)")
                    .environment(\.rackShowsGainStaging, column.rackGainStaging ?? model.showGainStaging)
                    .environment(\.rackShowsCompact, column.rackCompact ?? model.rackCompact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if column.horizontal {
                // A row: side by side, sharing its width (scrolling when narrower than they need),
                // as high as the space it has.
                GeometryReader { geo in
                    let count = CGFloat(max(slots.count, 1))
                    let itemWidth = max((geo.size.width - 8 * (count - 1)) / count, CGFloat(OverviewColumn.minWidth))
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(slots, id: \.slot.id) { entry in
                                plugin(entry, maxGraphicsHeight: max(geo.size.height - 70, 60))
                                    .frame(width: itemWidth)
                            }
                            if slots.isEmpty { emptyHint }
                        }
                        .frame(minWidth: geo.size.width, maxHeight: geo.size.height, alignment: .topLeading)
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(slots, id: \.slot.id) { entry in
                        plugin(entry)
                    }
                    if slots.isEmpty { emptyHint }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            }
        }
        .padding(6)
        .frame(width: CGFloat(dragWidth ?? shownWidth))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(targeted ? 0.16 : 0.07)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(
            targeted ? Color.accentColor : rackIndex.map { model.pairColorValue($0).opacity(0.7) } ?? Color.secondary.opacity(0.25),
            lineWidth: rackIndex == nil ? 1 : 1.5))
        // A drop on the column (not on an effect): at the end.
        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { targeted = $0 }
        // Its right edge changes its width.
        .overlay(alignment: .trailing) {
            ResizeBar(axis: .horizontal, help: column.horizontal ? Text("Drag to change the row's width; double-click for its usual width") : Text("Drag to change the column's width; double-click for its usual width")) { translation in
                let start = dragStart ?? shownWidth
                dragStart = start
                dragWidth = max(start + translation, OverviewColumn.minWidth)
            } onEnd: {
                if let dragWidth { update { $0.width = dragWidth; $0.fillsWidth = nil } }
                dragWidth = nil
                dragStart = nil
            } onReset: {
                update { $0.width = nil; $0.fillsWidth = nil }
            }
            .offset(x: 6)
        }
        .padding(.trailing, 8)
    }

    /// Its width: its own, the usual one, or the overview's whole width.
    private var shownWidth: Double {
        if column.fillsWidth == true, availableWidth > 0 {
            return max(Double(availableWidth) - 8, OverviewColumn.minWidth)
        }
        return column.width ?? column.usualWidth
    }

    /// A docked effect, with its own gain staging switch; a drop on it goes before it.
    private func plugin(_ entry: (pair: Int, slot: EffectSlot), maxGraphicsHeight: CGFloat = OverviewPlugin.unbounded) -> some View {
        OverviewPlugin(pair: entry.pair, slot: entry.slot, place: "overview-\(column.id.uuidString)",
                       showsGainStaging: column.gainStaging?.contains(entry.slot.id) == true,
                       maxGraphicsHeight: maxGraphicsHeight, docked: !column.showsRack) { on in
            update { column in
                var ids = column.gainStaging ?? []
                ids.removeAll { $0 == entry.slot.id }
                if on { ids.append(entry.slot.id) }
                column.gainStaging = ids
            }
        }
        .dropDestination(for: String.self) { items, _ in drop(items, before: entry.slot.id) }
    }

    private var emptyHint: some View {
        Text("Drop effects here")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, minHeight: 60)
    }

    /// The chain index of the column's rack (nil: no rack, or its source is in no mix now).
    private var rackIndex: Int? {
        if let pair = column.rackPair { return pair }
        return column.rackChain.flatMap { model.chainIndex(ofSourceChain: $0) }
    }

    private func update(_ change: (inout OverviewColumn) -> Void) {
        guard let index = model.overviewColumns.firstIndex(where: { $0.id == column.id }) else { return }
        change(&model.overviewColumns[index])
    }

    /// The rack just chosen: its effects' interfaces come here.
    private func claimRack() {
        if let column = model.overviewColumns.first(where: { $0.id == column.id }) { model.claimRackInterfaces(column) }
    }

    /// An effect dragged here (from a chain or a column): docked.
    private func drop(_ items: [String], before: UUID?) -> Bool {
        guard !column.showsRack, let dragged = items.lazy.compactMap(EffectDrag.decode).first else { return false }
        model.dock(dragged.slot, in: column.id, before: before)
        return true
    }
}

/// Where an effect (or a rack) belongs – an output pair, a mixer strip (source), a mix – small,
/// in its color.
private struct OwnerLabel: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        let color = model.pairColorValue(pair)
        let name = pair < model.pairCount ? String(localized: "Outputs \(model.pairLabel(pair))") : model.pairLabel(pair)
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(name)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(color.opacity(0.22)))
        .help(String(localized: "Belongs to \(name)"))
    }
}

/// A docked effect: its name with bypass, its window and "undock", and its graphics below (the
/// EQ's curve, a JSFX plugin's graphics, an Audio Unit's interface; others as their name).
private struct OverviewPlugin: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    let slot: EffectSlot
    let place: String
    /// Its In/Out strips beside the graphics (its own switch in the column).
    let showsGainStaging: Bool
    /// In a row: no higher than the row.
    var maxGraphicsHeight: CGFloat = OverviewPlugin.unbounded
    /// Docked (can be taken out), not shown as part of a rack.
    var docked = true
    let onGainStaging: (Bool) -> Void

    var body: some View {
        let color = model.pairColorValue(pair)
        VStack(alignment: .leading, spacing: 4) {
            // Where it belongs: its strip's, mix's or outputs' name in their color, top left.
            OwnerLabel(pair: pair)
            HStack(spacing: 4) {
                EffectPowerButton(pair: pair, slot: slot)
                Text(model.slotName(slot))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(slot.bypassed ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                // Its interface elsewhere (a plugin has one): bring it here.
                InterfaceHereButton(slot: slot, place: place, compact: true)
                Toggle(isOn: Binding(get: { showsGainStaging }, set: { onGainStaging($0) })) {
                    Image(systemName: "gauge.with.needle")
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .help("Input/output gain and level meters beside this effect")
                if model.canOpenWindow(slot.id) {
                    Button { model.openJSFXGraphics(slot.id) } label: { Image(systemName: "macwindow") }
                        .buttonStyle(.borderless)
                        .help("Open the effect's own window")
                }
                Button { model.showEffectsEditor(pair: pair, slot: slot.id) } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Edit it in the effects window")
                if docked {
                    Button { model.undock(slot.id) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless)
                        .help("Take it out of the column (it stays in its chain)")
                }
            }
            // Dragged by its name: to another place in a column, or another column.
            .modifier(EffectDragSource(pair: pair, slot: slot, name: model.slotName(slot)))
            if showsGainStaging {
                // In left, Out right, as in the plugin windows.
                HStack(alignment: .top, spacing: 4) {
                    GainStagingSideStrip(slotID: slot.id, side: .input)
                    graphics
                        .opacity(slot.bypassed ? 0.5 : 1)
                        .frame(maxWidth: .infinity, minHeight: 150)
                    GainStagingSideStrip(slotID: slot.id, side: .output)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                graphics
                    .opacity(slot.bypassed ? 0.5 : 1)
            }
        }
        .padding(6)
        .padding(.leading, 3)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .windowBackgroundColor).opacity(0.6)))
        // Marked in the color of where it belongs: a tint, a frame, a bar on the left.
        .background(RoundedRectangle(cornerRadius: 6).fill(color.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.7), lineWidth: 1.5))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6)
                .fill(color)
                .frame(width: 4)
        }
    }

    /// The graphics follow the column's width (no height limit: a wide column, big graphics).
    static let unbounded: CGFloat = 4000

    @ViewBuilder
    private var graphics: some View {
        switch slot.kind {
        case .eq(let profileID):
            if let profile = model.eqProfile(profileID) {
                // As high as a third of the column's width (it grows with the column).
                EQCurveView(profile: profile)
                    .aspectRatio(3, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: maxGraphicsHeight)
            }
        case .jsfx:
            #if JSFX_GRAPHICS
            // Its graphics (several places may show them at once); else its name only.
            if let renderer = model.graphicsRenderer(slot.id) {
                JSFXGraphicsPanel(renderer: renderer, maxHeight: maxGraphicsHeight)
            }
            #else
            EmptyView()
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
            if let unit = model.audioUnit(slot.id), !model.reduceGraphics {
                AUInterfacePanel(unit: unit, slotID: slot.id, place: place, maxHeight: maxGraphicsHeight)
                    .id(ObjectIdentifier(unit))
            }
            #else
            EmptyView()
            #endif
        case .clap:
            #if CLAP
            if let node = model.clapNode(slot.id), node.hasGUI, !model.reduceGraphics {
                CLAPInterfacePanel(slotID: slot.id, node: node, place: place, maxHeight: maxGraphicsHeight)
                    .id(ObjectIdentifier(node))
            }
            #else
            EmptyView()
            #endif
        }
    }
}

/// The overview's width for its columns and rows (a full-width row takes it).
private struct OverviewAvailableWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var overviewAvailableWidth: CGFloat {
        get { self[OverviewAvailableWidthKey.self] }
        set { self[OverviewAvailableWidthKey.self] = newValue }
    }
}
