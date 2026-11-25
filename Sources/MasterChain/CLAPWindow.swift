#if CLAP
import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// A CLAP effect's own window: the plugin's interface embedded into it (CLAP's Cocoa window
/// API), at the size the plugin wants; resizable if the plugin allows it, and following the
/// plugin when it resizes itself.
@MainActor
final class CLAPWindowController: NSObject, NSWindowDelegate, EffectWindow {
    private let window: NSWindow
    private let state: PluginWindowState
    /// The instance it shows.
    let node: CLAPNode
    /// The plugin's interface in the middle, the gain staging strips left and right.
    private let host = FlippedView()
    private let content: CLAPWindowContentView
    private let onClose: () -> Void
    private var observers: [AnyCancellable] = []
    private var timer: Timer?
    /// The size last set by us (window resizes we make ourselves aren't passed back).
    private var settingSize = false
    var onChange: (() -> Void)?

    init?(title: String, node: CLAPNode, slotID: UUID, model: RouterModel, placement: RackPlacement,
          showGainStaging: Bool,
          onPlacementChange: @escaping (RackPlacement) -> Void, onGainStagingChange: @escaping (Bool) -> Void,
          onClose: @escaping () -> Void, error: inout String?) {
        self.node = node
        self.onClose = onClose
        state = PluginWindowState(placement: placement, showGainStaging: showGainStaging)
        content = CLAPWindowContentView(host: host, slotID: slotID, model: model, showStrips: showGainStaging)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        CommandDragMovesWindow.install(on: window)

        // The plugin's interface into our view.
        switch node.openGUI(in: host) {
        case .success(let size):
            if node.guiCanResize { window.styleMask.insert(.resizable) }
            setContentSize(size)
        case .failure(let message):
            error = message.message
            return nil
        }
        window.center()

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, slotID: slotID, onHide: {}).environmentObject(model))
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)

        // The pair's badge (color, outputs) on the left, as in the other plugin windows.
        let badge = NSHostingView(rootView: PluginPairBadge(slotID: slotID).environmentObject(model))
        badge.frame.size = NSSize(width: 92, height: 28)
        let badgeAccessory = NSTitlebarAccessoryViewController()
        badgeAccessory.view = badge
        badgeAccessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(badgeAccessory)

        // A minimal title bar lets the content reach under it: the plugin stays below it.
        content.onTopInsetChange = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refit() } }
        }

        placement.apply(to: window)
        observers.append(state.$placement.dropFirst().removeDuplicates().sink { [weak self] placement in
            MainActor.assumeIsolated {
                guard let self else { return }
                placement.apply(to: self.window)
                onPlacementChange(placement)
                self.onChange?()
            }
        })
        observers.append(state.$showGainStaging.dropFirst().removeDuplicates().sink { [weak self] show in
            onGainStagingChange(show)
            // Deferred: never resize a window from inside a SwiftUI update.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.content.showStrips = show
                    self.refit()
                    self.onChange?()
                }
            }
        })
        let tint = { [weak self, weak model] in
            guard let self, let model else { return }
            PairWindowTint.apply(model.locateSlot(slotID).flatMap { model.pairColor($0.pair) }, to: self.window, style: .strong,
                                 minimal: model.pluginMinimalTitleBar(slotID))
        }
        observers.append(model.objectWillChange.sink { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { tint() } }
        })
        tint()

        // The plugin asking for another size, or closing its window itself.
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followPlugin() }
        }
    }

    private func followPlugin() {
        if node.takeGUIClosed() {
            window.close()
            return
        }
        guard let requested = node.takeGUIResizeRequest() else { return }
        let taken = node.setGUISize(requested) ?? requested
        setContentSize(taken)
    }

    /// The window around the plugin's size (plus the strips, if shown).
    private func setContentSize(_ size: CGSize) {
        settingSize = true
        content.pluginSize = size
        let top = content.safeAreaInsets.top
        window.setContentSize(NSSize(width: size.width + content.stripsWidth, height: size.height + top))
        // Resizable plugins down to a quarter of this size (the plugin adjusts it to what it can be).
        window.contentMinSize = node.guiCanResize
            ? NSSize(width: max(size.width / 4, 80) + content.stripsWidth, height: max(size.height / 4, 60) + top)
            : NSSize(width: size.width + content.stripsWidth, height: size.height + top)
        settingSize = false
    }

    /// The window around the plugin's size again (the strips or the title bar changed).
    private func refit() {
        setContentSize(content.pluginSize)
    }

    /// The user resized the window: the plugin gets the size (adjusted to what it can be).
    func windowDidResize(_ notification: Notification) {
        guard !settingSize, node.guiCanResize else { return }
        let area = content.safeAreaRect
        let size = NSSize(width: max(area.width - content.stripsWidth, 50), height: max(area.height, 50))
        if let taken = node.setGUISize(size), abs(taken.width - size.width) > 1 || abs(taken.height - size.height) > 1 {
            setContentSize(taken)
        }
    }

    var windowState: ChainPreset.WindowState {
        let frame = window.frame
        return ChainPreset.WindowState(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height,
                                       placement: state.placement.rawValue, showsGainStaging: state.showGainStaging)
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    func setTitle(_ title: String) {
        if window.title != title { window.title = title }
    }

    func setPlacementControlsVisible(_ visible: Bool) {}

    func restoreFrame(_ frame: NSRect) {
        // The position; the size too if the plugin can take it (else it is the plugin's own).
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
        if node.guiCanResize {
            let outer = window.contentRect(forFrameRect: frame).size
            let size = NSSize(width: max(outer.width - content.stripsWidth, 50), height: max(outer.height - content.safeAreaInsets.top, 50))
            if let taken = node.setGUISize(size) { setContentSize(taken) }
        }
        if visible { window.setFrameOrigin(frame.origin) }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        node.closeGUI()
        onClose()
    }
    func windowDidMove(_ notification: Notification) { onChange?() }
    func windowDidEndLiveResize(_ notification: Notification) { onChange?() }
}

/// A CLAP window's content: the gain staging strips left and right (when shown), the plugin's
/// interface between them at its own size (laid out by hand, like the Audio Unit windows).
final class CLAPWindowContentView: NSView {
    private let host: NSView
    private let left: NSView
    private let right: NSView
    /// The plugin interface's size (the window is made around it).
    var pluginSize = NSSize(width: 400, height: 300) { didSet { layoutParts() } }
    var showStrips: Bool {
        didSet {
            left.isHidden = !showStrips
            right.isHidden = !showStrips
            layoutParts()
        }
    }
    var stripsWidth: CGFloat { showStrips ? 2 * GainStagingSideStrip.width : 0 }
    /// Called when the room the title bar takes changed (minimal title bar on or off).
    var onTopInsetChange: (() -> Void)?
    private var lastTopInset: CGFloat?

    init(host: NSView, slotID: UUID, model: RouterModel, showStrips: Bool) {
        self.host = host
        let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environmentObject(model))
        let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environmentObject(model))
        leftHost.sizingOptions = []
        rightHost.sizingOptions = []
        left = leftHost
        right = rightHost
        self.showStrips = showStrips
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(host)
        addSubview(left)
        addSubview(right)
        left.isHidden = !showStrips
        right.isHidden = !showStrips
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutParts() }

    override func layout() {
        super.layout()
        layoutParts()
    }

    private func layoutParts() {
        let strip = showStrips ? GainStagingSideStrip.width : 0
        // Below the title bar, also when the window's content reaches under it.
        let area = safeAreaRect
        left.frame = NSRect(x: area.minX, y: area.minY, width: strip, height: area.height)
        right.frame = NSRect(x: area.maxX - strip, y: area.minY, width: strip, height: area.height)
        // The plugin between the strips (the window is made around its size).
        host.frame = NSRect(x: area.minX + strip, y: area.minY, width: max(area.width - 2 * strip, 0), height: area.height)
        let top = safeAreaInsets.top
        if abs((lastTopInset ?? 0) - top) > 0.5 { onTopInsetChange?() }
        lastTopInset = top
    }
}

/// The view a CLAP plugin's interface is put into (top-left origin, like the plugins expect).
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
#endif
