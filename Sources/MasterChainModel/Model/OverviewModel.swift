import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// A column of the overview window: plugins docked into it, shown with their graphics.
package struct OverviewColumn: Codable, Equatable, Identifiable {
    package var id = UUID()
    package var title: String
    /// The effects shown, by slot ID (ones no longer in a chain are left out when shown).
    package var slots: [UUID] = []
    /// Its width (dragged at its right edge; missing: the usual one).
    package var width: Double?
    /// A whole rack instead of single plugins: an output pair's chain …
    package var rackPair: Int?
    /// … or a mixer source's or mix's chain (its key).
    package var rackChain: String?

    package var showsRack: Bool {
        rackPair != nil || rackChain != nil
    }

    /// The docked effects that show their gain staging strips (each its own switch).
    package var gainStaging: [UUID]?
    /// A row: its effects side by side (as high as the space above the mixer), not one below
    /// the other.
    package var isRow: Bool?
    /// In a row: the effects' own widths (by slot ID; missing: a share of the row's width).
    package var itemWidths: [String: Double]?

    /// As wide as the overview (dragging its edge gives it a width of its own again).
    package var fillsWidth: Bool?
    /// In a column: plugins whose interface is higher than wide, one after the other, side by
    /// side (missing: yes).
    package var tallSideBySide: Bool?

    /// (Written out: a struct's own initializer isn't seen outside its module.)
    package init(id: UUID = UUID(), title: String, slots: [UUID] = [], width: Double? = nil, rackPair: Int? = nil,
                 rackChain: String? = nil, gainStaging: [UUID]? = nil, isRow: Bool? = nil,
                 itemWidths: [String: Double]? = nil, fillsWidth: Bool? = nil, tallSideBySide: Bool? = nil)
    {
        self.id = id
        self.title = title
        self.slots = slots
        self.width = width
        self.rackPair = rackPair
        self.rackChain = rackChain
        self.gainStaging = gainStaging
        self.isRow = isRow
        self.itemWidths = itemWidths
        self.fillsWidth = fillsWidth
        self.tallSideBySide = tallSideBySide
    }

    package var groupsTall: Bool {
        tallSideBySide ?? true
    }

    package var horizontal: Bool {
        isRow == true
    }

    package var usualWidth: Double {
        horizontal ? Self.defaultRowWidth : Self.defaultWidth
    }

    package static let defaultRowWidth: Double = 720

    package static let defaultWidth: Double = 320
    /// What a column or row is dragged as (by its icon).
    package static let dragPrefix = "masterchain-overview-column:"
    package static let minWidth: Double = 180
}

/// A panel the overview can show beside or below its plugins.
package enum OverviewPanel: String, Codable, CaseIterable {
    case plugins, mixer, matrix
}

/// Where a panel is in the overview.
package enum OverviewPlace: String, Codable, CaseIterable {
    case hidden = "", top, left, right, bottom
}

/// What the overview shows where: the plugins, the mixer and the matrix at the top, left, right
/// or bottom (sharing a place: side by side, the one placed later on the right), the docks'
/// sizes. Kept in the defaults (the view follows them), and in saved views.
package struct OverviewLayout: Codable, Equatable {
    package var places: [OverviewPanel: OverviewPlace] = [.plugins: .top, .mixer: .bottom]
    /// The panels in the order they were placed (the later on the right).
    package var order = OverviewPanel.allCases
    package var leftWidth = 420.0
    package var rightWidth = 420.0
    package var bottomHeight = 380.0
    /// Per place shared by two panels or more: each one's share of it (summing to 1).
    package var splits: [OverviewPlace: [Double]] = [:]

    package func place(of panel: OverviewPanel) -> OverviewPlace {
        places[panel] ?? .hidden
    }

    /// The panels at a place, left to right.
    package func panels(at place: OverviewPlace) -> [OverviewPanel] {
        order.filter { self.place(of: $0) == place }
    }

    /// Puts a panel somewhere; it goes after the others (on the right where they share it).
    package mutating func setPlace(_ place: OverviewPlace, of panel: OverviewPanel) {
        places[panel] = place
        order.removeAll { $0 == panel }
        order.append(panel)
    }

    package static var current: OverviewLayout {
        Stored.defaults.data(forKey: Keys.overviewLayout).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? OverviewLayout()
    }

    /// Makes it the overview's layout.
    package func apply() {
        Stored.defaults.set(try? JSONEncoder().encode(self), forKey: Keys.overviewLayout)
    }
}

/// A saved view of the overview: its columns and rows, and where its panels are.
package struct SavedOverviewView: Codable, Equatable, Identifiable {
    package var id = UUID()
    package var name: String
    package var columns: [OverviewColumn]
    package var layout: OverviewLayout
}

/// A built-in overview view.
package enum OverviewPreset {
    case allMixes, allOutputs, allOutputsAsRows, allMixesAsRows
    /// One chain (an output pair's, or a source's or mix's by key) as a full-width row.
    case channelStrip(pair: Int?, chain: String?, title: String)

    package var name: String {
        switch self {
        case .allMixes: String(localized: "All Mixes")
        case .allOutputs: String(localized: "All Outputs")
        case .allOutputsAsRows: String(localized: "All Outputs as Rows")
        case .allMixesAsRows: String(localized: "All Mixes as Rows")
        case let .channelStrip(_, _, title): String(localized: "Single Channel Strip: \(title)")
        }
    }
}

extension RouterModel {
    /// The saved overview views, by name.
    package var overviewViews: [SavedOverviewView] {
        get {
            _ = viewState.fileRevision
            guard let data = defaults.data(forKey: Keys.overviewViews),
                  let views = try? JSONDecoder().decode([SavedOverviewView].self, from: data) else { return [] }
            return views
        }
        set {
            viewState.fileRevision += 1
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.overviewViews)
            }
        }
    }

    /// Saves what the overview shows now under `name` (one of that name is replaced).
    package func saveOverviewView(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        var views = overviewViews
        let view = SavedOverviewView(id: views.first { $0.name == name }?.id ?? UUID(), name: name,
                                     columns: overviewColumns, layout: .current)
        if let index = views.firstIndex(where: { $0.name == name }) {
            views[index] = view
        } else {
            views.append(view)
        }
        overviewViews = views
    }

    /// Shows a saved view: its columns and rows (their interfaces come into them), its mixer half.
    package func loadOverviewView(_ view: SavedOverviewView) {
        overviewColumns = view.columns
        view.layout.apply()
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
    package func overviewPreset(_ preset: OverviewPreset) -> SavedOverviewView {
        let columns: [OverviewColumn] = switch preset {
        case .allMixes:
            inputMixes.enumerated().map { index, mix in
                OverviewColumn(title: mixName(index), rackChain: Self.mixChainKey(mix.id))
            }
        case .allOutputs:
            chainPairs.map { pair in
                OverviewColumn(title: outputPairTitle(pair), rackPair: pair)
            }
        case .allOutputsAsRows:
            // One below the other, each across the whole width, its effects side by side.
            chainPairs.map { pair in
                OverviewColumn(title: outputPairTitle(pair), rackPair: pair, isRow: true, fillsWidth: true)
            }
        case .allMixesAsRows:
            inputMixes.enumerated().map { index, mix in
                OverviewColumn(title: mixName(index), rackChain: Self.mixChainKey(mix.id), isRow: true, fillsWidth: true)
            }
        case let .channelStrip(pair, chain, title):
            [OverviewColumn(title: title, rackPair: chain == nil ? pair : nil, rackChain: chain,
                            isRow: true, fillsWidth: true)]
        }
        // Built-in views are plugin views: they show them (at the top, unless they are shown
        // somewhere already; the other panels stay as they are).
        var layout = OverviewLayout.current
        if layout.place(of: .plugins) == .hidden {
            layout.setPlace(.top, of: .plugins)
        }
        return SavedOverviewView(name: preset.name, columns: columns, layout: layout)
    }

    /// The natural size of an effect's graphics in the overview (its aspect counts); nil: only
    /// its name line.
    package func overviewGraphicsSize(_ slot: EffectSlot) -> CGSize? {
        if case .eq = slot.kind {
            return CGSize(width: 300, height: 100)
        }
        #if AUDIO_UNITS
            if case .audioUnit = slot.kind, !viewState.reduceGraphics, audioUnit(slot.id) != nil {
                if let size = effectState.auInterfaceSizes[slot.id] {
                    return size
                }
                return CGSize(width: 400, height: 300)
            }
        #endif
        #if CLAP
            // Its size is known once it is shown: a usual one.
            if case .clap = slot.kind, !viewState.reduceGraphics, clapNode(slot.id)?.hasGUI == true {
                return CGSize(width: 400, height: 300)
            }
        #endif
        #if JSFX && !MINIMAL
            if case .jsfx = slot.kind, jsfxInfo(slot.id)?.hasGraphics == true, let size = ui?.graphicsSize(slot.id),
               size.width > 0, size.height > 0
            {
                return size
            }
        #endif
        return nil
    }

    /// Whether an effect's graphics are higher than wide.
    package func overviewIsTall(_ slot: EffectSlot) -> Bool {
        guard let size = overviewGraphicsSize(slot) else { return false }
        return size.height > size.width
    }

    /// A column's effects in groups: tall ones (higher than wide) that follow each other side by
    /// side, left to right in the chain's order (with `grouping`), the others alone. The order
    /// never changes – only where they stand.
    package func overviewGroups<Entry>(_ entries: [Entry], slot: (Entry) -> EffectSlot, grouping: Bool) -> [[Entry]] {
        var groups: [[Entry]] = []
        var lastTall = false
        for entry in entries {
            let tall = grouping && overviewIsTall(slot(entry))
            if tall, lastTall, !groups.isEmpty {
                groups[groups.count - 1].append(entry)
            } else {
                groups.append([entry])
            }
            lastTall = tall
        }
        return groups
    }

    /// The width at which a column's (or row's) effects fill the height they have (`height`: the
    /// space for its effects, up to the mixer): nil when that can't be worked out, its graphics
    /// would get too small, or it would be wider than `maxWidth`.
    package func overviewFitWidth(_ slots: [EffectSlot], row: Bool, rack: Bool, height: CGFloat, maxWidth: CGFloat,
                          groupsTall: Bool = false) -> Double?
    {
        let sizes = slots.map(overviewGraphicsSize)
        guard sizes.contains(where: { $0 != nil }), height > 100 else { return nil }
        // Around each effect: its name line, padding; in a rack its header too.
        let chrome: CGFloat = rack ? 66 : 50
        let inset: CGFloat = rack ? 48 : 24
        let minGraphics: CGFloat = 200
        let width: CGFloat
        if row {
            // Side by side: each as wide as its graphics are at the row's height.
            let graphicsHeight = max(height - 70, 60)
            let widths = sizes.map { size in size.map { graphicsHeight * $0.width / $0.height + inset } ?? CGFloat(OverviewColumn.minWidth) }
            guard graphicsHeight >= 80 else { return nil }
            width = widths.reduce(0, +) + 8 * CGFloat(max(widths.count - 1, 0)) + 12
        } else {
            // One below the other (tall ones side by side, sharing the width): the width at which
            // their heights add up to the column's.
            let groups = overviewGroups(slots, slot: { $0 }, grouping: groupsTall && !rack)
            let fixed = CGFloat(groups.count) * (chrome + 8)
            let perWidth = groups.reduce(CGFloat(0)) { sum, group in
                let ratios = group.compactMap(overviewGraphicsSize).map { $0.height / $0.width }
                return sum + (ratios.max() ?? 0) / CGFloat(group.count)
            }
            guard perWidth > 0, height > fixed else { return nil }
            let graphics = (height - fixed) / perWidth
            guard graphics >= minGraphics else { return nil }
            width = graphics + inset + 12
        }
        guard width <= maxWidth else { return nil }
        return max(Double(width), OverviewColumn.minWidth)
    }

    /// The overview's view now, for a scene.
    package func currentOverviewData() -> Data? {
        try? JSONEncoder().encode(SavedOverviewView(name: "", columns: overviewColumns, layout: .current))
    }

    /// A scene's overview view, shown.
    package func loadOverviewData(_ data: Data) {
        if let view = try? JSONDecoder().decode(SavedOverviewView.self, from: data) {
            loadOverviewView(view)
        }
    }

    /// A column or row one place further (negative: back).
    package func moveOverviewColumn(_ id: UUID, by offset: Int) {
        guard let index = overviewColumns.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard overviewColumns.indices.contains(target) else { return }
        overviewColumns.swapAt(index, target)
    }

    /// A column or row put before another.
    package func moveOverviewColumn(_ id: UUID, before other: UUID) {
        guard id != other, let index = overviewColumns.firstIndex(where: { $0.id == id }) else { return }
        let column = overviewColumns.remove(at: index)
        let target = overviewColumns.firstIndex { $0.id == other } ?? overviewColumns.count
        overviewColumns.insert(column, at: target)
    }

    package func deleteOverviewView(_ id: UUID) {
        overviewViews.removeAll { $0.id == id }
    }

    /// The overview's columns, kept.
    package static func loadOverviewColumns() -> [OverviewColumn] {
        guard let data = Stored.defaults.data(forKey: Keys.overviewColumns),
              let columns = try? JSONDecoder().decode([OverviewColumn].self, from: data)
        else {
            return [OverviewColumn(title: String(localized: "Plugins"))]
        }
        return columns
    }

    package func saveOverviewColumns() {
        if let data = try? JSONEncoder().encode(overviewColumns) {
            defaults.set(data, forKey: Keys.overviewColumns)
        }
    }

    /// Docks an effect into a column (before `before`, nil: at the end); it leaves the column it
    /// was in.
    package func dock(_ slotID: UUID, in columnID: UUID, before: UUID? = nil) {
        guard before != slotID else { return }
        var columns = overviewColumns
        for index in columns.indices {
            columns[index].slots.removeAll { $0 == slotID }
        }
        guard let index = columns.firstIndex(where: { $0.id == columnID }) else { return }
        let at = before.flatMap { b in columns[index].slots.firstIndex(of: b) } ?? columns[index].slots.count
        columns[index].slots.insert(slotID, at: at)
        overviewColumns = columns
        // Its interface comes along (shown in the column now).
        claimInterfaces(of: [slotID], place: "overview-\(columnID.uuidString)")
    }

    /// Shows the effects' own interfaces (Audio Units) at `place`, taken from where they were.
    package func claimInterfaces(of slotIDs: [UUID], place: String) {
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
    package func claimRackInterfaces(_ column: OverviewColumn) {
        let pair = column.rackChain.flatMap { chainIndex(ofSourceChain: $0) } ?? column.rackPair
        guard let pair else { return }
        claimInterfaces(of: chain(for: pair).map(\.id),
                        place: "overview-\(column.id.uuidString)")
    }

    package func undock(_ slotID: UUID) {
        overviewColumns = overviewColumns.map { column in
            var column = column
            column.slots.removeAll { $0 == slotID }
            return column
        }
    }

    /// Every effect of every chain there is now, with the chain it is in (for the dock menu).
    package var dockableEffects: [(pair: Int, slot: EffectSlot)] {
        editorPairs.flatMap { pair in chain(for: pair).map { (pair: pair, slot: $0) } }
    }
}

extension RouterModel {
    /// A chain's single view, made with its chain as a column the first time.
    package func ensureSingleView(_ key: String) {
        let pair = Self.rackPair(key: key)
        let chain = Self.rackSourceChain(key: key)
        // One stored before that shows no rack (or another chain's) and no effects: empty though
        // its chain has effects – it shows its own chain's rack again.
        if var view = singleViews[key] {
            if view.slots.isEmpty, view.rackPair != (chain == nil ? pair : nil) || view.rackChain != chain {
                view.rackPair = chain == nil ? pair : nil
                view.rackChain = chain
                singleViews[key] = view
            }
            return
        }
        let title = chain.flatMap { chainIndex(ofSourceChain: $0) }.map(pairLabel) ?? pair.map(pairLabel) ?? ""
        singleViews[key] = OverviewColumn(title: title, rackPair: chain == nil ? pair : nil, rackChain: chain, fillsWidth: true)
    }
}
