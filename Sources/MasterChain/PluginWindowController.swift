import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// What the model needs from an effect's own window (plugin graphics or EQ).
@MainActor
protocol EffectWindow: AnyObject {
    /// Position, size and options, to remember open windows and save them with chains.
    var windowState: ChainPreset.WindowState { get }
    /// Called when position, size, placement or gain staging changed.
    var onChange: (() -> Void)? { get set }
    func show()
    func close()
    func setTitle(_ title: String)
    func setPlacementControlsVisible(_ visible: Bool)
    func restoreFrame(_ frame: NSRect)
}

/// What every effect's own window (JSFX graphics, EQ, Audio Unit) has in common: the window
/// with its chrome (title bar buttons, badge, tint, placement), its frame and options to
/// remember, a saved frame put back, gain staging switched. The subclasses bring the content
/// and what only they do.
@MainActor
class PluginWindowController: NSObject, NSWindowDelegate, EffectWindow {
    let window: NSWindow
    let state: PluginWindowState
    /// Title bar buttons, badge, tint, placement – the same in every plugin window.
    private var chrome: PluginWindowChrome?
    var observers: [AnyCancellable] = []
    private let onClose: () -> Void
    var onChange: (() -> Void)?

    init(title: String, size: NSSize, minSize: NSSize, content: NSView, state: PluginWindowState,
         slotID: UUID, model: RouterModel, tint: PairWindowTint.Style = .strong,
         showPlacementControls: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onHidePlacementControls: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        self.state = state
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        self.onClose = onClose
        super.init()
        window.title = title
        window.contentView = content
        window.contentMinSize = minSize
        window.delegate = self
        window.center()
        chrome = PluginWindowChrome(window: window, state: state, slotID: slotID, model: model, tint: tint,
                                    showPlacementControls: showPlacementControls,
                                    onHidePlacementControls: onHidePlacementControls,
                                    onPlacementChange: onPlacementChange,
                                    onChange: { [weak self] in self?.onChange?() })
        observers.append(state.$showGainStaging.dropFirst().removeDuplicates().sink { [weak self] show in
            onGainStagingChange(show)
            // After the click has been handled and SwiftUI has updated the content: changing the
            // window's frame from inside a SwiftUI update or layout pass crashes AppKit.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.gainStagingChanged(show)
                    self.onChange?()
                }
            }
        })
    }

    /// Gain staging switched on or off (after the update): the strips, the window's size.
    func gainStagingChanged(_ show: Bool) {}

    var windowState: ChainPreset.WindowState {
        let frame = window.frame
        return ChainPreset.WindowState(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height,
                                       placement: state.placement.rawValue, showsGainStaging: state.showGainStaging)
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func setTitle(_ title: String) {
        if window.title != title { window.title = title }
    }

    func setPlacementControlsVisible(_ visible: Bool) {
        chrome?.setPlacementControlsVisible(visible)
    }

    /// Puts the window at a saved frame (centered instead if that is on no connected screen).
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
