import Combine
import AppKit
import MasterChainCore
import SwiftUI

/// A rack window: all chains side by side, the chain of one pair, or the chain of one mixer
/// source (its strip).
@MainActor
final class RackWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void
    private var placement: RackPlacement = .normal
    private var glassObserver: AnyCancellable?
    private weak var model: RouterModel?
    /// The pair whose chain it shows (nil: all chains, or a mixer source's).
    private let pair: Int?
    /// The mixer source's chain it shows, by its key (its index changes with the mixes).
    private let sourceChain: String?
    private var rackKey: String {
        sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
    }
    /// While the window is resized by hand: its content size and the plugins' zooms when the
    /// resize began (the zooms scale with the window).
    private var resizeStart: (size: NSSize, zooms: [UUID: Double], fitScale: Double)?
    /// A height or width the content asked for during a resize by hand (applied after it).
    private var pendingHeight: CGFloat?
    private var pendingWidth: CGFloat?
    /// The height the content needs, as last reported.
    private var contentHeight: CGFloat = 0

    /// `pair == nil` and `sourceChain == nil`: all pairs side by side.
    init(model: RouterModel, pair: Int?, sourceChain: String? = nil, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.model = model
        self.pair = pair
        self.sourceChain = sourceChain
        // The chain as a single view (a column or a row – it took the place of the rack).
        let key = sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
        model.ensureSingleView(key)
        let hosting = NSHostingController(rootView: SingleChainView(key: key).environmentObject(model))
        hosting.sizingOptions = []
        window = NSWindow(contentViewController: hosting)
        super.init()
        updateTitle()
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        let columns = pair == nil && sourceChain == nil ? max(1, min(model.pairCount, 3)) : 1
        window.setContentSize(NSSize(width: CGFloat(columns) * 372 + 24, height: 640))
        window.center()
        // Remember size and position between launches, per rack.
        window.setFrameAutosaveName("MasterChainRack-" + rackKey)

        // Controls in the title bar, like the FX windows: all controls / compact, gain staging,
        // effects window, placement.
        let bar = NSHostingView(rootView: RackTitleBarAccessory(pair: pair, sourceChain: sourceChain).environmentObject(model))
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)

        // Glass background and minimal title bar on request (racks have no pair tint of their
        // own; their columns do).
        // Applied after the setting is stored, hence async.
        glassObserver = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    PairWindowTint.apply(nil, to: self.window, style: .titleBarOnly)
                    // A source's name, or the mixes its own chain is in, may have changed.
                    if self.sourceChain != nil { self.updateTitle() }
                }
            }
        }
        PairWindowTint.apply(nil, to: window, style: .titleBarOnly)
    }

    /// When the width the widest plugins need changes, the window takes that width (at least
    /// its minimum, at most the screen); otherwise the width is yours. Keeps the left edge.
    private func fitWidth(to contentWidth: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, contentWidth > 0 else { return }
                // Not while the window is resized by hand (that size wins; it scales the plugins).
                if self.window.inLiveResize {
                    self.pendingWidth = contentWidth
                    return
                }
                var frame = self.window.frame
                let wanted = self.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(contentWidth, 300),
                                                                          height: frame.height)).width
                let width = min(wanted, self.window.screen?.visibleFrame.width ?? wanted)
                guard abs(width - frame.width) >= 1 else { return }
                frame.size.width = width
                self.window.setFrame(frame, display: true)
            }
        }
    }

    /// The window gets smaller when its content needs less height (e.g. when a plugin's size in
    /// the rack changes), keeping its top edge; it never grows by itself (higher content
    /// scrolls). Deferred: never resize during layout.
    private func fitHeight(to contentHeight: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, contentHeight > 0 else { return }
                self.contentHeight = contentHeight
                if self.window.inLiveResize {
                    self.pendingHeight = contentHeight
                    return
                }
                var frame = self.window.frame
                let wanted = self.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: frame.width,
                                                                          height: max(contentHeight, 200))).height
                // Only smaller, never larger: content higher than the window scrolls (sometimes
                // wanted); a larger window is up to you.
                let height = min(wanted, frame.height)
                guard abs(height - frame.height) >= 1 else { return }
                frame.origin.y += frame.height - height
                frame.size.height = height
                self.window.setFrame(frame, display: true)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func updateTitle() {
        guard let model else { return }
        let title: String
        if let sourceChain {
            title = model.chainIndex(ofSourceChain: sourceChain).map { String(localized: "View – \(model.pairLabel($0))") }
                ?? String(localized: "View")
        } else if let pair {
            title = String(localized: "View – \(model.pairLabel(pair))")
        } else {
            title = String(localized: "MasterChain View")
        }
        if window.title != title { window.title = title }
    }

    // MARK: Resizing by hand scales the plugins

    /// The effects in this rack.
    private var slotIDs: [UUID] {
        guard let model else { return [] }
        let pairs: [Int]
        if let sourceChain {
            pairs = model.chainIndex(ofSourceChain: sourceChain).map { [$0] } ?? []
        } else {
            pairs = pair.map { [$0] } ?? model.chainPairs
        }
        return pairs.flatMap { model.chain(for: $0).map(\.id) }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard let model else { return }
        // Plugins at a fixed zoom (those that fill the rack follow its width anyway; those that
        // fit it, up to their highest size, which scales too).
        let zooms = Dictionary(uniqueKeysWithValues: slotIDs.compactMap { id -> (UUID, Double)? in
            // (A fixed zoom is above 0; fill and fit are 0 and -1.)
            guard let zoom = model.rackZoom[id], zoom > 0 else { return nil }
            return (id, zoom)
        })
        resizeStart = (window.contentLayoutRect.size, zooms, model.rackFitScale(rackKey))
        pendingHeight = nil
        pendingWidth = nil
    }

    func windowDidResize(_ notification: Notification) {
        guard window.inLiveResize, let start = resizeStart, start.size.width > 0 else { return }
        // Everything follows the window's width; the height then follows the content.
        let factor = window.contentLayoutRect.width / start.size.width
        model?.scaleRackZooms(start.zooms, by: Double(factor))
        // Plugins that fit the rack: their highest size too.
        model?.setRackFitScale(start.fitScale * Double(factor), for: rackKey)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        resizeStart = nil
        // The height follows what the scaled content needs, only smaller: if the panels don't
        // need the height (more content scrolls).
        if let height = pendingHeight ?? (contentHeight > 0 ? contentHeight : nil) { fitHeight(to: height) }
        if let width = pendingWidth, width > window.contentLayoutRect.width + 1 { fitWidth(to: width) }
        pendingHeight = nil
        pendingWidth = nil
    }

    func show(placement: RackPlacement, activate: Bool) {
        apply(placement)
        if activate {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
    }

    func apply(_ placement: RackPlacement) {
        self.placement = placement
        placement.apply(to: window)
    }

    /// Position, size and placement, to save with a chain.
    var rackState: ChainPreset.RackWindowState {
        let frame = window.frame
        return ChainPreset.RackWindowState(x: frame.origin.x, y: frame.origin.y,
                                           width: frame.width, height: frame.height,
                                           placement: placement.rawValue)
    }

    /// Moves the window to a saved frame; centered at the saved size if that is off all screens.
    func restoreFrame(_ frame: NSRect) {
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
        if visible {
            window.setFrame(frame, display: true)
        } else {
            window.setContentSize(window.contentRect(forFrameRect: frame).size)
            window.center()
        }
    }

    func close() {
        window.close()
    }
}

/// Rack window title bar: all controls / compact (dial, like the FX windows' gain staging
/// button), gain staging, effects window, and placement.
private struct RackTitleBarAccessory: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int?
    /// A mixer source's rack: its chain's key.
    var sourceChain: String?

    private var rackKey: String {
        sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
    }

    var body: some View {
        HStack(spacing: 6) {
            // A column (effects one below the other) or a row (side by side).
            Picker("Layout", selection: Binding(
                get: { model.singleViews[rackKey]?.isRow == true },
                set: { row in model.singleViews[rackKey]?.isRow = row }
            )) {
                Image(systemName: "rectangle.split.1x2").help(Text("Column: the effects one below the other")).tag(false)
                Image(systemName: "rectangle.split.3x1").help(Text("Row: the effects side by side")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Button {
                model.showEffectsEditor(pair: sourceChain.map { model.chainIndex(ofSourceChain: $0) } ?? pair)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Effects window")
            Picker("Placement", selection: Binding(
                get: { model.rackPlacement(key: rackKey) },
                set: { model.setRackPlacement($0, key: rackKey) }
            )) {
                ForEach(RackPlacement.allCases) { placement in
                    Image(systemName: placement.symbol)
                        .help(Text(placement.label))
                        .tag(placement)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// Plugins at a fixed zoom are at most as wide as the panel (the overview's columns); else they
/// keep their size.
private struct RackCapsWidthKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var rackCapsWidth: Bool {
        get { self[RackCapsWidthKey.self] }
        set { self[RackCapsWidthKey.self] = newValue }
    }
}
