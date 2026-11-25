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
        // ⌘-drag moves the window (its content may reach under a minimal title bar).
        CommandDragMovesWindow.install(on: window)
        window.center()

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, slotID: slotID, onHide: {}).environmentObject(model))
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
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
                    self.content.showStrips = show
                    self.fitWindow()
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

        self.model = model
        self.slotID = slotID
        // Opened on purpose: the window takes the interface over from where it is shown (the
        // effects window, the rack), which then shows a preview. The plugin's view arrives
        // asynchronously (AUv3 views may come from another process).
        model.claimAudioUnitInterface(slotID, place: "window")
        requestInterface()
        // An interface moved between places (effects window, rack, this window): ask again.
        observers.append(model.$auInterfaceRevision.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.requestInterface() } }
        })
    }

    private weak var model: RouterModel?
    private var slotID = UUID()

    private func requestInterface() {
        guard let model else { return }
        model.audioUnitInterface(slotID, unit: unit, place: "window") { [weak self] controller in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.show(controller) }
            }
        }
    }

    @objc private func showInterfaceHere() {
        model?.claimAudioUnitInterface(slotID, place: "window")
    }

    private func show(_ controller: NSViewController?) {
        let view: NSView
        if let controller {
            viewController = controller
            view = controller.view
        } else if content.pluginView is AUPreviewHost || content.pluginView is NSTextField {
            return // already offering to bring it here (or saying there is none)
        } else if model?.audioUnitInterfaceShownElsewhere(slotID, place: "window") != true {
            let label = NSTextField(labelWithString: String(localized: "This Audio Unit has no user interface of its own. Its settings are in the effects window."))
            label.alignment = .center
            label.lineBreakMode = .byWordWrapping
            content.pluginSize = NSSize(width: 360, height: 80)
            content.pluginView = label
            fitWindow()
            return
        } else {
            // The unit gives out only one interface, and it is shown elsewhere: a live preview
            // of it (a click brings it here), at the interface's size.
            viewController = nil
            guard let model else { return }
            let preview = AUPreviewHost(rootView: AnyView(
                AUWindowPreview(slotID: slotID) { [weak self] in self?.showInterfaceHere() }.environmentObject(model)))
            preview.sizingOptions = []
            content.pluginSize = model.auInterfaceSizes[slotID] ?? NSSize(width: 480, height: 300)
            content.pluginView = preview
            fitWindow()
            return
        }
        var size = viewController?.preferredContentSize ?? .zero
        if size.width < 50 || size.height < 50 { size = view.fittingSize }
        if size.width < 50 || size.height < 50 { size = view.frame.size }
        if size.width < 50 || size.height < 50 { size = NSSize(width: 480, height: 320) }
        content.pluginSize = size
        content.pluginView = view
        // The plugin resized its own view (e.g. with its own size button): the window follows.
        content.onPluginResize = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.fitWindow() } }
        }
        fitWindow()
    }

    /// Window exactly around the plugin's own size (plus the strips, below the title bar).
    private func fitWindow() {
        let size = content.pluginSize
        let strips = content.showStrips ? 2 * GainStagingSideStrip.width : 0
        let top = content.safeAreaInsets.top
        let contentSize = NSSize(width: size.width + strips, height: size.height + top)
        // Resizing scales the plugin (down to a quarter of its size).
        window.contentMinSize = NSSize(width: size.width / 4 + strips, height: size.height / 4 + top)
        window.setContentSize(contentSize)
    }

    var windowState: ChainPreset.WindowState {
        let frame = window.frame
        return ChainPreset.WindowState(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height,
                                       placement: state.placement.rawValue, showsGainStaging: state.showGainStaging)
    }

    func show() {
        // Shown on purpose (again): the interface comes here from wherever it is shown.
        model?.claimAudioUnitInterface(slotID, place: "window")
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

    func windowWillClose(_ notification: Notification) {
        // Let go of the interface (the unit can close it), then it is free for the other places.
        content.onPluginResize = nil
        content.pluginView = nil // parked: it can move to another place from there
        viewController = nil
        model?.releaseAudioUnitInterface(slotID, place: "window")
        onClose()
    }
    func windowDidMove(_ notification: Notification) { onChange?() }
    func windowDidEndLiveResize(_ notification: Notification) { onChange?() }
}

/// Plugin view in the middle, gain staging strips left and right (laid out by hand, like the
/// JSFX plugin windows).
final class AUWindowContentView: NSView {
    private let left: NSView
    private let right: NSView
    /// The plugin view's own size. Plugin views often can't resize, so the view keeps this
    /// size and is scaled instead: it sits in a container whose bounds are this size while its
    /// frame follows the window (AppKit scales drawing and mouse coordinates accordingly).
    var pluginSize = NSSize(width: 480, height: 320)
    private let scaler = NSView()
    private var frameObserver: NSObjectProtocol?
    /// Called when the plugin changed its view's size itself.
    var onPluginResize: (() -> Void)?
    var pluginView: NSView? {
        didSet {
            // Only if it's still here: it may have moved to another place meanwhile. A plugin's
            // view is parked (it never leaves a window: iPlug2 plugins free their graphics
            // then); our own (preview, notice) goes.
            if let oldValue, oldValue.superview === scaler {
                if oldValue is AUPreviewHost || oldValue is NSTextField { oldValue.removeFromSuperview() } else { AUViewParking.park(oldValue) }
            }
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
            frameObserver = nil
            if let pluginView {
                pluginView.autoresizingMask = []
                scaler.addSubview(pluginView)
                pluginView.postsFrameChangedNotifications = true
                frameObserver = NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: pluginView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pluginFrameChanged() }
                }
            }
            layoutParts()
        }
    }

    /// The plugin changed its own size: take it as the new natural size (layout sets the
    /// view's frame to `pluginSize` itself, which then matches and is ignored).
    private func pluginFrameChanged() {
        // Only while it is here: a view moved to another place is laid out there (two places
        // setting its size in turn would never stop).
        guard let pluginView, pluginView.superview === scaler else { return }
        let size = pluginView.frame.size
        guard size.width > 10, size.height > 10,
              abs(size.width - pluginSize.width) > 1 || abs(size.height - pluginSize.height) > 1 else { return }
        pluginSize = size
        layoutParts()
        onPluginResize?()
    }

    deinit {
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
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
        scaler.autoresizesSubviews = false
        addSubview(scaler)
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
        // The plugin scaled to fit the space between the strips (keeping its proportions), centered.
        let space = NSRect(x: area.minX + strip, y: area.minY, width: max(area.width - 2 * strip, 0), height: area.height)
        guard pluginSize.width > 0, pluginSize.height > 0 else { return }
        let scale = max(min(space.width / pluginSize.width, space.height / pluginSize.height), 0.01)
        let size = NSSize(width: pluginSize.width * scale, height: pluginSize.height * scale)
        scaler.frame = NSRect(x: space.midX - size.width / 2, y: space.midY - size.height / 2,
                              width: size.width, height: size.height)
        scaler.bounds = NSRect(origin: .zero, size: pluginSize)
        if let pluginView, pluginView.superview === scaler { pluginView.frame = NSRect(origin: .zero, size: pluginSize) }
    }
}

/// An invisible window for Audio Unit interfaces no place shows right now: a view always stays
/// in a window, so it can move to another place directly (plugins made with iPlug2 free their
/// graphics when their view leaves a window, and crash when it is shown again).
@MainActor
enum AUViewParking {
    private static let window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 16, height: 16),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        return window
    }()

    static func park(_ view: NSView) {
        window.contentView?.addSubview(view)
    }

    /// The interface of a unit that is gone: out of the parking window (it closes).
    static func release(_ view: NSView) {
        if view.window === window { view.removeFromSuperview() }
    }
}

/// Hosts the live preview in a plugin window (a class of its own, to recognize it).
final class AUPreviewHost: NSHostingView<AnyView> {}

/// Live preview of an Audio Unit's interface shown in another place; a click brings it here.
struct AUWindowPreview: View {
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID
    let onClaim: () -> Void

    var body: some View {
        // A click anywhere on it brings the interface here.
        TimelineView(.periodic(from: .now, by: model.reduceGraphics ? 2 : 1)) { _ in
            Group {
                if let image = model.audioUnitInterfaceSnapshot(slotID, place: "window") {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .overlay(alignment: .bottom) { AUPreviewNotice() }
                } else {
                    VStack(spacing: 6) {
                        Text("The interface is shown in another place.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Show interface here", action: onClaim)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onClaim)
            .help("Live preview of the interface shown in another place. Click to use it here.")
        }
    }
}
