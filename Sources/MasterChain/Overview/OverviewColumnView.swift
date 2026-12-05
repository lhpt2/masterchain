import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// One column: its title (renamed in place), a menu to add effects, the effects with their
/// graphics, one below the other (scrolling).
struct OverviewColumnView: View {
    @Environment(RouterModel.self) private var model
    let column: OverviewColumn
    /// A single view in a window of its own (its key: the chain's), not a column of the overview.
    var standalone: String?

    /// Its settings as kept (in the overview's columns, or as the single view).
    private var stored: OverviewColumn? {
        if let standalone {
            return model.singleViews[standalone]
        }
        return model.overviewColumns.first { $0.id == column.id }
    }

    @Environment(\.overviewAvailableWidth) private var availableWidth
    @Environment(\.overviewAvailableHeight) private var availableHeight
    @State private var targeted = false
    /// The width while its edge is dragged.
    @State private var dragWidth: Double?
    @State private var dragStart: Double?

    // Parts of `body` on their own (in one expression they took the compiler about a second).

    /// The effects shown: a whole chain's (the column is its rack), or those docked here.
    private var shownSlots: [(pair: Int, slot: EffectSlot)] {
        if column.showsRack {
            guard let pair = rackIndex else { return [] }
            return model.chain(for: pair).map { (pair: pair, slot: $0) }
        }
        var found: [(pair: Int, slot: EffectSlot)] = []
        for id in column.slots {
            if let located = model.locateSlot(id) {
                found.append((pair: located.pair, slot: located.slot))
            }
        }
        return found
    }

    private var borderColor: Color {
        if targeted {
            return Color.accentColor
        }
        guard let pair = rackIndex else { return Color.secondary.opacity(0.25) }
        return model.pairColorValue(pair).opacity(0.8)
    }

    private var borderWidth: CGFloat {
        rackIndex == nil ? 1 : 1.5
    }

    @ViewBuilder private var widthGuide: some View {
        if let dragWidth {
            ResizeGuide(axis: .horizontal, size: dragWidth, total: Double(availableWidth))
                .offset(x: CGFloat(dragWidth) - 1)
        }
    }

    @ViewBuilder private var edgeBar: some View {
        if standalone == nil {
            ResizeBar(axis: .horizontal, help: widthHelp, onDrag: dragEdge, onEnd: endEdgeDrag, onReset: resetWidth)
                .offset(x: 6)
        }
    }

    /// Its right edge.
    private func dragEdge(_ translation: Double) {
        let start: Double = dragStart ?? shownWidth
        dragStart = start
        dragWidth = max(start + translation, OverviewColumn.minWidth)
    }

    private func endEdgeDrag() {
        if let width = dragWidth {
            update { column in
                column.width = width
                column.fillsWidth = nil
            }
        }
        dragWidth = nil
        dragStart = nil
    }

    private func resetWidth() {
        update { column in
            column.width = nil
            column.fillsWidth = nil
        }
        fitWidth()
    }

    private var widthHelp: Text {
        if column.horizontal {
            return Text("Drag to change the row's width; double-click to fit its effects")
        }
        return Text("Drag to change the column's width; double-click to fit its effects")
    }

    var body: some View {
        // A whole chain: its effects (side by side in a row, one below the other in a column) –
        // the column itself is the rack, marked in the chain's color.
        let slots: [(pair: Int, slot: EffectSlot)] = shownSlots
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: column.horizontal ? "rectangle.split.3x1" : "rectangle.split.1x2")
                    .foregroundStyle(.secondary)
                    // Dragged onto another column or row: put before it.
                    .draggable(standalone == nil ? OverviewColumn.dragPrefix + column.id.uuidString : "")
                    .help(column.horizontal ? Text("A row: its effects side by side – drag to put it elsewhere") : Text("A column: its effects one below the other – drag to put it elsewhere"))
                TextField("Column", text: Binding(
                    get: { column.title },
                    set: { title in update { $0.title = title } },
                ))
                .textFieldStyle(.plain)
                .font(.callout.weight(.semibold))
                Menu {
                    // A whole rack instead of single plugins.
                    Menu("Show a rack") {
                        ForEach(model.chainPairs, id: \.self) { pair in
                            Button(String(localized: "Outputs \(model.pairLabel(pair))")) {
                                chooseRack(wasEmpty: isEmpty) { $0.rackPair = pair; $0.rackChain = nil }
                            }
                        }
                        let sources = model.mixSources
                        if !sources.isEmpty {
                            Divider()
                            ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                                Button(model.sourceName(source.kind)) { chooseRack(wasEmpty: isEmpty) { $0.rackChain = source.chainKey; $0.rackPair = nil } }
                            }
                        }
                        Divider()
                        if !model.inputMixes.isEmpty {
                            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                                Button(model.mixName(index)) { chooseRack(wasEmpty: isEmpty) { $0.rackChain = RouterModel.mixChainKey(mix.id); $0.rackPair = nil } }
                            }
                        }
                    }
                    if standalone == nil {
                        let position = model.overviewColumns.firstIndex { $0.id == column.id } ?? 0
                        Button(column.horizontal ? "Move up" : "Move left") { model.moveOverviewColumn(column.id, by: -1) }
                            .disabled(position == 0)
                        Button(column.horizontal ? "Move down" : "Move right") { model.moveOverviewColumn(column.id, by: 1) }
                            .disabled(position >= model.overviewColumns.count - 1)
                        Divider()
                    }
                    Button {
                        update { $0.fillsWidth = $0.fillsWidth == true ? nil : true }
                    } label: {
                        if column.fillsWidth == true {
                            Label("Full width", systemImage: "checkmark")
                        } else {
                            Text("Full width")
                        }
                    }
                    if !column.horizontal {
                        Button {
                            update { $0.tallSideBySide = !$0.groupsTall }
                        } label: {
                            if column.groupsTall {
                                Label("Tall plugins side by side", systemImage: "checkmark")
                            } else {
                                Text("Tall plugins side by side")
                            }
                        }
                    }
                    if column.showsRack {
                        if standalone == nil {
                            Button("Open in a window of its own") { model.showSingleView(rackPair: column.rackPair, rackChain: column.rackChain) }
                        }
                        Button("Single plugins instead of the rack") { update { $0.rackPair = nil; $0.rackChain = nil } }
                    }
                    Divider()
                    let docked = Set(model.overviewColumns.flatMap(\.slots))
                    let effects = model.dockableEffects
                    if effects.isEmpty {
                        Text("No effects in the chains yet")
                    }
                    ForEach(effects, id: \.slot.id) { entry in
                        // Docked elsewhere already: it moves here.
                        Button(model.pluginWindowTitle(entry.slot.id) + (docked.contains(entry.slot.id) ? " ✓" : "")) {
                            let wasEmpty = isEmpty
                            model.dock(entry.slot.id, in: column.id)
                            fitFirst(wasEmpty: wasEmpty)
                        }
                        .disabled(column.slots.contains(entry.slot.id))
                    }
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Add an effect to this column")
                if standalone == nil {
                    Button(role: .destructive) {
                        model.overviewColumns.removeAll { $0.id == column.id }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help(column.horizontal ? Text("Remove the row (the effects stay in their chains)") : Text("Remove the column (the effects stay in their chains)"))
                }
            }
            // Where the chain belongs, in its color – unless its title says so already (or the
            // window's, for a single view).
            if column.showsRack, standalone == nil, let pair = rackIndex,
               ![OwnerLabel.name(model, pair), model.pairLabel(pair)].contains(column.title)
            {
                OwnerLabel(pair: pair)
            }
            if column.horizontal {
                // A row: side by side, sharing its width (scrolling when narrower than they need),
                // as high as the space it has.
                // Each effect as high as the row; its width its own (dragged at its right edge)
                // or a share of what the others leave. Wider than the row together: it scrolls.
                GeometryReader { geo in
                    let own = column.itemWidths ?? [:]
                    let fixed = slots.compactMap { own[$0.slot.id.uuidString] }.reduce(0, +)
                    let shared = slots.filter { own[$0.slot.id.uuidString] == nil }.count
                    let spacing = 8 * CGFloat(max(slots.count - 1, 0))
                    let share = shared == 0 ? 0 : max((geo.size.width - spacing - CGFloat(fixed)) / CGFloat(shared), CGFloat(OverviewColumn.minWidth))
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(slots, id: \.slot.id) { entry in
                                let key = entry.slot.id.uuidString
                                let width = own[key].map { CGFloat($0) } ?? share
                                RowItem(width: width, height: geo.size.height, total: geo.size.width) {
                                    plugin(entry, maxGraphicsHeight: max(geo.size.height - 70, 60), fillsHeight: true)
                                } onWidth: { new in
                                    update { column in
                                        var widths = column.itemWidths ?? [:]
                                        widths[key] = new
                                        column.itemWidths = widths
                                    }
                                }
                            }
                            if slots.isEmpty {
                                emptyHint
                            }
                        }
                        .frame(minWidth: geo.size.width, maxHeight: geo.size.height, alignment: .topLeading)
                    }
                }
                .frame(maxHeight: .infinity)
                .clipped()
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 8) {
                        // Tall plugins following each other: side by side, sharing the width.
                        let groups = model.overviewGroups(slots, slot: { $0.slot }, grouping: column.groupsTall)
                        ForEach(groups, id: \.first!.slot.id) { group in
                            if group.count == 1 {
                                plugin(group[0])
                            } else {
                                HStack(alignment: .top, spacing: 8) {
                                    ForEach(group, id: \.slot.id) { entry in
                                        plugin(entry)
                                            .frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                        if slots.isEmpty {
                            emptyHint
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipped()
            }
        }
        .padding(6)
        .frame(width: CGFloat(shownWidth))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(targeted ? 0.16 : 0.07)))
        // A whole chain: marked like its rack, a tint and a frame in its color (single effects
        // each in the color of their own chain).
        .background {
            if let pair = rackIndex {
                RoundedRectangle(cornerRadius: 8).fill(model.pairColorValue(pair).opacity(0.08))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(borderColor, lineWidth: borderWidth))
        // A drop on the column (not on an effect): at the end.
        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { targeted = $0 }
        // While its edge is dragged: where it will be (applied when the mouse is let go – laying
        // the plugins out anew at every step is too slow).
        .overlay(alignment: .leading) { widthGuide }
        // Its right edge changes its width (in the overview).
        .overlay(alignment: .trailing) { edgeBar }
        .padding(.trailing, standalone == nil ? 8 : 0)
    }

    /// Its width: its own, the overview's whole width, or – none of its own – an even share of
    /// what the columns and rows with their own widths leave.
    private var shownWidth: Double {
        guard availableWidth > 0 else { return column.width ?? column.usualWidth }
        if column.fillsWidth == true || standalone != nil {
            return max(Double(availableWidth) - 8, OverviewColumn.minWidth)
        }
        if let width = column.width {
            return width
        }
        return evenWidth
    }

    /// An even share of the width the columns and rows with their own widths leave.
    private var evenWidth: Double {
        let columns = model.overviewColumns
        let own = columns.filter { $0.width != nil && $0.fillsWidth != true }
        let shared = max(columns.count - own.count, 1)
        let left = Double(availableWidth) - own.reduce(0) { $0 + ($1.width ?? 0) + 8 } - 8 * Double(shared)
        return max(left / Double(shared), OverviewColumn.minWidth)
    }

    /// The first effect (or a rack) in an empty column: it gets the width at which its effects
    /// fill the height up to the mixer, when there is room for that and their graphics don't get
    /// too small; else it keeps its even share.
    private func fitFirst(wasEmpty: Bool) {
        guard wasEmpty, column.fillsWidth != true else { return }
        fitWidth()
    }

    /// The width at which its effects fill the height up to the mixer (room and size allowing);
    /// else an even share. Also on a double-click on its edge.
    private func fitWidth() {
        guard standalone == nil, let current = stored else { return }
        let rackPair = current.rackChain.flatMap { model.chainIndex(ofSourceChain: $0) } ?? current.rackPair
        let slots = current.showsRack
            ? (rackPair.map { model.chain(for: $0) } ?? [])
            : current.slots.compactMap { model.locateSlot($0)?.slot }
        // The space for its effects: below its header and its owner label.
        let height = availableHeight - 12 - 32 - (current.showsRack ? 20 : 0)
        // Room: what the others leave, those without a width of their own at their narrowest.
        let others = model.overviewColumns.filter { $0.id != column.id }
            .reduce(0.0) { $0 + ($1.fillsWidth == true ? 0 : ($1.width ?? OverviewColumn.minWidth)) + 8 }
        let room = max(availableWidth - CGFloat(others) - 8, 0)
        let width = model.overviewFitWidth(slots, row: current.horizontal, rack: false,
                                           height: height, maxWidth: room, groupsTall: current.groupsTall)
        update { $0.width = width }
    }

    /// Whether the column shows nothing yet (no effect, no rack).
    private var isEmpty: Bool {
        guard let current = stored else { return false }
        return !current.showsRack && current.slots.isEmpty
    }

    /// A docked effect, with its own gain staging switch; a drop on it goes before it.
    private func plugin(_ entry: (pair: Int, slot: EffectSlot), maxGraphicsHeight: CGFloat = OverviewPlugin.unbounded,
                        fillsHeight: Bool = false) -> some View
    {
        OverviewPlugin(pair: entry.pair, slot: entry.slot, place: "overview-\(column.id.uuidString)",
                       showsGainStaging: column.gainStaging?.contains(entry.slot.id) == true,
                       maxGraphicsHeight: maxGraphicsHeight, docked: !column.showsRack, fillsHeight: fillsHeight)
        { on in
            update { column in
                var ids = column.gainStaging ?? []
                ids.removeAll { $0 == entry.slot.id }
                if on {
                    ids.append(entry.slot.id)
                }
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
        if let pair = column.rackPair {
            return pair
        }
        return column.rackChain.flatMap { model.chainIndex(ofSourceChain: $0) }
    }

    private func update(_ change: (inout OverviewColumn) -> Void) {
        if let standalone {
            guard var view = model.singleViews[standalone] else { return }
            change(&view)
            model.singleViews[standalone] = view
            return
        }
        guard let index = model.overviewColumns.firstIndex(where: { $0.id == column.id }) else { return }
        change(&model.overviewColumns[index])
    }

    /// A rack chosen (from `wasEmpty`: an empty column): its effects' interfaces come here, its width
    /// fits them.
    private func chooseRack(wasEmpty: Bool, _ change: (inout OverviewColumn) -> Void) {
        update(change)
        if let column = stored {
            model.claimRackInterfaces(column)
        }
        fitFirst(wasEmpty: wasEmpty)
    }

    /// An effect dragged here (from a chain or a column): docked.
    private func drop(_ items: [String], before: UUID?) -> Bool {
        // A column or row dragged by its icon: put before this one.
        if let moved = items.lazy.compactMap({ $0.hasPrefix(OverviewColumn.dragPrefix) ? UUID(uuidString: String($0.dropFirst(OverviewColumn.dragPrefix.count))) : nil }).first {
            model.moveOverviewColumn(moved, before: column.id)
            return true
        }
        guard !column.showsRack, let dragged = items.lazy.compactMap(EffectDrag.decode).first else { return false }
        let wasEmpty = isEmpty
        model.dock(dragged.slot, in: column.id, before: before)
        fitFirst(wasEmpty: wasEmpty)
        return true
    }
}

/// Where an effect (or a rack) belongs – an output pair, a mixer strip (source), a mix – small,
/// in its color.
struct OwnerLabel: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    static func name(_ model: RouterModel, _ pair: Int) -> String {
        pair < model.pairCount ? String(localized: "Outputs \(model.pairLabel(pair))") : model.pairLabel(pair)
    }

    var body: some View {
        let color = model.pairColorValue(pair)
        let name = Self.name(model, pair)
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
struct OverviewPlugin: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    let slot: EffectSlot
    let place: String
    /// Its In/Out strips beside the graphics (its own switch in the column).
    let showsGainStaging: Bool
    /// In a row: no higher than the row.
    var maxGraphicsHeight: CGFloat = OverviewPlugin.unbounded
    /// Docked (can be taken out), not shown as part of a rack.
    var docked = true
    /// In a row: as high as the row (its box too).
    var fillsHeight = false
    let onGainStaging: (Bool) -> Void

    var body: some View {
        let color = model.pairColorValue(pair)
        VStack(alignment: .leading, spacing: 4) {
            // Where it belongs: its strip's, mix's or outputs' name in their color, top left (in a
            // whole chain's column the column says it once).
            if docked {
                OwnerLabel(pair: pair)
            }
            HStack(spacing: 4) {
                EffectPowerButton(pair: pair, slot: slot)
                Text(model.slotName(slot))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(slot.bypassed ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                // Its interface elsewhere (a plugin has one): bring it here.
                InterfaceHereButton(slot: slot, place: place, compact: true)
                interfaceModeMenu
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
            .contextMenu { EffectTransferMenus(slotID: slot.id, from: pair) }
            if showsGainStaging, fillsHeight {
                // In a row: the strips over the whole height, the plugin as large as it fits
                // between them.
                HStack(alignment: .top, spacing: 4) {
                    GainStagingSideStrip(slotID: slot.id, side: .input)
                    graphics
                        .opacity(slot.bypassed ? 0.5 : 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    GainStagingSideStrip(slotID: slot.id, side: .output)
                }
                .frame(maxHeight: .infinity)
            } else if showsGainStaging {
                // In a column: as in a row, the strips over the effect's whole height (down to
                // the next one), the plugin at the top between them.
                HStack(alignment: .top, spacing: 4) {
                    GainStagingSideStrip(slotID: slot.id, side: .input)
                        .frame(maxHeight: .infinity)
                    graphics
                        .opacity(slot.bypassed ? 0.5 : 1)
                        .frame(maxWidth: .infinity, minHeight: 150, alignment: .top)
                    GainStagingSideStrip(slotID: slot.id, side: .output)
                        .frame(maxHeight: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                graphics
                    .opacity(slot.bypassed ? 0.5 : 1)
            }
        }
        .frame(maxHeight: fillsHeight ? .infinity : nil, alignment: .top)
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

    /// What it shows here: as chosen, else its interface when that is here or free, else its controls.
    private var interfaceMode: RackInterfaceMode {
        #if AUDIO_UNITS
            model.rackInterfaceMode(slot.id, place: place)
                ?? (model.audioUnitInterfaceOwner(slot.id).map { $0 == place } ?? true ? .interface : .controls)
        #else
            .interface
        #endif
    }

    /// Whether the effect has an interface of its own (an Audio Unit, a CLAP effect with one).
    private var hasOwnInterface: Bool {
        switch slot.kind {
        case .audioUnit:
            #if AUDIO_UNITS
                model.audioUnit(slot.id) != nil
            #else
                false
            #endif
        case .clap:
            #if CLAP
                model.clapNode(slot.id)?.hasGUI == true
            #else
                false
            #endif
        default:
            false
        }
    }

    /// Interface, controls or both – for effects with an interface of their own (Audio Units,
    /// CLAP effects).
    @ViewBuilder
    private var interfaceModeMenu: some View {
        if hasOwnInterface {
            Menu {
                ForEach(RackInterfaceMode.allCases, id: \.self) { mode in
                    Button {
                        model.setRackInterfaceMode(mode, for: slot.id, place: place)
                        if case .clap = slot.kind {
                            #if CLAP
                                if mode.showsInterface {
                                    model.claimCLAPInterface(slot.id, place: place)
                                } else {
                                    model.releaseCLAPInterface(slot.id, place: place)
                                }
                            #endif
                        } else {
                            #if AUDIO_UNITS
                                if mode.showsInterface {
                                    model.claimAudioUnitInterface(slot.id, place: place)
                                } else {
                                    model.releaseAudioUnitInterface(slot.id, place: place)
                                }
                            #endif
                        }
                    } label: {
                        if interfaceMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            } label: {
                Image(systemName: interfaceMode == .controls ? "slider.horizontal.below.rectangle" : "rectangle.on.rectangle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Show its interface, its controls, or both")
        }
    }

    private var graphics: some View {
        EffectGraphics(slot: slot, place: place, maxHeight: maxGraphicsHeight, eqHeight: nil, interfaceMode: interfaceMode)
    }
}
