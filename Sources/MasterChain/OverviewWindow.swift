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
    /// In a row: the effects' own widths (by slot ID; missing: a share of the row's width).
    var itemWidths: [String: Double]?

    /// As wide as the overview (dragging its edge gives it a width of its own again).
    var fillsWidth: Bool?
    /// In a column: plugins whose interface is higher than wide, one after the other, side by
    /// side (missing: yes).
    var tallSideBySide: Bool?

    var groupsTall: Bool { tallSideBySide ?? true }

    var horizontal: Bool { isRow == true }
    var usualWidth: Double { horizontal ? Self.defaultRowWidth : Self.defaultWidth }
    static let defaultRowWidth: Double = 720

    static let defaultWidth: Double = 320
    /// What a column or row is dragged as (by its icon).
    static let dragPrefix = "masterchain-overview-column:"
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
    case allMixes, allMixesAndStereoMix, allOutputs, allOutputsAsRows, allMixesAsRows
    /// One chain (an output pair's, or a source's or mix's by key) as a full-width row.
    case channelStrip(pair: Int?, chain: String?, title: String)

    var name: String {
        switch self {
        case .allMixes: return String(localized: "All Mixes")
        case .allMixesAndStereoMix: return String(localized: "All Mixes + Stereo Mix")
        case .allOutputs: return String(localized: "All Outputs")
        case .allOutputsAsRows: return String(localized: "All Outputs as Rows")
        case .allMixesAsRows: return String(localized: "All Mixes as Rows")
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
        case .allMixesAndStereoMix:
            // The stereo mix's chain first, then every mix's.
            columns = [OverviewColumn(title: String(localized: "Stereo mix"), rackChain: Self.mixChainKey(stereoMix.id))]
                + inputMixes.enumerated().map { index, mix in
                    OverviewColumn(title: mixName(index), rackChain: Self.mixChainKey(mix.id))
                }
        case .allOutputs:
            columns = chainPairs.map { pair in
                OverviewColumn(title: String(localized: "Outputs \(pairLabel(pair))"), rackPair: pair)
            }
        case .allOutputsAsRows:
            // One below the other, each across the whole width, its effects side by side.
            columns = chainPairs.map { pair in
                OverviewColumn(title: String(localized: "Outputs \(pairLabel(pair))"), rackPair: pair, isRow: true, fillsWidth: true)
            }
        case .allMixesAsRows:
            columns = [OverviewColumn(title: String(localized: "Stereo mix"), rackChain: Self.mixChainKey(stereoMix.id), isRow: true, fillsWidth: true)]
                + inputMixes.enumerated().map { index, mix in
                    OverviewColumn(title: mixName(index), rackChain: Self.mixChainKey(mix.id), isRow: true, fillsWidth: true)
                }
        case .channelStrip(let pair, let chain, let title):
            columns = [OverviewColumn(title: title, rackPair: chain == nil ? pair : nil, rackChain: chain,
                                      isRow: true, fillsWidth: true)]
        }
        return SavedOverviewView(name: preset.name, columns: columns,
                                 showsMixer: defaults.object(forKey: "overviewShowsMixer") as? Bool ?? true,
                                 mixerHeight: defaults.object(forKey: "overviewMixerHeight") as? Double ?? 380)
    }

    /// The natural size of an effect's graphics in the overview (its aspect counts); nil: only
    /// its name line.
    func overviewGraphicsSize(_ slot: EffectSlot) -> CGSize? {
        if case .eq = slot.kind { return CGSize(width: 300, height: 100) }
        #if AUDIO_UNITS
        if case .audioUnit = slot.kind, !reduceGraphics, audioUnit(slot.id) != nil {
            return auInterfaceSizes[slot.id] ?? CGSize(width: 400, height: 300)
        }
        #endif
        #if CLAP
        // Its size is known once it is shown: a usual one.
        if case .clap = slot.kind, !reduceGraphics, clapNode(slot.id)?.hasGUI == true {
            return CGSize(width: 400, height: 300)
        }
        #endif
        #if JSFX_GRAPHICS
        if case .jsfx = slot.kind, jsfxInfo(slot.id)?.hasGraphics == true, let renderer = graphicsRenderer(slot.id),
           renderer.size.width > 0, renderer.size.height > 0 {
            return renderer.size
        }
        #endif
        return nil
    }

    /// Whether an effect's graphics are higher than wide.
    func overviewIsTall(_ slot: EffectSlot) -> Bool {
        guard let size = overviewGraphicsSize(slot) else { return false }
        return size.height > size.width
    }

    /// A column's effects in groups: tall ones that follow each other side by side (with
    /// `grouping`), the others alone.
    func overviewGroups<Entry>(_ entries: [Entry], slot: (Entry) -> EffectSlot, grouping: Bool) -> [[Entry]] {
        var groups: [[Entry]] = []
        var lastTall = false
        for entry in entries {
            let tall = grouping && overviewIsTall(slot(entry))
            if tall, lastTall, !groups.isEmpty { groups[groups.count - 1].append(entry) } else { groups.append([entry]) }
            lastTall = tall
        }
        return groups
    }

    /// The width at which a column's (or row's) effects fill the height they have (`height`: the
    /// space for its effects, up to the mixer): nil when that can't be worked out, its graphics
    /// would get too small, or it would be wider than `maxWidth`.
    func overviewFitWidth(_ slots: [EffectSlot], row: Bool, rack: Bool, height: CGFloat, maxWidth: CGFloat,
                          groupsTall: Bool = false) -> Double? {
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
    func currentOverviewData() -> Data? {
        try? JSONEncoder().encode(SavedOverviewView(name: "", columns: overviewColumns,
                                                     showsMixer: defaults.object(forKey: "overviewShowsMixer") as? Bool ?? true,
                                                     mixerHeight: defaults.object(forKey: "overviewMixerHeight") as? Double ?? 380))
    }

    /// A scene's overview view, shown.
    func loadOverviewData(_ data: Data) {
        if let view = try? JSONDecoder().decode(SavedOverviewView.self, from: data) { loadOverviewView(view) }
    }

    /// A column or row one place further (negative: back).
    func moveOverviewColumn(_ id: UUID, by offset: Int) {
        guard let index = overviewColumns.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard overviewColumns.indices.contains(target) else { return }
        overviewColumns.swapAt(index, target)
    }

    /// A column or row put before another.
    func moveOverviewColumn(_ id: UUID, before other: UUID) {
        guard id != other, let index = overviewColumns.firstIndex(where: { $0.id == id }) else { return }
        let column = overviewColumns.remove(at: index)
        let target = overviewColumns.firstIndex { $0.id == other } ?? overviewColumns.count
        overviewColumns.insert(column, at: target)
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
    /// Dragging with the middle mouse button scrolls the column or row under it.
    private var panMonitor: Any?
    private var pan: MiddleButtonPan?
    /// Live resizing: the content keeps its size until the mouse is let go.
    private let liveResize = OverviewLiveResize()

    func windowWillStartLiveResize(_ notification: Notification) {
        liveResize.active = true
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        liveResize.active = false
    }
    /// Shown as an overlay (over every window, in every space, like Spotlight); hidden again with
    /// the shortcut, Esc, or when MasterChain loses focus.
    private(set) var isOverlay = false
    private var previousApp: NSRunningApplication?
    /// The window was open as a normal window before: it stays, as such, when the overlay goes.
    private var staysAfterOverlay = false
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    var isShown: Bool { window?.isVisible == true }

    /// The overlay: shown (on the screen with the mouse, above everything), or hidden again.
    func toggleOverlay(model: RouterModel) {
        if isOverlay, window?.isVisible == true, NSApp.isActive {
            hideOverlay()
            return
        }
        staysAfterOverlay = !isOverlay && window?.isVisible == true
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        show(model: model, overlay: true)
    }

    /// Another of MasterChain's windows is opened from the overlay: the overlay goes (it would
    /// cover it), MasterChain stays in front.
    func endOverlay() {
        guard isOverlay else { return }
        previousApp = nil
        hideOverlay()
    }

    private func hideOverlay() {
        guard isOverlay else { return }
        isOverlay = false
        hideBackdrop()
        if !staysAfterOverlay, let window {
            // Fades out, then goes.
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                window.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    guard !self.isOverlay else { return }
                    window.orderOut(nil)
                    window.alphaValue = 1
                    self.restoreNormalWindow()
                }
            })
            if let model { model.setMixerVisible(model.mixerWindow.isVisible) }
        } else {
            restoreNormalWindow()
        }
        previousApp?.activate()
        previousApp = nil
    }

    private func restoreNormalWindow() {
        guard let window else { return }
        window.level = .normal
        window.collectionBehavior = []
        setOverlayLook(false)
    }

    /// The overlay's look: no title bar (only the content, on glass, with rounded corners and a
    /// shadow), moved by its background; back: a normal window.
    private func setOverlayLook(_ overlay: Bool) {
        guard let window else { return }
        window.titleVisibility = overlay ? .hidden : .visible
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = overlay
        }
        if overlay {
            window.styleMask.insert(.fullSizeContentView)
            WindowGlass.install(in: window, tint: nil)
        } else {
            window.styleMask.remove(.fullSizeContentView)
            if model?.glassWindows != true {
                WindowGlass.remove(from: window)
                window.backgroundColor = .windowBackgroundColor
                window.titlebarAppearsTransparent = false
            }
        }
        // Moved by the grip at the top left or ⌘-drag – not by its background: that took the
        // drags of the mixer's bar and the columns' edges.
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        if let layer = window.contentView?.layer ?? { window.contentView?.wantsLayer = true; return window.contentView?.layer }() {
            layer.cornerRadius = overlay ? 16 : 0
            layer.masksToBounds = overlay
        }
        window.invalidateShadow()
    }

    // --- The dimmed screen behind the overlay (a click on it hides the overlay) ---------------

    private var backdrop: OverlayBackdrop?

    private func showBackdrop(on screen: NSScreen) {
        let backdrop = self.backdrop ?? OverlayBackdrop { [weak self] in self?.hideOverlay() }
        self.backdrop = backdrop
        backdrop.setFrame(screen.frame, display: false)
        backdrop.alphaValue = 0
        backdrop.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            backdrop.animator().alphaValue = 1
        }
    }

    private func hideBackdrop() {
        guard let backdrop else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            backdrop.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if !self.isOverlay { backdrop.orderOut(nil) }
            }
        })
    }

    func show(model: RouterModel) {
        show(model: model, overlay: false)
    }

    private func show(model: RouterModel, overlay: Bool) {
        self.model = model
        if panMonitor == nil {
            panMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] event in
                // Only whether it was used crosses into the main actor (NSEvent isn't Sendable).
                nonisolated(unsafe) let event = event
                let used = MainActor.assumeIsolated { self?.handlePan(event) ?? false }
                return used ? nil : event
            }
        }
        // Its mixer half needs the mixer's meters running.
        model.setMixerVisible(true)
        if window == nil {
            let hosting = NSHostingController(rootView: OverviewView().environmentObject(model).environmentObject(liveResize))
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
            CommandDragMovesWindow.install(on: window)
            self.window = window
        }
        if keyMonitor == nil {
            // Esc closes the overlay (not the normal window).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                nonisolated(unsafe) let event = event
                let used = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.isOverlay, event.window === self.window, event.keyCode == 53 else { return false }
                    self.hideOverlay()
                    return true
                }
                return used ? nil : event
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Another application came to the front: the overlay goes, as Spotlight does.
                    guard let self, self.isOverlay else { return }
                    self.previousApp = nil
                    self.hideOverlay()
                }
            }
        }
        isOverlay = overlay
        if let window {
            if overlay {
                // A normal level (in front because MasterChain comes to the front): plugins' own
                // pop-up menus and dialogs (separate windows, e.g. JUCE's) must come above it –
                // at a raised level they opened behind it and held on to the mouse.
                window.level = .normal
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                setOverlayLook(true)
                // On the screen with the mouse, in its middle, over the dimmed screen; fading in.
                let mouse = NSEvent.mouseLocation
                if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
                    showBackdrop(on: screen)
                    if !window.isVisible { window.alphaValue = 0 }
                    let visible = screen.visibleFrame
                    var frame = window.frame
                    frame.size.width = min(frame.width, visible.width)
                    frame.size.height = min(frame.height, visible.height)
                    frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
                    window.setFrame(frame, display: true)
                }
            } else {
                restoreNormalWindow()
                DockIcon.set(true, for: "overview")
            }
            Self.fitOnScreen(window)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if overlay, let window {
            if let backdrop { window.order(.above, relativeTo: backdrop.windowNumber) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                window.animator().alphaValue = 1
            }
        }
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

    /// The middle mouse button in this window: pressed, the scroll views under it are taken; moved,
    /// they follow the mouse (as if the content were dragged); released, done.
    private func handlePan(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, event.buttonNumber == 2 else { return false }
        switch event.type {
        case .otherMouseDown:
            guard let start = MiddleButtonPan(window: window, at: event.locationInWindow) else { return false }
            pan = start
            NSCursor.closedHand.push()
            return true
        case .otherMouseDragged:
            guard pan != nil else { return false }
            pan?.drag(to: event.locationInWindow)
            return true
        default:
            guard pan != nil else { return false }
            pan = nil
            NSCursor.pop()
            return true
        }
    }

    func windowWillClose(_ notification: Notification) {
        if isOverlay {
            isOverlay = false
            hideBackdrop()
            restoreNormalWindow()
            previousApp = nil
        }
        if pan != nil {
            pan = nil
            NSCursor.pop()
        }
        if let model { model.setMixerVisible(model.mixerWindow.isVisible) }
        DockIcon.set(false, for: "overview")
    }
}

/// Scrolling by dragging with the middle mouse button: the innermost scroll view under the mouse
/// that can scroll vertically takes the vertical movement, the one that can scroll horizontally
/// the horizontal one (a column's list inside the row of columns, a row's effects, a rack).
@MainActor
struct MiddleButtonPan {
    private var last: NSPoint
    private let vertical: NSScrollView?
    private let horizontal: NSScrollView?

    init?(window: NSWindow, at point: NSPoint) {
        guard let content = window.contentView, var view = content.hitTest(point) else { return nil }
        var vertical: NSScrollView?
        var horizontal: NSScrollView?
        while true {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let visible = scroll.contentView.bounds.size
                if vertical == nil, document.frame.height > visible.height + 1 { vertical = scroll }
                if horizontal == nil, document.frame.width > visible.width + 1 { horizontal = scroll }
            }
            guard let parent = view.superview else { break }
            view = parent
        }
        guard vertical != nil || horizontal != nil else { return nil }
        self.last = point
        self.vertical = vertical
        self.horizontal = horizontal
    }

    mutating func drag(to point: NSPoint) {
        let (dx, dy) = (point.x - last.x, point.y - last.y)
        last = point
        if let scroll = horizontal { Self.move(scroll, dx: -dx, dy: 0) }
        if let scroll = vertical { Self.move(scroll, dx: 0, dy: dy) }
    }

    /// Moves what the scroll view shows by (dx, dy) in window terms (y up), within its content.
    private static func move(_ scroll: NSScrollView, dx: CGFloat, dy: CGFloat) {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        origin.x += dx
        origin.y += clip.isFlipped ? dy : -dy
        origin.x = min(max(origin.x, 0), max(document.frame.width - clip.bounds.width, 0))
        origin.y = min(max(origin.y, 0), max(document.frame.height - clip.bounds.height, 0))
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}

struct OverviewView: View {
    @EnvironmentObject private var model: RouterModel
    /// The mixer's height (dragged at the bar above it), kept.
    @AppStorage("overviewMixerHeight") private var mixerHeight: Double = 380
    /// The mixer half (hidden: the columns and rows reach the window's bottom).
    @AppStorage("overviewShowsMixer") private var showsMixer = true
    @State private var dragStart: Double?
    /// The mixer's height while its bar is dragged (applied when the mouse is let go).
    @State private var dragHeight: Double?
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
                .onChange(of: geo.size) { _, new in if !liveResize.active { laidOut = new } }
                .onChange(of: liveResize.active) { _, active in if !active { laidOut = geo.size } }
        }
        .frame(minWidth: 700, minHeight: 520)
    }

    private func content(size: CGSize) -> some View {
        // The mixer: at least a fifth of the overview (and what its strips need at the least).
        let smallest = max(Double(size.height) * 0.2, 260)
        let limit = max(Double(size.height) - 160, smallest)
        let height = min(max(mixerHeight, smallest), limit)
        return Group {
            VStack(spacing: 0) {
                // The columns take what the mixer leaves (they scroll); never push it out.
                OverviewColumns()
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .clipped()
                if showsMixer {
                ResizeBar(axis: .vertical, help: Text("Drag to change the mixer's height; double-click for its usual height")) { translation in
                    let start = dragStart ?? height
                    dragStart = start
                    dragHeight = min(max(start - translation, smallest), limit)
                } onEnd: {
                    if let dragHeight { mixerHeight = dragHeight }
                    dragHeight = nil
                    dragStart = nil
                } onReset: {
                    mixerHeight = 380
                }
                InputMixerView(embedded: true)
                    .frame(height: height)
                    .clipped()
                    .layoutPriority(1)
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottom) {
                if let dragHeight {
                    ResizeGuide(axis: .vertical, size: dragHeight, total: Double(size.height))
                        .offset(y: -CGFloat(dragHeight) - 4)
                }
            }
        }
    }
}

/// The screen dimmed behind the overview overlay; a click on it hides the overlay.
private final class OverlayBackdrop: NSWindow {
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

    override var canBecomeKey: Bool { false }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

/// An effect in a row: as high as the row, its width dragged at its right edge (applied when the
/// mouse is let go, a guide meanwhile; double-click: back to a share of the row).
private struct RowItem<Content: View>: View {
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
                    if let dragWidth { onWidth(dragWidth) }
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
private struct ResizeGuide: View {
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
                // Moves the window (the overlay has no title bar).
                WindowDragGrip()
                    .frame(width: 18, height: 18)
                    .help("Drag to move the window (⌘-drag anywhere works too)")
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
                OverviewWindowsMenu()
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

/// MasterChain's other windows, from the overview (the overlay goes first, it would cover them).
private struct OverviewWindowsMenu: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Menu {
            Button("Effects window") { open { model.showEffectsEditor() } }
            Button("Input mixer") { open { model.showMixer() } }
            Divider()
            Button("Routing matrix") { open { model.showRoutingMatrix() } }
            Button("Audio graph") { open { model.showGraph() } }
            Button("Rules for applications") { open { model.showRules() } }
            Divider()
            Button("Settings…") { open { model.showSettings() } }
        } label: {
            Label("Windows", systemImage: "macwindow.on.rectangle")
        }
        .fixedSize()
        .help("Open the effects window, the rack, the mixer, the routing matrix, the audio graph, the rules or the settings")
    }

    private func open(_ show: @escaping () -> Void) {
        model.overviewWindow.endOverlay()
        // After the overlay has gone (so the window comes in front of everything).
        DispatchQueue.main.async { show() }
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
            Button(OverviewPreset.allMixesAndStereoMix.name) { model.loadOverviewView(model.overviewPreset(.allMixesAndStereoMix)) }
            Button(OverviewPreset.allOutputs.name) { model.loadOverviewView(model.overviewPreset(.allOutputs)) }
                .disabled(model.chainPairs.isEmpty)
            Button(OverviewPreset.allOutputsAsRows.name) { model.loadOverviewView(model.overviewPreset(.allOutputsAsRows)) }
                .disabled(model.chainPairs.isEmpty)
            Button(OverviewPreset.allMixesAsRows.name) { model.loadOverviewView(model.overviewPreset(.allMixesAsRows)) }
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
                Divider()
                Button(String(localized: "Stereo mix")) {
                    let title = String(localized: "Stereo mix")
                    model.loadOverviewView(model.overviewPreset(.channelStrip(pair: nil, chain: RouterModel.mixChainKey(model.stereoMix.id), title: title)))
                }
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

/// One column: its title (renamed in place), a menu to add effects, the effects with their
/// graphics, one below the other (scrolling).
struct OverviewColumnView: View {
    @EnvironmentObject private var model: RouterModel
    let column: OverviewColumn
    /// A single view in a window of its own (its key: the chain's), not a column of the overview.
    var standalone: String? = nil

    /// Its settings as kept (in the overview's columns, or as the single view).
    private var stored: OverviewColumn? {
        if let standalone { return model.singleViews[standalone] }
        return model.overviewColumns.first { $0.id == column.id }
    }
    @Environment(\.overviewAvailableWidth) private var availableWidth
    @Environment(\.overviewAvailableHeight) private var availableHeight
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
                    // Dragged onto another column or row: put before it.
                    .draggable(standalone == nil ? OverviewColumn.dragPrefix + column.id.uuidString : "")
                    .help(column.horizontal ? Text("A row: its effects side by side – drag to put it elsewhere") : Text("A column: its effects one below the other – drag to put it elsewhere"))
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
                        Button("Stereo mix") { chooseRack(wasEmpty: isEmpty) { $0.rackChain = RouterModel.mixChainKey(model.stereoMix.id); $0.rackPair = nil } }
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
                        if column.fillsWidth == true { Label("Full width", systemImage: "checkmark") } else { Text("Full width") }
                    }
                    if !column.horizontal, !column.showsRack {
                        Button {
                            update { $0.tallSideBySide = !$0.groupsTall }
                        } label: {
                            if column.groupsTall { Label("Tall plugins side by side", systemImage: "checkmark") } else { Text("Tall plugins side by side") }
                        }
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
                    // Nothing reaches out of the column (a plugin's interface or graphics).
                    .clipped()
            } else if column.horizontal {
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
                            if slots.isEmpty { emptyHint }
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
                    if slots.isEmpty { emptyHint }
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
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
            targeted ? Color.accentColor : rackIndex.map { model.pairColorValue($0).opacity(0.8) } ?? Color.secondary.opacity(0.25),
            lineWidth: rackIndex == nil ? 1 : 1.5))
        // A drop on the column (not on an effect): at the end.
        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) } isTargeted: { targeted = $0 }
        // While its edge is dragged: where it will be (applied when the mouse is let go – laying
        // the plugins out anew at every step is too slow).
        .overlay(alignment: .leading) {
            if let dragWidth {
                ResizeGuide(axis: .horizontal, size: dragWidth, total: Double(availableWidth))
                    .offset(x: CGFloat(dragWidth) - 1)
            }
        }
        // Its right edge changes its width (in the overview).
        .overlay(alignment: .trailing) {
            if standalone == nil {
            ResizeBar(axis: .horizontal, help: column.horizontal ? Text("Drag to change the row's width; double-click to fit its effects") : Text("Drag to change the column's width; double-click to fit its effects")) { translation in
                let start = dragStart ?? shownWidth
                dragStart = start
                dragWidth = max(start + translation, OverviewColumn.minWidth)
            } onEnd: {
                if let dragWidth { update { $0.width = dragWidth; $0.fillsWidth = nil } }
                dragWidth = nil
                dragStart = nil
            } onReset: {
                update { $0.width = nil; $0.fillsWidth = nil }
                fitWidth()
            }
            .offset(x: 6)
            }
        }
        .padding(.trailing, standalone == nil ? 8 : 0)
    }

    /// Its width: its own, the overview's whole width, or – none of its own – an even share of
    /// what the columns and rows with their own widths leave.
    private var shownWidth: Double {
        guard availableWidth > 0 else { return column.width ?? column.usualWidth }
        if column.fillsWidth == true || standalone != nil {
            return max(Double(availableWidth) - 8, OverviewColumn.minWidth)
        }
        if let width = column.width { return width }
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
        let width = model.overviewFitWidth(slots, row: current.horizontal, rack: current.showsRack && !current.horizontal,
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
                        fillsHeight: Bool = false) -> some View {
        OverviewPlugin(pair: entry.pair, slot: entry.slot, place: "overview-\(column.id.uuidString)",
                       showsGainStaging: column.gainStaging?.contains(entry.slot.id) == true,
                       maxGraphicsHeight: maxGraphicsHeight, docked: !column.showsRack, fillsHeight: fillsHeight) { on in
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
        if let column = stored { model.claimRackInterfaces(column) }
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
    /// In a row: as high as the row (its box too).
    var fillsHeight = false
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
        return model.rackInterfaceMode(slot.id, place: place)
            ?? (model.audioUnitInterfaceOwner(slot.id).map { $0 == place } ?? true ? .interface : .controls)
        #else
        return .interface
        #endif
    }

    /// Interface, controls or both – for effects with an interface of their own (Audio Units).
    @ViewBuilder
    private var interfaceModeMenu: some View {
        #if AUDIO_UNITS
        if case .audioUnit = slot.kind, model.audioUnit(slot.id) != nil {
            Menu {
                ForEach(RackInterfaceMode.allCases, id: \.self) { mode in
                    Button {
                        model.setRackInterfaceMode(mode, for: slot.id, place: place)
                        if mode.showsInterface {
                            model.claimAudioUnitInterface(slot.id, place: place)
                        } else {
                            model.releaseAudioUnitInterface(slot.id, place: place)
                        }
                    } label: {
                        if interfaceMode == mode { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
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
        #endif
    }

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
                // Its interface, its controls, or both (one below the other) – as chosen here.
                VStack(alignment: .leading, spacing: 6) {
                    if interfaceMode.showsInterface {
                        AUInterfacePanel(unit: unit, slotID: slot.id, place: place, maxHeight: maxGraphicsHeight)
                            .id(ObjectIdentifier(unit))
                    }
                    if interfaceMode != .interface {
                        ScrollView(.vertical) {
                            AUParameterList(unit: unit)
                                .font(.caption)
                        }
                        .frame(maxHeight: interfaceMode == .controls ? maxGraphicsHeight : 300)
                    }
                }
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

/// The height the columns and rows have (up to the mixer, or the window's bottom).
private struct OverviewAvailableHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var overviewAvailableWidth: CGFloat {
        get { self[OverviewAvailableWidthKey.self] }
        set { self[OverviewAvailableWidthKey.self] = newValue }
    }

    var overviewAvailableHeight: CGFloat {
        get { self[OverviewAvailableHeightKey.self] }
        set { self[OverviewAvailableHeightKey.self] = newValue }
    }
}

/// A grip that moves its window when dragged.
private struct WindowDragGrip: NSViewRepresentable {
    final class GripView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func draw(_ dirtyRect: NSRect) {
            let image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
            NSColor.secondaryLabelColor.set()
            image?.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))?.draw(in: bounds.insetBy(dx: 2, dy: 4))
        }
    }

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ view: GripView, context: Context) {}
}

/// A chain in a window of its own – a single view, as a column (its effects one below the other)
/// or a row (side by side), with everything a column of the overview has. Takes the place of the
/// former rack windows.
struct SingleChainView: View {
    @EnvironmentObject private var model: RouterModel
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

extension RouterModel {
    /// A chain's single view, made with its chain as a column the first time.
    func ensureSingleView(_ key: String) {
        guard singleViews[key] == nil else { return }
        let pair = Self.rackPair(key: key)
        let chain = Self.rackSourceChain(key: key)
        let title = chain.flatMap { chainIndex(ofSourceChain: $0) }.map(pairLabel) ?? pair.map(pairLabel) ?? ""
        singleViews[key] = OverviewColumn(title: title, rackPair: chain == nil ? pair : nil, rackChain: chain, fillsWidth: true)
    }
}
