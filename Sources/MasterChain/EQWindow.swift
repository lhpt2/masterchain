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

#if JSFX_GRAPHICS
extension JSFXGraphicsWindowController: EffectWindow {}
#endif

/// Contents of a 10-band EQ's own window: the curve, and – with the gain staging button – the
/// In/Out strips left and right and the band controls below the curve.
private struct EQWindowContent: View {
    @EnvironmentObject private var model: RouterModel
    @ObservedObject var state: PluginWindowState
    let slotID: UUID

    var body: some View {
        if let found = model.locateSlot(slotID), let profileID = found.slot.eqProfileID,
           let profile = model.eqProfile(profileID) {
            HStack(spacing: 0) {
                if state.showGainStaging {
                    GainStagingSideStrip(slotID: slotID, side: .input)
                    Divider()
                }
                VStack(alignment: .leading, spacing: 10) {
                    EQCurveView(profile: profile)
                        .frame(minHeight: 100, maxHeight: .infinity)
                    if state.showGainStaging {
                        EQBandControls(profileID: profileID, compact: true)
                    }
                }
                .padding(10)
                .opacity(found.slot.bypassed ? 0.5 : 1)
                if state.showGainStaging {
                    Divider()
                    GainStagingSideStrip(slotID: slotID, side: .output)
                }
            }
        } else {
            Text("This effect is no longer in the chain.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A 10-band EQ in its own window, like a plugin window.
@MainActor
final class EQWindowController: NSObject, NSWindowDelegate, EffectWindow {
    private let window: NSWindow
    private let state: PluginWindowState
    private let accessory: NSTitlebarAccessoryViewController
    private let onClose: () -> Void
    private var observers: [AnyCancellable] = []
    var onChange: (() -> Void)?

    /// Extra size the gain staging strips and band controls need.
    private static let controlsExtra = NSSize(width: 2 * GainStagingSideStrip.width, height: 250)

    init(title: String, slotID: UUID, model: RouterModel,
         placement: RackPlacement, showPlacementControls: Bool, showGainStaging: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onHidePlacementControls: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        state = PluginWindowState(placement: placement, showGainStaging: showGainStaging)
        let base = NSSize(width: 520, height: 220)
        let size = showGainStaging
            ? NSSize(width: base.width + Self.controlsExtra.width, height: base.height + Self.controlsExtra.height)
            : base
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        accessory = NSTitlebarAccessoryViewController()
        self.onClose = onClose
        super.init()
        window.title = title
        let content = NSHostingView(rootView: EQWindowContent(state: state, slotID: slotID).environmentObject(model))
        // The window decides the size; the curve fills it.
        content.sizingOptions = []
        window.contentView = content
        window.contentMinSize = NSSize(width: 240, height: 120)
        window.isReleasedWhenClosed = false
        window.delegate = self
        // ⌘-drag moves the window (its content may reach under a minimal title bar).
        CommandDragMovesWindow.install(on: window)
        window.center()

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, slotID: slotID, onHide: onHidePlacementControls).environmentObject(model))
        bar.frame.size = bar.fittingSize
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        accessory.isHidden = !showPlacementControls
        window.addTitlebarAccessoryViewController(accessory)

        let badge = NSHostingView(rootView: PluginPairBadge(slotID: slotID).environmentObject(model))
        badge.frame.size = NSSize(width: 92, height: 28)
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
                    // Grow or shrink by the controls, keeping the top-left corner in place.
                    var frame = self.window.frame
                    let dw = show ? Self.controlsExtra.width : -Self.controlsExtra.width
                    let dh = show ? Self.controlsExtra.height : -Self.controlsExtra.height
                    frame.size.width = max(frame.size.width + dw, self.window.minSize.width)
                    let newHeight = max(frame.size.height + dh, self.window.minSize.height)
                    frame.origin.y += frame.size.height - newHeight
                    frame.size.height = newHeight
                    self.window.setFrame(frame, display: true, animate: false)
                    self.onChange?()
                }
            }
        })

        // Tinted in the color of its outputs, like the plugin windows.
        let tint = { [weak self, weak model] in
            guard let self, let model else { return }
            PairWindowTint.apply(model.locateSlot(slotID).flatMap { model.pairColor($0.pair) }, to: self.window, style: .subtle,
                                 minimal: model.pluginMinimalTitleBar(slotID))
        }
        observers.append(model.objectWillChange.sink { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { tint() } }
        })
        tint()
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

    func close() {
        window.close()
    }

    func setTitle(_ title: String) {
        if window.title != title { window.title = title }
    }

    func setPlacementControlsVisible(_ visible: Bool) {
        accessory.isHidden = !visible
    }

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
