import AppKit
import AVFoundation
import Combine
import CoreAudioKit
import MasterChainCore
import SwiftUI

/// An Audio Unit's own window: the plugin's user interface (its custom view, or the generic
/// one macOS provides), with the gain staging strips left and right on request – like the JSFX
/// plugin windows.
@MainActor
final class AUWindowController: NSObject, NSWindowDelegate, EffectWindow {
    private let window: NSWindow
    private let state: PluginWindowState
    private let content: AUWindowContentView
    private let onClose: () -> Void
    private var observers: [AnyCancellable] = []
    private var viewController: NSViewController?
    /// The unit whose interface this window shows.
    let unit: AUAudioUnit
    var onChange: (() -> Void)?

    init(title: String, unit: AUAudioUnit, slotID: UUID, model: RouterModel,
         placement: RackPlacement, showGainStaging: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onClose: @escaping () -> Void) {
        state = PluginWindowState(placement: placement, showGainStaging: showGainStaging)
        content = AUWindowContentView(slotID: slotID, model: model, showStrips: showGainStaging)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        self.onClose = onClose
        self.unit = unit
        super.init()
        window.title = title
        window.contentView = content
        window.contentMinSize = NSSize(width: 200, height: 120)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, onHide: {}))
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)

        let badge = NSHostingView(rootView: PluginPairBadge(slotID: slotID).environmentObject(model))
        badge.frame.size = NSSize(width: 70, height: 28)
        let badgeAccessory = NSTitlebarAccessoryViewController()
        badgeAccessory.view = badge
        badgeAccessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(badgeAccessory)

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
                    self.fitWindow()
                    self.onChange?()
                }
            }
        })

        let tint = { [weak self, weak model] in
            guard let self, let model else { return }
            PairWindowTint.apply(model.locateSlot(slotID).flatMap { model.pairColor($0.pair) }, to: self.window, style: .strong)
        }
        observers.append(model.objectWillChange.sink { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { tint() } }
        })
        tint()

        // The plugin's view arrives asynchronously (AUv3 views may come from another process).
        unit.requestViewController { [weak self] controller in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.show(controller) }
            }
        }
    }

    private func show(_ controller: NSViewController?) {
        let view: NSView
        if let controller {
            viewController = controller
            view = controller.view
        } else {
            let label = NSTextField(labelWithString: String(localized: "This Audio Unit has no user interface of its own. Its settings are in the effects window."))
            label.alignment = .center
            label.lineBreakMode = .byWordWrapping
            view = label
        }
        var size = viewController?.preferredContentSize ?? .zero
        if size.width < 50 || size.height < 50 { size = view.fittingSize }
        if size.width < 50 || size.height < 50 { size = view.frame.size }
        if size.width < 50 || size.height < 50 { size = NSSize(width: 480, height: 320) }
        content.pluginSize = size
        content.pluginView = view
        fitWindow()
    }

    /// Window exactly around the plugin's own size (plus the strips, below the title bar).
    private func fitWindow() {
        let size = content.pluginSize
        let strips = content.showStrips ? 2 * GainStagingSideStrip.width : 0
        let top = content.safeAreaInsets.top
        let contentSize = NSSize(width: size.width + strips, height: size.height + top)
        window.contentMinSize = contentSize
        window.setContentSize(contentSize)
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
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
        if visible {
            window.setFrame(frame, display: true)
        } else {
            window.setContentSize(window.contentRect(forFrameRect: frame).size)
            window.center()
        }
    }

    func windowWillClose(_ notification: Notification) { onClose() }
    func windowDidMove(_ notification: Notification) { onChange?() }
    func windowDidEndLiveResize(_ notification: Notification) { onChange?() }
}

/// Plugin view in the middle, gain staging strips left and right (laid out by hand, like the
/// JSFX plugin windows).
final class AUWindowContentView: NSView {
    private let left: NSView
    private let right: NSView
    /// The plugin view's own size; it is shown at that size (plugin views often can't resize).
    var pluginSize = NSSize(width: 480, height: 320)
    var pluginView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let pluginView { addSubview(pluginView) }
            layoutParts()
        }
    }
    var showStrips: Bool {
        didSet {
            left.isHidden = !showStrips
            right.isHidden = !showStrips
            layoutParts()
        }
    }

    init(slotID: UUID, model: RouterModel, showStrips: Bool) {
        let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environmentObject(model))
        let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environmentObject(model))
        leftHost.sizingOptions = []
        rightHost.sizingOptions = []
        left = leftHost
        right = rightHost
        self.showStrips = showStrips
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(left)
        addSubview(right)
        left.isHidden = !showStrips
        right.isHidden = !showStrips
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutParts()
    }

    override func layout() {
        super.layout()
        layoutParts()
    }

    private func layoutParts() {
        // Below the title bar, also when the window's content reaches under it.
        let area = safeAreaRect
        let strip = showStrips ? GainStagingSideStrip.width : 0
        left.frame = NSRect(x: area.minX, y: area.minY, width: strip, height: area.height)
        right.frame = NSRect(x: area.maxX - strip, y: area.minY, width: strip, height: area.height)
        // The plugin at its own size, centered in the space between the strips.
        let space = NSRect(x: area.minX + strip, y: area.minY, width: max(area.width - 2 * strip, 0), height: area.height)
        pluginView?.frame = NSRect(x: space.midX - pluginSize.width / 2, y: space.minY + max((space.height - pluginSize.height) / 2, 0),
                                   width: pluginSize.width, height: pluginSize.height)
    }
}
