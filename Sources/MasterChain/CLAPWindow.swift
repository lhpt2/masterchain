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
    private let host = FlippedView()
    private let onClose: () -> Void
    private var observers: [AnyCancellable] = []
    private var timer: Timer?
    /// The size last set by us (window resizes we make ourselves aren't passed back).
    private var settingSize = false
    var onChange: (() -> Void)?

    init?(title: String, node: CLAPNode, slotID: UUID, model: RouterModel, placement: RackPlacement,
          onPlacementChange: @escaping (RackPlacement) -> Void, onClose: @escaping () -> Void, error: inout String?) {
        self.node = node
        self.onClose = onClose
        state = PluginWindowState(placement: placement, showGainStaging: false)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.contentView = host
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

        placement.apply(to: window)
        observers.append(state.$placement.dropFirst().removeDuplicates().sink { [weak self] placement in
            MainActor.assumeIsolated {
                guard let self else { return }
                placement.apply(to: self.window)
                onPlacementChange(placement)
                self.onChange?()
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

    private func setContentSize(_ size: CGSize) {
        settingSize = true
        window.setContentSize(size)
        settingSize = false
    }

    /// The user resized the window: the plugin gets the size (adjusted to what it can be).
    func windowDidResize(_ notification: Notification) {
        guard !settingSize, node.guiCanResize else { return }
        let size = host.bounds.size
        if let taken = node.setGUISize(size), abs(taken.width - size.width) > 1 || abs(taken.height - size.height) > 1 {
            setContentSize(taken)
        }
    }

    var windowState: ChainPreset.WindowState {
        let frame = window.frame
        return ChainPreset.WindowState(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height,
                                       placement: state.placement.rawValue, showsGainStaging: false)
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
            let size = window.contentRect(forFrameRect: frame).size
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

/// The view a CLAP plugin's interface is put into (top-left origin, like the plugins expect).
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
#endif
