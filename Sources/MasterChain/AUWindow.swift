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
    /// Title bar buttons, badge, tint, placement – the same in every plugin window.
    private var chrome: PluginWindowChrome?
    private var viewController: NSViewController?
    /// The unit whose interface this window shows.
    let unit: AUAudioUnit
    var onChange: (() -> Void)?

    init(title: String, unit: AUAudioUnit, slotID: UUID, model: RouterModel,
         placement: RackPlacement, showPlacementControls: Bool = true, showGainStaging: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onHidePlacementControls: @escaping () -> Void = {},
         onClose: @escaping () -> Void) {
        state = PluginWindowState(placement: placement, showGainStaging: showGainStaging)
        content = AUWindowContentView(slotID: slotID, model: model, showStrips: showGainStaging)
        content.scaling = model.audioUnitScaling(slotID)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        self.onClose = onClose
        self.unit = unit
        super.init()
        window.title = title
        window.contentView = content
        window.contentMinSize = NSSize(width: 200, height: 120)
        window.delegate = self
        window.center()
        chrome = PluginWindowChrome(window: window, state: state, slotID: slotID, model: model,
                                    showPlacementControls: showPlacementControls,
                                    onHidePlacementControls: onHidePlacementControls,
                                    onPlacementChange: onPlacementChange,
                                    onChange: { [weak self] in self?.onChange?() })
        observers.append(model.$auScalings.map { $0[slotID.uuidString].flatMap(AUScaling.init(rawValue:)) ?? .automatic }
            .removeDuplicates().sink { [weak self] scaling in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.content.scaling = scaling } }
            })
        observers.append(state.$showGainStaging.dropFirst().removeDuplicates().sink { [weak self] show in
            onGainStagingChange(show)
            // Deferred: never resize a window from inside a SwiftUI update.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.content.showStrips = show
                    self.fitWindow(keepingCenter: true)
                    self.onChange?()
                }
            }
        })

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
    private func fitWindow(keepingCenter: Bool = false) {
        let size = content.pluginSize
        let strips = content.showStrips ? 2 * GainStagingSideStrip.width : 0
        let top = content.safeAreaInsets.top
        let contentSize = NSSize(width: size.width + strips, height: size.height + top)
        // Resizing scales the plugin (down to a quarter of its size).
        window.contentMinSize = NSSize(width: size.width / 4 + strips, height: size.height / 4 + top)
        window.setPluginContentSize(contentSize, keepingCenter: keepingCenter)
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

    func setPlacementControlsVisible(_ visible: Bool) {
        chrome?.setPlacementControlsVisible(visible)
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
    /// Flipped: the plugin's own place starts at the top left (as shown), so scaled down it
    /// reaches down into the window, not up out of it (plugins check that they are in a window).
    private let scaler = TopLeftView()
    private var frameObserver: NSObjectProtocol?
    /// Called when the plugin changed its view's size itself.
    var onPluginResize: (() -> Void)?

    /// The last plugin places made (for "Copy diagnostics").
    static let all = NSHashTable<AUWindowContentView>.weakObjects()
    /// How the plugin is scaled to the space (see `AUScaling`).
    var scaling: AUScaling = .automatic {
        didSet { if scaling != oldValue { layoutParts() } }
    }
    /// Takes the mouse over a plugin scaled as a picture and hands it on in its coordinates.
    private let forwarder = ScaledEventForwarder()

    /// The layer way: chosen, or automatic for JUCE plugins (their views draw at their own size
    /// whatever AppKit's scaling says).
    private var scalesAsPicture: Bool {
        // A plugin in a process of its own can't be handed the mouse (see `isRemote`).
        if let pluginView, Self.isRemote(pluginView) { return false }
        switch scaling {
        case .layer: return true
        // Automatic: AppKit's scaling (it scales JUCE plugins too, and their clicks stay right).
        case .automatic: return false
        case .standard, .ownSize: return false
        }
    }

    /// Not scaled: chosen, or automatic for a plugin in a process of its own (it checks where
    /// the mouse is itself, on the real screen: scaled, its buttons would miss).
    private var showsOwnSize: Bool {
        scaling == .ownSize || (scaling == .automatic && (pluginView.map(Self.isRemote) ?? false))
    }

    /// The interface comes from a process of its own (macOS runs some plugins out of process –
    /// e.g. Intel ones under Rosetta): its view is a remote view.
    static func isRemote(_ view: NSView) -> Bool {
        func check(_ view: NSView, depth: Int) -> Bool {
            if NSStringFromClass(type(of: view)).contains("RemoteView") { return true }
            guard depth < 4 else { return false }
            return view.subviews.contains { check($0, depth: depth + 1) }
        }
        return check(view, depth: 0)
    }

    /// The other process is told anew where its interface is (after it moved between windows
    /// or places, it may still think it is where it was – its buttons then miss until the
    /// window is activated anew): its frame nudged and set back.
    private func resyncRemote() {
        guard let pluginView, pluginView.superview === scaler, window != nil, Self.isRemote(pluginView) else { return }
        let frame = pluginView.frame
        pluginView.setFrameOrigin(NSPoint(x: frame.minX + 1, y: frame.minY))
        pluginView.setFrameOrigin(frame.origin)
        for view in remoteViews(in: pluginView) {
            view.setFrameOrigin(NSPoint(x: view.frame.minX + 1, y: view.frame.minY))
            view.setFrameOrigin(NSPoint(x: view.frame.minX - 1, y: view.frame.minY))
        }
    }

    private func remoteViews(in view: NSView) -> [NSView] {
        (NSStringFromClass(type(of: view)).contains("RemoteView") ? [view] : []) + view.subviews.flatMap(remoteViews)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
        if let window {
            // Moved or activated: the other process told where its interface is now.
            for name in [NSWindow.didMoveNotification, NSWindow.didBecomeKeyNotification, NSWindow.didEndLiveResizeNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.resyncRemote() }
                })
            }
        }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.resyncRemote() } }
    }

    /// A JUCE plugin's view: its classes are named after JUCE ("JUCEView_…", "JuceUIViewClass…",
    /// depending on the JUCE version), the view itself or one inside it.
    private static func isJUCE(_ view: NSView) -> Bool {
        func check(_ view: NSView, depth: Int) -> Bool {
            if NSStringFromClass(type(of: view)).lowercased().contains("juce") { return true }
            guard depth < 5 else { return false }
            return view.subviews.contains { check($0, depth: depth + 1) }
        }
        return check(view, depth: 0)
    }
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
                // A plugin in a process of its own: noted (shown at its own size when automatic),
                // and told where it is now.
                if Self.isRemote(pluginView), model?.remoteAudioUnits.contains(slotID) == false {
                    let id = slotID
                    DispatchQueue.main.async { [weak model] in MainActor.assumeIsolated { _ = model?.remoteAudioUnits.insert(id) } }
                }
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.resyncRemote() } }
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
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
    }
    var showStrips: Bool {
        didSet {
            left.isHidden = !showStrips
            right.isHidden = !showStrips
            layoutParts()
        }
    }

    private let slotID: UUID
    private weak var model: RouterModel?
    private var windowObservers: [NSObjectProtocol] = []

    init(slotID: UUID, model: RouterModel, showStrips: Bool) {
        self.slotID = slotID
        self.model = model
        let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environmentObject(model))
        let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environmentObject(model))
        leftHost.sizingOptions = []
        rightHost.sizingOptions = []
        left = leftHost
        right = rightHost
        self.showStrips = showStrips
        super.init(frame: .zero)
        Self.all.add(self)
        // Nothing drawn outside (an unscaled plugin larger than its place).
        wantsLayer = true
        layer?.masksToBounds = true
        autoresizesSubviews = false
        scaler.autoresizesSubviews = false
        addSubview(scaler)
        addSubview(forwarder)
        addSubview(left)
        addSubview(right)
        forwarder.isHidden = true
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
        let scale = showsOwnSize ? 1 : max(min(space.width / pluginSize.width, space.height / pluginSize.height), 0.01)
        let size = NSSize(width: pluginSize.width * scale, height: pluginSize.height * scale)
        let visible = NSRect(x: space.midX - size.width / 2, y: space.midY - size.height / 2,
                             width: size.width, height: size.height)
        scaler.frame = visible
        let ownView = pluginView.flatMap { $0.superview === scaler ? $0 : nil }
        if scalesAsPicture, let ownView, abs(scale - 1) > 0.001 {
            // The picture scaled (the layer's sublayer transform), the view at its own size;
            // the mouse goes through the forwarder.
            scaler.bounds = NSRect(origin: .zero, size: size)
            ownView.frame = NSRect(origin: .zero, size: pluginSize)
            scaler.wantsLayer = true
            if let layer = scaler.layer {
                layer.masksToBounds = true
                let frame = ownView.layer?.frame ?? NSRect(origin: .zero, size: pluginSize)
                let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width + layer.bounds.minX,
                                     y: layer.anchorPoint.y * layer.bounds.height + layer.bounds.minY)
                // The plugin's layer onto the whole of the scaler: p' = A + S (p − A) + d.
                let target = CGPoint(x: layer.bounds.minX, y: layer.bounds.minY)
                let dx = target.x - anchor.x - scale * (frame.minX - anchor.x)
                let dy = target.y - anchor.y - scale * (frame.minY - anchor.y)
                layer.sublayerTransform = CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1),
                                                              CATransform3DMakeTranslation(dx, dy, 0))
            }
            forwarder.frame = visible
            forwarder.scale = scale
            forwarder.target = ownView
            forwarder.isHidden = false
        } else {
            scaler.layer?.sublayerTransform = CATransform3DIdentity
            scaler.bounds = NSRect(origin: .zero, size: pluginSize)
            ownView?.frame = NSRect(origin: .zero, size: pluginSize)
            forwarder.target = nil
            forwarder.isHidden = true
        }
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

/// Over a plugin scaled as a picture: takes the mouse and hands it on to the plugin's view at the
/// place it means in the plugin's own (unscaled) coordinates.
final class ScaledEventForwarder: NSView {
    weak var target: NSView? {
        didSet { if target != nil { MouseLocationMapping.register(self) } }
    }
    var scale: CGFloat = 1
    /// The view that got the mouse button: drags and the release go to it too.
    private weak var pressed: NSView?
    /// A button is held (the mouse position is mapped also outside it while dragging).
    var isPressed: Bool { pressed != nil && NSEvent.pressedMouseButtons != 0 }

    /// The plugin's view, as long as it is still shown here (it may have moved to another place
    /// meanwhile: then this one hands nothing on).
    private var shownTarget: NSView? {
        guard let target, target.superview != nil, target.superview === superview?.subviews.first(where: { $0 !== self && target.isDescendant(of: $0) }) else { return nil }
        return target
    }

    override var isFlipped: Bool { true }

    /// Shown (handing the mouse on): counted, so `NSEvent.mouseLocation` costs nothing while no
    /// plugin is scaled as a picture.
    override var isHidden: Bool {
        didSet { MouseLocationMapping.setActive(self, !isHidden) }
    }

    /// A point in the window (where it is shown) → where the unscaled plugin has it in the window.
    func pluginWindowPoint(_ windowPoint: NSPoint) -> NSPoint? {
        guard let target = shownTarget, !isHidden, window != nil else { return nil }
        let local = convert(windowPoint, from: nil)
        let own = NSPoint(x: local.x / scale, y: local.y / scale)
        let inTarget = target.isFlipped ? own : NSPoint(x: own.x, y: target.bounds.height - own.y)
        return target.convert(inTarget, to: nil)
    }

    /// Whether a screen point is over it.
    func covers(screenPoint: NSPoint) -> Bool {
        guard let window, !isHidden, shownTarget != nil else { return false }
        let rect = window.convertToScreen(convert(bounds, to: nil))
        return rect.contains(screenPoint)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The event's place in the window as the unscaled plugin has it, and the view there.
    private func translated(_ event: NSEvent) -> (location: NSPoint, view: NSView)? {
        guard let target = shownTarget, let host = target.superview, let inWindow = pluginWindowPoint(event.locationInWindow) else { return nil }
        lastLocation = inWindow
        let view = target.hitTest(host.convert(inWindow, from: nil)) ?? target
        return (inWindow, view)
    }

    private func mouseEvent(_ event: NSEvent, at location: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: event.type, location: location, modifierFlags: event.modifierFlags,
                           timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                           eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
    }

    private func press(_ event: NSEvent, _ send: (NSView, NSEvent) -> Void) {
        guard let hit = translated(event), let copy = mouseEvent(event, at: hit.location) else {
            PluginDiagnostics.note("press \(event.type.rawValue) at \(event.locationInWindow): NOT translated (target \(target.map { String(describing: type(of: $0)) } ?? "nil"), shown \(shownTarget != nil))")
            return
        }
        PluginDiagnostics.note("press \(event.type.rawValue) at \(event.locationInWindow) → \(hit.location) on \(type(of: hit.view)), scale \(scale)")
        lastLocation = hit.location
        pressed = hit.view
        send(hit.view, copy)
    }

    private func follow(_ event: NSEvent, release: Bool, _ send: (NSView, NSEvent) -> Void) {
        // The release always ends the press here (else the plugin would think the button is
        // still down and take no further clicks).
        defer { if release { pressed = nil } }
        guard let copy = mouseEvent(event, at: translated(event)?.location ?? lastLocation) else { return }
        guard let view = pressed ?? translated(event)?.view else {
            PluginDiagnostics.note("follow \(event.type.rawValue): no view")
            return
        }
        if release { PluginDiagnostics.note("release \(event.type.rawValue) → \(copy.locationInWindow) on \(type(of: view))") }
        send(view, copy)
    }

    /// Where the plugin had the mouse last (for a release outside it).
    private var lastLocation = NSPoint.zero

    override func mouseEntered(with event: NSEvent) {
        guard let target = shownTarget, let hit = translated(event),
              let copy = NSEvent.enterExitEvent(with: .mouseEntered, location: hit.location, modifierFlags: event.modifierFlags,
                                                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                                eventNumber: event.eventNumber, trackingNumber: 0, userData: nil) else { return }
        target.mouseEntered(with: copy)
    }

    override func mouseDown(with event: NSEvent) { press(event) { $0.mouseDown(with: $1) } }
    override func mouseDragged(with event: NSEvent) { follow(event, release: false) { $0.mouseDragged(with: $1) } }
    override func mouseUp(with event: NSEvent) { follow(event, release: true) { $0.mouseUp(with: $1) } }
    override func rightMouseDown(with event: NSEvent) { press(event) { $0.rightMouseDown(with: $1) } }
    override func rightMouseDragged(with event: NSEvent) { follow(event, release: false) { $0.rightMouseDragged(with: $1) } }
    override func rightMouseUp(with event: NSEvent) { follow(event, release: true) { $0.rightMouseUp(with: $1) } }
    override func otherMouseDown(with event: NSEvent) { press(event) { $0.otherMouseDown(with: $1) } }
    override func otherMouseDragged(with event: NSEvent) { follow(event, release: false) { $0.otherMouseDragged(with: $1) } }
    override func otherMouseUp(with event: NSEvent) { follow(event, release: true) { $0.otherMouseUp(with: $1) } }

    override func mouseMoved(with event: NSEvent) {
        guard let hit = translated(event), let copy = mouseEvent(event, at: hit.location) else { return }
        hit.view.mouseMoved(with: copy)
    }

    override func mouseExited(with event: NSEvent) {
        guard let target = shownTarget, let hit = translated(event),
              let copy = NSEvent.enterExitEvent(with: .mouseExited, location: hit.location, modifierFlags: event.modifierFlags,
                                                timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                                eventNumber: event.eventNumber, trackingNumber: 0, userData: nil) else { return }
        target.mouseExited(with: copy)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let hit = translated(event), let window,
              let cg = event.cgEvent?.copy() else { return }
        // The scroll event at the plugin's place (screen coordinates, from the top left).
        let screen = window.convertPoint(toScreen: hit.location)
        let height = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: height - screen.y)
        if let moved = NSEvent(cgEvent: cg) { hit.view.scrollWheel(with: moved) }
    }
}

/// Plugins (JUCE's) also read where the mouse is from `NSEvent.mouseLocation` – for hovering,
/// for which control is under the mouse when a button is let go, for dragging knobs. Over a
/// plugin scaled as a picture, that place is handed on as the unscaled plugin has it (as its
/// events are), so it matches what it gets in its events.
@MainActor
enum MouseLocationMapping {
    private static let forwarders = NSHashTable<ScaledEventForwarder>.weakObjects()
    private static var installed = false
    /// Forwarders shown now (none: the mouse location goes through untouched, at once).
    private static var active = Set<ObjectIdentifier>()
    nonisolated(unsafe) static var anyActive = false

    static func setActive(_ forwarder: ScaledEventForwarder, _ on: Bool) {
        if on { active.insert(ObjectIdentifier(forwarder)) } else { active.remove(ObjectIdentifier(forwarder)) }
        // Ones gone meanwhile don't count.
        let live = Set(forwarders.allObjects.map(ObjectIdentifier.init))
        active.formIntersection(live.union(on ? [ObjectIdentifier(forwarder)] : []))
        anyActive = !active.isEmpty
    }

    static func register(_ forwarder: ScaledEventForwarder) {
        forwarders.add(forwarder)
        guard !installed else { return }
        installed = true
        if let original = class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.mouseLocation)),
           let mapped = class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.mc_mappedMouseLocation)) {
            method_exchangeImplementations(original, mapped)
        }
    }

    static func map(_ screenPoint: NSPoint) -> NSPoint {
        PluginDiagnostics.mouseLocationCalls += 1
        guard !active.isEmpty else { return screenPoint }
        // While a button is held, the forwarder that got it; else the one under the mouse.
        let all = forwarders.allObjects
        guard let forwarder = all.first(where: { $0.isPressed }) ?? all.first(where: { $0.covers(screenPoint: screenPoint) }),
              let window = forwarder.window,
              let mapped = forwarder.pluginWindowPoint(window.convertPoint(fromScreen: screenPoint)) else { return screenPoint }
        return window.convertPoint(toScreen: mapped)
    }
}

extension NSEvent {
    /// After the exchange: answers `mouseLocation` (calling this selector reaches the original).
    @objc class var mc_mappedMouseLocation: NSPoint {
        let real = self.mc_mappedMouseLocation
        guard MouseLocationMapping.anyActive, Thread.isMainThread else { return real }
        return MainActor.assumeIsolated { MouseLocationMapping.map(real) }
    }
}

/// What happened with a plugin scaled as a picture (to find out why it doesn't take a click):
/// the last events handed on, how often the plugin asked where the mouse is, the views and
/// their layers. Copied by "Copy diagnostics" in a plugin window's scaling menu.
@MainActor
enum PluginDiagnostics {
    private static var lines: [String] = []
    static var mouseLocationCalls = 0

    static func note(_ line: String) {
        lines.append(line)
        if lines.count > 40 { lines.removeFirst(lines.count - 40) }
    }

    /// The report for a view (the plugin's place): its views with frames, bounds and layers.
    static func report(for root: NSView?) -> String {
        var out = ["MasterChain plugin diagnostics", "mouseLocation asked (mapped): \(mouseLocationCalls)", "--- events"]
        out += lines
        out.append("--- views")
        func walk(_ view: NSView, _ depth: Int) {
            let layer = view.layer
            let indent = String(repeating: "  ", count: depth)
            out.append("\(indent)\(type(of: view)) frame \(view.frame) bounds \(view.bounds) flipped \(view.isFlipped) hidden \(view.isHidden)"
                       + (layer.map { " layer \(type(of: $0)) frame \($0.frame) bounds \($0.bounds) anchor \($0.anchorPoint) transform \($0.affineTransform()) sublayerT \(CATransform3DIsIdentity($0.sublayerTransform) ? "id" : "set")" } ?? ""))
            if depth < 8 { for sub in view.subviews { walk(sub, depth + 1) } }
        }
        if let root { walk(root, 0) }
        return out.joined(separator: "\n")
    }

    static func copy(for root: NSView?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report(for: root), forType: .string)
    }
}

/// A view with its origin at the top left.
final class TopLeftView: NSView {
    override var isFlipped: Bool { true }
}
