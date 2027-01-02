import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

struct OverviewView: View {
    @Environment(RouterModel.self) private var model
    /// The layout (`OverviewLayout`): where the mixer and the matrix are, the docks' sizes.
    @AppStorage(Keys.overviewLayout) private var layoutData = Data()
    /// A dock's edge being dragged: which place, its size when the drag began, its size now
    /// (applied when the mouse is let go, a guide meanwhile).
    @State private var drag: (place: OverviewPlace, start: Double, size: Double)?
    /// The shares of a dock's panels while a handle between them is dragged.
    @State private var split: (place: OverviewPlace, start: [Double], shares: [Double])?
    @EnvironmentObject private var liveResize: OverviewLiveResize
    /// The size laid out last; kept while the window is resized live.
    @State private var laidOut: CGSize?

    var body: some View {
        GeometryReader { geo in
            // While the window is resized live, the content keeps its size (laid out anew once
            // the mouse is let go): plugin interfaces are slow to lay out at every step.
            let size = liveResize.active ? (laidOut ?? geo.size) : geo.size
            content(size: size)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
                .onAppear { laidOut = geo.size }
                .onChange(of: geo.size) {
                    _, new in if !liveResize.active {
                        laidOut = new
                    }
                }
                .onChange(of: liveResize.active) {
                    _, active in if !active {
                        laidOut = geo.size
                    }
                }
        }
        .frame(minWidth: 700, minHeight: 520)
    }

    private func content(size: CGSize) -> some View {
        let layout = OverviewLayout.current
        _ = layoutData // follows its changes
        let left = layout.panels(at: .left), right = layout.panels(at: .right)
        let top = layout.panels(at: .top), bottom = layout.panels(at: .bottom)
        // The middle: the top dock, the bottom one under it. Empty: the sides share the window.
        let middle = !top.isEmpty || !bottom.isEmpty
        let barHeight: CGFloat = 30
        let height = Double(size.height - barHeight)
        // A side at least 220 wide, leaving the middle 480 (each dock's size kept apart).
        let leftWidth = clamp(layout.leftWidth, 220, Double(size.width) - 480 - (right.isEmpty ? 0 : 220))
        let rightWidth = clamp(layout.rightWidth, 220, Double(size.width) - 480 - (left.isEmpty ? 0 : leftWidth))
        let bottomHeight = clamp(layout.bottomHeight, max(height * 0.2, 260), height - 160)
        return VStack(spacing: 0) {
            // The window's bar: its grip in the corner, the views, windows and more.
            HStack(spacing: 8) {
                WindowDragGrip()
                    .frame(width: 18, height: 18)
                    .help("Drag to move the window (⌘-drag anywhere works too)")
                OverviewViewsMenu()
                OverviewWindowsMenu()
                OverviewMoreMenu()
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: barHeight)
            HStack(spacing: 0) {
                if middle {
                    dock(left, .left, size: leftWidth)
                    VStack(spacing: 0) {
                        dock(top, .top, size: nil)
                        dock(bottom, .bottom, size: top.isEmpty ? nil : bottomHeight)
                    }
                    dock(right, .right, size: rightWidth)
                } else {
                    dock(left + right, .left, size: nil)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
        // Where the edge being dragged will go.
        .overlay(alignment: drag?.place == .left ? .leading : drag?.place == .right ? .trailing : .bottom) {
            if let drag {
                let offset = CGFloat(drag.size) + 4
                ResizeGuide(axis: drag.place == .bottom ? .vertical : .horizontal, size: drag.size,
                            total: drag.place == .bottom ? height : Double(size.width))
                    .offset(x: drag.place == .left ? offset : drag.place == .right ? -offset : 0,
                            y: drag.place == .bottom ? -offset : 0)
            }
        }
    }

    private func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), max(high, low))
    }

    /// The panels at a place side by side (the later on the right), with the edge to drag
    /// towards the middle; size nil: they fill what there is (no edge).
    @ViewBuilder private func dock(_ panels: [OverviewPanel], _ place: OverviewPlace, size: Double?) -> some View {
        if !panels.isEmpty {
            // Several panels: a handle between each two shares the room (kept per place).
            let panes = GeometryReader { geo in
                let equal = Array(repeating: 1 / Double(panels.count), count: panels.count)
                let stored = OverviewLayout.current.splits[place]
                let shares = split?.place == place ? split!.shares : stored?.count == panels.count ? stored! : equal
                let total = max(Double(geo.size.width) - 8 * Double(panels.count - 1), 1)
                HStack(spacing: 0) {
                    ForEach(Array(panels.enumerated()), id: \.element) { index, panel in
                        if index > 0 {
                            // Moves the border between this panel and the one before it.
                            ResizeBar(axis: .horizontal, help: Text("Drag to share the room between them; double-click: equal shares")) { translation in
                                var new = split?.start ?? shares
                                let delta = min(max(translation / total, 0.1 - new[index - 1]), new[index] - 0.1)
                                new[index - 1] += delta
                                new[index] -= delta
                                split = (place, split?.start ?? shares, new)
                            } onEnd: {
                                if let split { setSplit(place, split.shares) }
                                split = nil
                            } onReset: {
                                setSplit(place, equal)
                            }
                        }
                        Group {
                            switch panel {
                            case .plugins: OverviewColumns()
                            case .mixer: InputMixerView(embedded: true)
                            case .matrix: RoutingMatrixView().padding(8)
                            }
                        }
                        .frame(width: CGFloat(total * shares[index]))
                        .frame(maxHeight: .infinity)
                        .clipped()
                    }
                }
            }
            if let size {
                let edge = ResizeBar(axis: place == .bottom ? .vertical : .horizontal,
                                     help: Text("Drag to change the size; double-click for the usual size")) { translation in
                    // Left: dragging right widens it; right and bottom: dragging left or up.
                    let start = drag?.start ?? size
                    drag = (place, start, start + (place == .left ? translation : -translation))
                } onEnd: {
                    if let drag { resize(place, drag.size) }
                    drag = nil
                } onReset: {
                    resize(place, place == .bottom ? 380 : 420)
                }
                switch place {
                case .left: HStack(spacing: 0) { panes.frame(width: size); edge }
                case .right: HStack(spacing: 0) { edge; panes.frame(width: size) }
                default: VStack(spacing: 0) { edge; panes.frame(height: size) }
                }
            } else {
                panes
            }
        }
    }

    private func setSplit(_ place: OverviewPlace, _ shares: [Double]) {
        var layout = OverviewLayout.current
        layout.splits[place] = shares
        layout.apply()
    }

    private func resize(_ place: OverviewPlace, _ size: Double) {
        var layout = OverviewLayout.current
        switch place {
        case .left: layout.leftWidth = size
        case .right: layout.rightWidth = size
        default: layout.bottomHeight = size
        }
        layout.apply()
    }
}

/// The screen dimmed behind the overview overlay; a click on it hides the overlay.
final class OverlayBackdrop: NSWindow {
    private let onClick: () -> Void

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        backgroundColor = NSColor.black.withAlphaComponent(0.28)
        isOpaque = false
        hasShadow = false
        level = .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool {
        false
    }

    override func mouseDown(with _: NSEvent) {
        onClick()
    }
}

/// An effect in a row: as high as the row, its width dragged at its right edge (applied when the
/// mouse is let go, a guide meanwhile; double-click: back to a share of the row).
struct RowItem<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    /// The row's width (the guide shows the share of it).
    let total: CGFloat
    @ViewBuilder let content: () -> Content
    let onWidth: (Double?) -> Void
    @State private var dragWidth: Double?
    @State private var dragStart: Double?

    var body: some View {
        content()
            .frame(width: width, height: height, alignment: .top)
            .clipped()
            .overlay(alignment: .leading) {
                if let dragWidth {
                    ResizeGuide(axis: .horizontal, size: dragWidth, total: Double(total))
                        .offset(x: CGFloat(dragWidth) - 1)
                }
            }
            .overlay(alignment: .trailing) {
                ResizeBar(axis: .horizontal, help: Text("Drag to change the effect's width; double-click for its share of the row")) { translation in
                    let start = dragStart ?? Double(width)
                    dragStart = start
                    dragWidth = max(start + translation, OverviewColumn.minWidth)
                } onEnd: {
                    if let dragWidth {
                        onWidth(dragWidth)
                    }
                    dragWidth = nil
                    dragStart = nil
                } onReset: {
                    onWidth(nil)
                }
                .offset(x: 6)
            }
    }
}

/// Whether the overview window is being resized live (its content waits for the end).
@MainActor
final class OverviewLiveResize: ObservableObject {
    @Published var active = false
}

/// Where an edge being dragged will go: a line in the accent color, with the size as a share of
/// the whole (the overview's width for a column, its height for the mixer).
struct ResizeGuide: View {
    let axis: ResizeBar.Axis
    let size: Double
    let total: Double

    var body: some View {
        let label = Text(total > 0 ? "\(Int((size / total * 100).rounded())) %" : "")
            .font(.caption2.monospacedDigit())
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor))
            .foregroundStyle(.white)
        if axis == .horizontal {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 2)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) { label.fixedSize().offset(y: 4) }
                .allowsHitTesting(false)
        } else {
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
                .frame(maxWidth: .infinity)
                .overlay { label.fixedSize() }
                .allowsHitTesting(false)
        }
    }
}

/// A bar to drag (a column's width, the mixer's height), like the mixer strips' edges: the
/// cursor shows the direction, a double-click goes back to the usual size.
struct ResizeBar: View {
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
                if !dragging {
                    NSCursor.arrow.set()
                }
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
                if !hovering {
                    NSCursor.arrow.set()
                }
            })
        .onTapGesture(count: 2) { onReset() }
        .help(help)
    }
}

/// The upper half: the columns side by side, a button to add one.
struct OverviewColumns: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Plugins").font(.headline)
                Text("Drag effects here (from the mixer, the effects window or another column), or add them with a column's menu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            if model.overviewColumns.isEmpty {
                VStack(spacing: 6) {
                    Text("No columns yet.")
                    Text("Add a column or a row above, then drag effects into it – from the effects window, the mixer or a rack.")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    ScrollView(.horizontal) {
                        // Lazy: only the columns in view are made and laid out.
                        LazyHStack(alignment: .top, spacing: 0) {
                            // Rows that follow each other stand one below the other (sharing the
                            // height); columns side by side.
                            ForEach(Self.groups(model.overviewColumns), id: \.first!.id) { group in
                                if group.count > 1 {
                                    VStack(alignment: .leading, spacing: 8) {
                                        ForEach(group) { column in OverviewColumnView(column: column) }
                                    }
                                } else {
                                    OverviewColumnView(column: group[0])
                                }
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .environment(\.overviewAvailableWidth, geo.size.width)
                    .environment(\.overviewAvailableHeight, geo.size.height)
                }
            }
        }
        .padding(10)
    }
}

/// The overview's less used controls in one menu, as in the mixer.
struct OverviewMoreMenu: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.overviewLayout) private var layoutData = Data()

    var body: some View {
        let _ = layoutData
        let layout = OverviewLayout.current
        Menu {
            Button {
                model.overviewColumns.append(OverviewColumn(title: String(localized: "Column \(model.overviewColumns.count + 1)")))
            } label: {
                Label("Add column", systemImage: "rectangle.split.1x2")
            }
            Button {
                model.overviewColumns.append(OverviewColumn(title: String(localized: "Row \(model.overviewColumns.count + 1)"), isRow: true))
            } label: {
                Label("Add row", systemImage: "rectangle.split.3x1")
            }
            Divider()
            // Where the plugins, the mixer and the matrix are (sharing a place: the one placed last
            // on the right).
            ForEach(OverviewPanel.allCases, id: \.self) { panel in
                Picker(selection: Binding(get: { layout.place(of: panel) }, set: { place in change { $0.setPlace(place, of: panel) } })) {
                    Text("Hidden").tag(OverviewPlace.hidden)
                    Text("Top").tag(OverviewPlace.top)
                    Text("Left").tag(OverviewPlace.left)
                    Text("Right").tag(OverviewPlace.right)
                    Text("Bottom").tag(OverviewPlace.bottom)
                } label: {
                    switch panel {
                    case .plugins: Label("Plugins", systemImage: "puzzlepiece.extension")
                    case .mixer: Label("Mixer", systemImage: "slider.vertical.3")
                    case .matrix: Label("Routing matrix", systemImage: "square.grid.3x3")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More: add a column or a row; put the plugins, the mixer and the routing matrix at the top, left, right or bottom")
    }

    private func change(_ edit: (inout OverviewLayout) -> Void) {
        var layout = OverviewLayout.current
        edit(&layout)
        layout.apply()
    }
}

/// MasterChain's other windows, from the overview (the overlay goes first, it would cover them).
struct OverviewWindowsMenu: View {
    @Environment(RouterModel.self) private var model

    /// MasterChain's other windows as small buttons (icon, name as tooltip); groups apart.
    var body: some View {
        let buttons: [[(String, String, () -> Void)]] = [
            [(String(localized: "Effects window"), "slider.horizontal.3", { model.showEffectsEditor() }),
             (String(localized: "Input mixer"), "slider.vertical.3", { model.showMixer() })],
            [(String(localized: "Routing matrix"), "square.grid.3x3", { model.showRoutingMatrix() }),
             (String(localized: "Audio graph"), "point.3.connected.trianglepath.dotted", { model.showGraph() }),
             (String(localized: "Rules/Defaults"), "list.bullet.rectangle", { model.showRules() })],
            [(String(localized: "Settings…"), "gearshape", { model.showSettings() })],
        ]
        HStack(spacing: 2) {
            ForEach(buttons.indices, id: \.self) { group in
                if group > 0 { Divider().frame(height: 14).padding(.horizontal, 3) }
                ForEach(buttons[group].indices, id: \.self) { index in
                    let (title, symbol, show) = buttons[group][index]
                    Button { open(show) } label: { Image(systemName: symbol).frame(width: 20, height: 18) }
                        .buttonStyle(.borderless)
                        .help(Text(verbatim: title))
                        .accessibilityLabel(Text(verbatim: title))
                }
            }
        }
        .fixedSize()
    }

    private func open(_ show: @escaping () -> Void) {
        model.windows?.overview.endOverlay()
        // After the overlay has gone (so the window comes in front of everything).
        DispatchQueue.main.async { show() }
    }
}

/// Saved views of the overview: load one, save the current one (named), delete one.
struct OverviewViewsMenu: View {
    @Environment(RouterModel.self) private var model
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        let views = model.overviewViews
        Menu {
            Button(OverviewPreset.allMixes.name) { model.loadOverviewView(model.overviewPreset(.allMixes)) }
                .disabled(model.inputMixes.isEmpty)
            Button(OverviewPreset.allOutputs.name) { model.loadOverviewView(model.overviewPreset(.allOutputs)) }
                .disabled(model.chainPairs.isEmpty)
            Button(OverviewPreset.allOutputsAsRows.name) { model.loadOverviewView(model.overviewPreset(.allOutputsAsRows)) }
                .disabled(model.chainPairs.isEmpty)
            Button(OverviewPreset.allMixesAsRows.name) { model.loadOverviewView(model.overviewPreset(.allMixesAsRows)) }
            Menu("Single Channel Strip") {
                ForEach(model.chainPairs, id: \.self) { pair in
                    let title = model.outputPairTitle(pair)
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
                Divider()
                if !model.inputMixes.isEmpty {
                    ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                        let title = model.mixName(index)
                        Button(title) {
                            model.loadOverviewView(model.overviewPreset(.channelStrip(pair: nil, chain: RouterModel.mixChainKey(mix.id), title: title)))
                        }
                    }
                }
            }
            Divider()
            if views.isEmpty {
                Text("No saved views yet")
            }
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

extension OverviewColumns {
    /// Columns alone, rows following each other together.
    static func groups(_ columns: [OverviewColumn]) -> [[OverviewColumn]] {
        var groups: [[OverviewColumn]] = []
        for column in columns {
            if column.horizontal, let last = groups.last, last.first?.horizontal == true {
                groups[groups.count - 1].append(column)
            } else {
                groups.append([column])
            }
        }
        return groups
    }
}

extension EnvironmentValues {
    @Entry var overviewAvailableWidth: CGFloat = 0

    @Entry var overviewAvailableHeight: CGFloat = 0
}

/// A chain in a window of its own – a single view, as a column (its effects one below the other)
/// or a row (side by side), with everything a column of the overview has. Takes the place of the
/// former rack windows.
struct SingleChainView: View {
    @Environment(RouterModel.self) private var model
    /// The chain's key ("pair-N", "source-…").
    let key: String

    var body: some View {
        GeometryReader { geo in
            if let column = model.singleViews[key] {
                OverviewColumnView(column: column, standalone: key)
                    .environment(\.overviewAvailableWidth, geo.size.width - 12)
                    .environment(\.overviewAvailableHeight, geo.size.height - 12)
                    .padding(6)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .frame(minWidth: 260, minHeight: 200)
        .onAppear { model.ensureSingleView(key) }
    }
}
