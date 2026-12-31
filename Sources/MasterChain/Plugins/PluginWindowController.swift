import AppKit
import Combine
import MasterChainCore
import MasterChainFoundation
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
         onClose: @escaping () -> Void)
    {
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
            onMainSoon {
                guard let self else { return }
                self.gainStagingChanged(show)
                self.onChange?()
            }
        })
    }

    /// Gain staging switched on or off (after the update): the strips, the window's size.
    func gainStagingChanged(_: Bool) {}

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
        if window.title != title {
            window.title = title
        }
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

    func windowWillClose(_: Notification) {
        onClose()
    }

    func windowDidMove(_: Notification) {
        onChange?()
    }

    func windowDidEndLiveResize(_: Notification) {
        onChange?()
    }

    /// The window resized (by the user or by us); for subclasses that follow it (CLAP).
    /// Declared here: a delegate method only a subclass has is never called.
    func windowDidResize(_: Notification) {}
}

/// An effect window's content: the gain staging strips left and right (shown on request, with
/// thin separators) and the effect between them, laid out by the subclass (`layoutMiddle`).
class GainStagingFrameView: NSView {
    private let left: NSView
    private let right: NSView

    static let stripWidth = GainStagingSideStrip.width

    var showStrips: Bool {
        didSet {
            guard showStrips != oldValue else { return }
            left.isHidden = !showStrips
            right.isHidden = !showStrips
            layoutParts()
            needsDisplay = true
        }
    }

    init(slotID: UUID, model: RouterModel, showStrips: Bool) {
        let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environment(model))
        let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environment(model))
        // These views get their frame from us; they must not try to size the window.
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

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    override var isFlipped: Bool {
        true
    }

    /// Where the strips and the effect go (the whole view; the Audio Unit's: below the title bar).
    var contentArea: NSRect {
        bounds
    }

    /// The effect's view, below the strips (they stay on top of a plugin larger than its place).
    func addMiddle(_ view: NSView) {
        addSubview(view, positioned: .below, relativeTo: left)
    }

    /// Lays the effect out in the space between the strips.
    func layoutMiddle(in _: NSRect) {}

    override func resizeSubviews(withOldSize _: NSSize) {
        layoutParts()
    }

    override func layout() {
        super.layout()
        layoutParts()
    }

    func layoutParts() {
        let area = contentArea
        let strip = showStrips ? Self.stripWidth : 0
        left.frame = NSRect(x: area.minX, y: area.minY, width: strip, height: area.height)
        right.frame = NSRect(x: max(area.maxX - strip, area.minX + strip), y: area.minY, width: strip, height: area.height)
        layoutMiddle(in: NSRect(x: area.minX + strip, y: area.minY, width: max(area.width - 2 * strip, 1), height: area.height))
    }

    override func draw(_: NSRect) {
        // Thin separators between the strips and the effect.
        guard showStrips else { return }
        let area = contentArea
        NSColor.separatorColor.setFill()
        NSRect(x: area.minX + Self.stripWidth - 1, y: area.minY, width: 1, height: area.height).fill()
        NSRect(x: area.maxX - Self.stripWidth, y: area.minY, width: 1, height: area.height).fill()
    }
}
