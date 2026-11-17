import AppKit
import Combine
#if canImport(CYSFX)
import CYSFX
#else
// Mouse buttons as ysfx numbers them; without the JSFX host (minimal version) the graphics
// code is compiled but never runs.
private let ysfx_button_left = 1
private let ysfx_button_middle = 2
private let ysfx_button_right = 4
#endif
import MasterChainCore
import SwiftUI

/// Runs a JSFX plugin's `@gfx` code and provides the resulting image to any number of views.
///
/// There is one renderer per plugin slot, so the plugin's graphics can be shown in several
/// places at once (own window, effects editor, menu, rack) without the views fighting over the
/// canvas size. Views show the image scaled and map their input back to canvas coordinates.
/// Everything runs on the main thread, as ysfx requires for its graphics functions.
@MainActor
final class JSFXGraphicsRenderer: ObservableObject {
    /// Canvas size in points.
    @Published private(set) var size: CGSize
    // Not @Published: views get new frames directly, so SwiftUI doesn't re-render 30 times a second.
    private(set) var image: CGImage?

    /// Returns the current node for the slot (it changes on reload or sample rate changes).
    private let nodeProvider: () -> JSFXNode?
    private var node: JSFXNode?
    /// File of the plugin the canvas size belongs to; another plugin gets its own size.
    private var sizedForPath: String?

    private var pixels: UnsafeMutablePointer<UInt8>?
    private var pixelWidth = 0
    private var pixelHeight = 0
    private var scale: CGFloat = 1

    private let views = NSHashTable<JSFXGraphicsView>.weakObjects()
    /// The view that last received input; menus and cursors are shown there.
    private weak var activeView: JSFXGraphicsView?
    private var timer: Timer?
    private var lastRun: CFTimeInterval = 0
    /// `@gfx` can open a menu, which runs a nested event loop; don't re-enter it from the timer.
    private var isRunning = false
    private var mustRedraw = true

    // Input state in canvas pixels, sent with every frame.
    private var mouseX: Int32 = 0
    private var mouseY: Int32 = 0
    private var mouseButtons: UInt32 = 0
    private var mods: UInt32 = 0
    private var wheel: Double = 0
    private var hwheel: Double = 0
    private var mouseInside = false
    private var selectedMenuItem: Int32 = 0

    init(nodeProvider: @escaping () -> JSFXNode?) {
        self.nodeProvider = nodeProvider
        let node = nodeProvider()
        size = Self.preferredSize(of: node)
        sizedForPath = node?.path
    }

    /// The size a plugin asks for in its `@gfx` line, or 640×400 if it doesn't say.
    private static func preferredSize(of node: JSFXNode?) -> CGSize {
        let preferred: (width: Int, height: Int) = node?.preferredGraphicsSize ?? (0, 0)
        return CGSize(width: preferred.width > 0 ? preferred.width : 640,
                      height: preferred.height > 0 ? preferred.height : 400)
    }

    deinit {
        pixels?.deallocate()
    }

    /// Back to the size the plugin asks for (when its window stops resizing the canvas).
    func resetToPreferredSize() {
        resize(to: Self.preferredSize(of: node ?? nodeProvider()))
    }

    /// Changes the canvas size (the plugin's own window drives this when resized).
    func resize(to newSize: CGSize) {
        let s = CGSize(width: max(60, newSize.width.rounded()), height: max(40, newSize.height.rounded()))
        guard s != size else { return }
        size = s
        mustRedraw = true
    }

    // MARK: Views

    func attach(_ view: JSFXGraphicsView) {
        views.add(view)
        if timer == nil {
            // 60 Hz tick; `@gfx` itself runs at the plugin's requested rate.
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        mustRedraw = true
    }

    func detach(_ view: JSFXGraphicsView) {
        views.remove(view)
        if activeView === view { activeView = nil }
        if views.allObjects.isEmpty { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private var visibleViews: [JSFXGraphicsView] {
        views.allObjects.filter { view in
            guard let window = view.window else { return false }
            return window.isVisible && window.occlusionState.contains(.visible) && !view.isHiddenOrHasHiddenAncestor
        }
    }

    // MARK: Rendering

    private func tick() {
        guard !isRunning else { return }
        let visible = visibleViews
        guard !visible.isEmpty else { return }

        // Follow node changes (reload, sample rate change).
        let current = nodeProvider()
        if current !== node {
            node = current
            mustRedraw = true
            lastRun = 0
            // A different plugin in this slot gets the size it asks for (the same plugin,
            // reloaded, keeps the size the user chose).
            if let current, current.path != sizedForPath {
                sizedForPath = current.path
                size = Self.preferredSize(of: current)
            }
            // Don't show the previous plugin's picture until the new one has drawn.
            pixels?.update(repeating: 0, count: pixelWidth * pixelHeight * 4)
        }
        guard let node else {
            image = nil
            return
        }

        let now = CACurrentMediaTime()
        guard now - lastRun >= 1.0 / Double(node.graphicsFrameRate) - 0.002 else { return }
        lastRun = now

        let backingScale = visible.compactMap { $0.window?.backingScaleFactor }.max() ?? 1
        let newScale = node.graphicsWantsRetina ? backingScale : 1
        let width = max(1, Int(size.width * newScale))
        let height = max(1, Int(size.height * newScale))
        if width != pixelWidth || height != pixelHeight || newScale != scale {
            pixels?.deallocate()
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: width * height * 4)
            p.initialize(repeating: 0, count: width * height * 4)
            pixels = p
            pixelWidth = width
            pixelHeight = height
            scale = newScale
            mustRedraw = true
        }

        #if canImport(CYSFX)
        var config = ysfx_gfx_config_t()
        config.user_data = Unmanaged.passUnretained(self).toOpaque()
        config.pixel_width = UInt32(pixelWidth)
        config.pixel_height = UInt32(pixelHeight)
        config.pixel_stride = UInt32(pixelWidth * 4)
        config.pixels = pixels
        config.scale_factor = Double(scale)
        config.show_menu = { userData, spec, x, y in
            guard let userData, let spec else { return 0 }
            let renderer = Unmanaged<JSFXGraphicsRenderer>.fromOpaque(userData).takeUnretainedValue()
            return MainActor.assumeIsolated { renderer.showMenu(spec: spec, x: x, y: y) }
        }
        config.set_cursor = { userData, cursor in
            guard let userData else { return }
            let renderer = Unmanaged<JSFXGraphicsRenderer>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { renderer.activeView?.setPluginCursor(cursor) }
        }
        config.get_drop_file = { _, _ in nil }

        let focused = visible.contains { $0.window?.isKeyWindow == true && $0.window?.firstResponder === $0 }

        isRunning = true
        node.graphicsSetup(&config)
        #else
        let focused = false
        isRunning = true
        #endif
        node.graphicsUpdateMouse(mods: mods, x: mouseX, y: mouseY, buttons: mouseButtons, wheel: wheel, hwheel: hwheel)
        wheel = 0
        hwheel = 0
        node.graphicsSetWindowState(focused: focused, visible: true, mouseOver: mouseInside)
        let changed = node.graphicsRun()
        isRunning = false

        if changed || mustRedraw {
            mustRedraw = false
            image = makeImage()
            for view in views.allObjects { view.show(image) }
        }
    }

    private func makeImage() -> CGImage? {
        guard let pixels, pixelWidth > 0, pixelHeight > 0 else { return nil }
        // ysfx writes BGRA in little-endian order; the alpha byte is ignored.
        let data = Data(bytes: pixels, count: pixelWidth * pixelHeight * 4) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: pixelWidth, height: pixelHeight,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixelWidth * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                                | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Input (canvas points from the views)

    func mouseMoved(to point: CGPoint, flags: NSEvent.ModifierFlags, from view: JSFXGraphicsView) {
        activeView = view
        mouseX = Int32((point.x * scale).rounded())
        mouseY = Int32((point.y * scale).rounded())
        mods = Self.translate(flags)
    }

    func setButton(_ button: Int, down: Bool) {
        let bit = UInt32(button)
        if down { mouseButtons |= bit } else { mouseButtons &= ~bit }
    }

    func scroll(dx: Double, dy: Double) {
        wheel += dy
        hwheel += dx
    }

    func setHover(_ inside: Bool, from view: JSFXGraphicsView) {
        if inside { activeView = view }
        if inside || activeView === view { mouseInside = inside }
    }

    func key(_ event: NSEvent, press: Bool) {
        guard let node, let key = Self.translateKey(event) else { return }
        mods = Self.translate(event.modifierFlags)
        node.graphicsAddKey(mods: mods, key: key, press: press)
    }

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        mods = Self.translate(flags)
    }

    /// Same mapping as ysfx's own plugin (JUCE): Control → ctrl, Command → super.
    static func translate(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        #if canImport(CYSFX)
        if flags.contains(.shift) { m |= UInt32(ysfx_mod_shift) }
        if flags.contains(.control) { m |= UInt32(ysfx_mod_ctrl) }
        if flags.contains(.option) { m |= UInt32(ysfx_mod_alt) }
        if flags.contains(.command) { m |= UInt32(ysfx_mod_super) }
        #endif
        return m
    }

    static func translateKey(_ event: NSEvent) -> UInt32? {
        #if canImport(CYSFX)
        if let special = event.specialKey {
            switch special {
            case .leftArrow: return UInt32(ysfx_key_left)
            case .rightArrow: return UInt32(ysfx_key_right)
            case .upArrow: return UInt32(ysfx_key_up)
            case .downArrow: return UInt32(ysfx_key_down)
            case .pageUp: return UInt32(ysfx_key_page_up)
            case .pageDown: return UInt32(ysfx_key_page_down)
            case .home: return UInt32(ysfx_key_home)
            case .end: return UInt32(ysfx_key_end)
            case .insert, .help: return UInt32(ysfx_key_insert)
            case .delete, .backspace: return UInt32(ysfx_key_backspace)
            case .deleteForward: return UInt32(ysfx_key_delete)
            case .carriageReturn, .enter, .newline: return 13
            case .tab: return 9
            case .f1: return UInt32(ysfx_key_f1)
            case .f2: return UInt32(ysfx_key_f2)
            case .f3: return UInt32(ysfx_key_f3)
            case .f4: return UInt32(ysfx_key_f4)
            case .f5: return UInt32(ysfx_key_f5)
            case .f6: return UInt32(ysfx_key_f6)
            case .f7: return UInt32(ysfx_key_f7)
            case .f8: return UInt32(ysfx_key_f8)
            case .f9: return UInt32(ysfx_key_f9)
            case .f10: return UInt32(ysfx_key_f10)
            case .f11: return UInt32(ysfx_key_f11)
            case .f12: return UInt32(ysfx_key_f12)
            default: break
            }
        }
        if event.keyCode == 53 { return UInt32(ysfx_key_escape) }
        #endif
        // Plain characters: the character without modifiers applied (like REAPER).
        guard let scalar = (event.charactersIgnoringModifiers ?? event.characters)?.unicodeScalars.first else { return nil }
        return scalar.value
    }

    // MARK: Menu (called from inside @gfx)

    private func showMenu(spec: UnsafePointer<CChar>, x: Int32, y: Int32) -> Int32 {
        #if canImport(CYSFX)
        guard let view = activeView ?? views.allObjects.first, let parsed = ysfx_parse_menu(spec) else { return 0 }
        defer { ysfx_menu_free(parsed) }

        let root = NSMenu()
        root.autoenablesItems = false
        var stack = [root]
        for i in 0..<Int(parsed.pointee.insn_count) {
            let insn = parsed.pointee.insns[i]
            let name = insn.name.map { String(cString: $0) } ?? ""
            let disabled = insn.item_flags & UInt32(ysfx_menu_item_disabled.rawValue) != 0
            let checked = insn.item_flags & UInt32(ysfx_menu_item_checked.rawValue) != 0
            switch insn.opcode {
            case ysfx_menu_item:
                let item = NSMenuItem(title: name, action: #selector(MenuTarget.chosen(_:)), keyEquivalent: "")
                item.target = MenuTarget.shared
                item.tag = Int(insn.id)
                item.isEnabled = !disabled
                item.state = checked ? .on : .off
                stack.last?.addItem(item)
            case ysfx_menu_separator:
                stack.last?.addItem(.separator())
            case ysfx_menu_sub:
                let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                item.isEnabled = !disabled
                item.state = checked ? .on : .off
                let sub = NSMenu(title: name)
                sub.autoenablesItems = false
                item.submenu = sub
                stack.last?.addItem(item)
                stack.append(sub)
            case ysfx_menu_endsub:
                if stack.count > 1 { stack.removeLast() }
            default:
                break
            }
        }

        MenuTarget.shared.selected = 0
        let canvasPoint = CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
        root.popUp(positioning: nil, at: view.viewPoint(fromCanvas: canvasPoint), in: view) // returns when closed
        // The mouse button was released while the menu was open.
        mouseButtons = 0
        return MenuTarget.shared.selected
        #else
        return 0
        #endif
    }

    /// Receives the chosen menu item (NSMenuItem needs an Objective-C target).
    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()
        var selected: Int32 = 0
        @objc func chosen(_ sender: NSMenuItem) { selected = Int32(sender.tag) }
    }
}

/// Shows a renderer's image (scaled to fit, keeping the aspect ratio) and forwards input to it.
final class JSFXGraphicsView: NSView {
    let renderer: JSFXGraphicsRenderer
    /// When set (plugin window with "plugin follows window size"), the view's size is the
    /// canvas size; otherwise the view only scales the image (zoom).
    var drivesCanvasSize: Bool {
        didSet {
            guard drivesCanvasSize, !oldValue else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.drivesCanvasSize else { return }
                    self.renderer.resize(to: self.bounds.size)
                }
            }
        }
    }
    private var trackingArea: NSTrackingArea?

    init(renderer: JSFXGraphicsRenderer, drivesCanvasSize: Bool) {
        self.renderer = renderer
        self.drivesCanvasSize = drivesCanvasSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        show(renderer.image)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { renderer.attach(self) } else { renderer.detach(self) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard drivesCanvasSize else { return }
        // Not during the layout pass that is resizing us: the new canvas size may resize the
        // window, and resizing a window from inside its own layout crashes AppKit.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.drivesCanvasSize else { return }
                self.renderer.resize(to: self.bounds.size)
            }
        }
    }

    func show(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        // Letterboxing around the plugin (when its aspect ratio doesn't match): black, or
        // see-through on glass windows.
        layer?.backgroundColor = UserDefaults.standard.bool(forKey: WindowGlass.defaultsKey)
            ? NSColor.clear.cgColor : NSColor.black.cgColor
        CATransaction.commit()
    }

    // MARK: Coordinates

    /// Where the canvas is drawn inside the view (aspect fit).
    private var canvasRect: CGRect {
        let canvas = renderer.size
        guard canvas.width > 0, canvas.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let factor = min(bounds.width / canvas.width, bounds.height / canvas.height)
        let size = CGSize(width: canvas.width * factor, height: canvas.height * factor)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func canvasPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let rect = canvasRect
        let canvas = renderer.size
        return CGPoint(x: (p.x - rect.minX) * canvas.width / max(rect.width, 1),
                       y: (p.y - rect.minY) * canvas.height / max(rect.height, 1))
    }

    func viewPoint(fromCanvas point: CGPoint) -> CGPoint {
        let rect = canvasRect
        let canvas = renderer.size
        return CGPoint(x: rect.minX + point.x * rect.width / max(canvas.width, 1),
                       y: rect.minY + point.y * rect.height / max(canvas.height, 1))
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func move(_ event: NSEvent) {
        renderer.mouseMoved(to: canvasPoint(event), flags: event.modifierFlags, from: self)
    }

    override func mouseEntered(with event: NSEvent) { renderer.setHover(true, from: self); move(event) }
    override func mouseExited(with event: NSEvent) { renderer.setHover(false, from: self) }
    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        move(event)
        renderer.setButton(ysfx_button_left, down: true)
    }
    override func mouseUp(with event: NSEvent) { move(event); renderer.setButton(ysfx_button_left, down: false) }
    override func rightMouseDown(with event: NSEvent) { move(event); renderer.setButton(ysfx_button_right, down: true) }
    override func rightMouseUp(with event: NSEvent) { move(event); renderer.setButton(ysfx_button_right, down: false) }
    override func otherMouseDown(with event: NSEvent) { move(event); renderer.setButton(ysfx_button_middle, down: true) }
    override func otherMouseUp(with event: NSEvent) { move(event); renderer.setButton(ysfx_button_middle, down: false) }

    override func scrollWheel(with event: NSEvent) {
        move(event)
        // ysfx wants wheel steps normalized to ±1; trackpads send many small precise deltas.
        let factor = event.hasPreciseScrollingDeltas ? 0.1 : 1
        renderer.scroll(dx: Double(event.scrollingDeltaX) * factor, dy: Double(event.scrollingDeltaY) * factor)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) { renderer.key(event, press: true) }
    override func keyUp(with event: NSEvent) { renderer.key(event, press: false) }
    override func flagsChanged(with event: NSEvent) { renderer.modifiersChanged(event.modifierFlags) }

    /// `gfx_setcursor` uses Windows cursor resource IDs.
    func setPluginCursor(_ id: Int32) {
        let cursor: NSCursor
        switch id {
        case 32513: cursor = .iBeam
        case 32515: cursor = .crosshair
        case 32644: cursor = .resizeLeftRight
        case 32645: cursor = .resizeUpDown
        case 32646: cursor = .openHand
        case 32648: cursor = .operationNotAllowed
        case 32649: cursor = .pointingHand
        default: cursor = .arrow
        }
        cursor.set()
    }
}

/// Embeds a plugin's graphics in SwiftUI (effects editor, menu, rack).
struct JSFXGraphicsEmbed: NSViewRepresentable {
    let renderer: JSFXGraphicsRenderer

    func makeNSView(context: Context) -> JSFXGraphicsView {
        JSFXGraphicsView(renderer: renderer, drivesCanvasSize: false)
    }

    func updateNSView(_ view: JSFXGraphicsView, context: Context) {}
}

/// Embedded graphics with the canvas's aspect ratio, horizontally centered.
struct JSFXGraphicsPanel<Corner: View>: View {
    @ObservedObject var renderer: JSFXGraphicsRenderer
    var maxHeight: CGFloat
    /// `nil`: fit into the available width (up to `maxHeight`). `0`: fill the available width
    /// (any height). Otherwise a fixed zoom of the plugin's canvas (1 = its own size); wider
    /// than the space available scrolls sideways.
    var zoom: Double?
    /// Reports the width the graphics are shown at.
    var onDisplayedWidth: ((CGFloat) -> Void)?
    /// Shown at the bottom-right corner of the graphics (e.g. a resize handle).
    let corner: () -> Corner

    init(renderer: JSFXGraphicsRenderer, maxHeight: CGFloat, zoom: Double? = nil,
         onDisplayedWidth: ((CGFloat) -> Void)? = nil, @ViewBuilder corner: @escaping () -> Corner) {
        self.renderer = renderer
        self.maxHeight = maxHeight
        self.zoom = zoom
        self.onDisplayedWidth = onDisplayedWidth
        self.corner = corner
    }

    var body: some View {
        if zoom == 0 {
            graphics
                .aspectRatio(renderer.size.width / max(renderer.size.height, 1), contentMode: .fit)
                .frame(maxWidth: .infinity)
        } else if let zoom {
            let width = renderer.size.width * zoom
            let height = renderer.size.height * zoom
            GeometryReader { geo in
                ScrollView(.horizontal) {
                    graphics
                        .frame(width: width, height: height)
                        // At least as wide as the space available, so narrower graphics are centered.
                        .frame(width: max(width, geo.size.width), height: height)
                }
            }
            .frame(height: height + 2)
        } else {
            graphics
                .aspectRatio(renderer.size.width / max(renderer.size.height, 1), contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: maxHeight)
        }
    }

    private var graphics: some View {
        JSFXGraphicsEmbed(renderer: renderer)
            .id(ObjectIdentifier(renderer)) // new renderer (e.g. after reload) → new view
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) { corner() }
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onDisplayedWidth?(geo.size.width) }
                    .onChange(of: geo.size.width) { onDisplayedWidth?(geo.size.width) }
            })
    }
}

extension JSFXGraphicsPanel where Corner == EmptyView {
    init(renderer: JSFXGraphicsRenderer, maxHeight: CGFloat, zoom: Double? = nil) {
        self.init(renderer: renderer, maxHeight: maxHeight, zoom: zoom, onDisplayedWidth: nil) { EmptyView() }
    }
}

/// What a plugin window shows: its placement and whether the gain staging strips are visible.
@MainActor
final class PluginWindowState: ObservableObject {
    @Published var placement: RackPlacement
    @Published var showGainStaging: Bool
    /// The plugin gets the window's size (for plugins with resizable interfaces); otherwise
    /// resizing the window zooms the plugin.
    @Published var reflow: Bool
    /// Whether the window offers the reflow switch (plugin windows; not the EQ).
    let offersReflow: Bool
    init(placement: RackPlacement, showGainStaging: Bool, reflow: Bool = false, offersReflow: Bool = false) {
        self.placement = placement
        self.showGainStaging = showGainStaging
        self.reflow = reflow
        self.offersReflow = offersReflow
    }
}

/// Buttons in a plugin window's title bar: gain staging strips, and the placement
/// (window / always on top / on desktop).
struct PluginWindowAccessory: View {
    @ObservedObject var state: PluginWindowState
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if state.offersReflow {
                Toggle(isOn: $state.reflow) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Plugin follows the window size (for plugins with resizable interfaces). Off: resizing the window zooms the plugin, and the other views keep its own size.")
            }
            Toggle(isOn: $state.showGainStaging) {
                Image(systemName: "dial.medium")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show gain staging: input/output gain, meters and Match, left and right of the plugin")
            Picker("Placement", selection: $state.placement) {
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
            Button(action: onHide) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.borderless)
            .help("Hide these buttons in all plugin windows (show them again in the menu)")
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// Plugin window content: the plugin's graphics, with gain staging strips left and right on
/// request. Laid out by hand (not by SwiftUI), so the strips always have their fixed width and
/// the plugin gets exactly the rest – the plugin's view size is its canvas size.
final class PluginWindowContentView: NSView {
    let graphics: JSFXGraphicsView
    private let left: NSView
    private let right: NSView

    static let stripWidth = GainStagingSideStrip.width

    var showStrips: Bool {
        didSet {
            guard showStrips != oldValue else { return }
            left.isHidden = !showStrips
            right.isHidden = !showStrips
            layoutParts()
        }
    }

    init(renderer: JSFXGraphicsRenderer, slotID: UUID, model: RouterModel, showStrips: Bool, reflow: Bool) {
        graphics = JSFXGraphicsView(renderer: renderer, drivesCanvasSize: reflow)
        let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environmentObject(model))
        let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environmentObject(model))
        // These views get their frame from us; they must not try to size the window.
        leftHost.sizingOptions = []
        rightHost.sizingOptions = []
        left = leftHost
        right = rightHost
        self.showStrips = showStrips
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(left)
        addSubview(graphics)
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
        let strip = showStrips ? Self.stripWidth : 0
        let height = bounds.height
        left.frame = NSRect(x: 0, y: 0, width: strip, height: height)
        right.frame = NSRect(x: max(bounds.width - strip, strip), y: 0, width: strip, height: height)
        let graphicsFrame = NSRect(x: strip, y: 0, width: max(bounds.width - 2 * strip, 1), height: height)
        if graphics.frame != graphicsFrame { graphics.frame = graphicsFrame }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Thin separators between the strips and the plugin.
        guard showStrips else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: Self.stripWidth - 1, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: bounds.width - Self.stripWidth, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// Window showing a JSFX plugin's graphics; resizing it resizes the plugin's canvas.
@MainActor
final class JSFXGraphicsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void
    private var sizeObserver: AnyCancellable?
    private var stateObservers: [AnyCancellable] = []
    private let state: PluginWindowState
    private let accessory: NSTitlebarAccessoryViewController
    /// Width the gain staging strips add to the window (both sides).
    private static let stripsWidth = 2 * PluginWindowContentView.stripWidth
    private let content: PluginWindowContentView
    private let renderer: JSFXGraphicsRenderer

    init(title: String, renderer: JSFXGraphicsRenderer, slotID: UUID, model: RouterModel,
         placement: RackPlacement, showPlacementControls: Bool, showGainStaging: Bool, reflow: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onReflowChange: @escaping (Bool) -> Void,
         onHidePlacementControls: @escaping () -> Void,
         onClose: @escaping () -> Void) {
        state = PluginWindowState(placement: placement, showGainStaging: showGainStaging, reflow: reflow, offersReflow: true)
        let extra = showGainStaging ? Self.stripsWidth : 0
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: renderer.size.width + extra, height: renderer.size.height),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        self.onClose = onClose
        accessory = NSTitlebarAccessoryViewController()
        content = PluginWindowContentView(renderer: renderer, slotID: slotID, model: model, showStrips: showGainStaging, reflow: reflow)
        self.renderer = renderer
        super.init()
        window.title = title
        // The window decides the size; the plugin's canvas follows it.
        window.contentView = content
        window.contentMinSize = NSSize(width: 100, height: 60)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, onHide: onHidePlacementControls))
        bar.frame.size = bar.fittingSize
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        accessory.isHidden = !showPlacementControls
        window.addTitlebarAccessoryViewController(accessory)

        // Window tinted in the color of the plugin's outputs (follows color changes and moves).
        let tint = { [weak self, weak model] in
            guard let self, let model else { return }
            PairWindowTint.apply(model.locateSlot(slotID).flatMap { model.pairColor($0.pair) }, to: self.window, style: .strong)
        }
        stateObservers.append(model.objectWillChange.sink { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { tint() } }
        })
        tint()

        // Which outputs the plugin is on, in their color (follows moves between pairs).
        let badge = NSHostingView(rootView: PluginPairBadge(slotID: slotID).environmentObject(model))
        badge.frame.size = NSSize(width: 70, height: 28)
        let badgeAccessory = NSTitlebarAccessoryViewController()
        badgeAccessory.view = badge
        badgeAccessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(badgeAccessory)
        placement.apply(to: window)

        stateObservers.append(state.$placement.dropFirst().removeDuplicates().sink { [weak self] placement in
            MainActor.assumeIsolated {
                guard let self else { return }
                placement.apply(to: self.window)
                onPlacementChange(placement)
                self.onChange?()
            }
        })
        stateObservers.append(state.$reflow.dropFirst().removeDuplicates().sink { [weak self] reflow in
            onReflowChange(reflow)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.content.graphics.drivesCanvasSize = reflow
                    // Back to the plugin's own size (the window is resized to fit it).
                    if !reflow { self.renderer.resetToPreferredSize() }
                    self.onChange?()
                }
            }
        })
        stateObservers.append(state.$showGainStaging.dropFirst().removeDuplicates().sink { [weak self] show in
            onGainStagingChange(show)
            // After the click has been handled and SwiftUI has updated the content: changing the
            // window's frame from inside a SwiftUI update or layout pass crashes AppKit.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.content.showStrips != show else { return }
                    // Widen or narrow the window by the strips, so the plugin keeps its size.
                    let canvasWidth = self.content.graphics.frame.width
                    self.content.showStrips = show
                    var frame = self.window.frame
                    let contentWidth = canvasWidth + (show ? Self.stripsWidth : 0)
                    let delta = contentWidth - self.window.contentRect(forFrameRect: frame).width
                    frame.origin.x -= delta / 2
                    frame.size.width += delta
                    self.window.setFrame(frame, display: true, animate: false)
                    self.onChange?()
                }
            }
        })

        // Follow canvas size changes that don't come from this window (e.g. another plugin
        // loaded into the slot). Resizes by the user land here too, but then nothing changes.
        sizeObserver = renderer.$size
            .removeDuplicates()
            .sink { [weak self] _ in
                // Deferred for the same reason: never resize the window inside a layout pass.
                // `fit` reads the size when it runs, so a restored frame isn't undone by an older value.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.fitToCanvas() } }
            }
    }

    func setTitle(_ title: String) {
        if window.title != title { window.title = title }
    }

    func setPlacementControlsVisible(_ visible: Bool) {
        accessory.isHidden = !visible
    }

    /// Position, size and options of this window, to save with a chain.
    var windowState: ChainPreset.WindowState {
        let frame = window.frame
        return ChainPreset.WindowState(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height,
                                       placement: state.placement.rawValue, showsGainStaging: state.showGainStaging)
    }

    /// Puts the window at a saved frame (centered instead if that is on no connected screen),
    /// and gives the plugin the canvas size that frame leaves for it.
    func restoreFrame(_ frame: NSRect) {
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
        if visible {
            window.setFrame(frame, display: true)
        } else {
            window.setContentSize(window.contentRect(forFrameRect: frame).size)
            window.center()
        }
        // With "plugin follows window size", the restored frame sets the canvas; otherwise the
        // plugin keeps its own size and the window zooms it.
        if state.reflow {
            content.layoutSubtreeIfNeeded()
            renderer.resize(to: content.graphics.frame.size)
        }
    }

    private func fitToCanvas() {
        fit(to: renderer.size)
    }

    private func fit(to canvas: CGSize) {
        // While the user drags the window edge, the window leads and the canvas follows.
        guard !window.inLiveResize else { return }
        let size = CGSize(width: canvas.width + (content.showStrips ? Self.stripsWidth : 0), height: canvas.height)
        let current = window.contentRect(forFrameRect: window.frame).size
        guard abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { return }
        // Keep the top-left corner in place.
        let top = window.frame.maxY
        window.setContentSize(size)
        var frame = window.frame
        frame.origin.y = top - frame.height
        window.setFrame(frame, display: true)
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    /// Called when position, size, placement or gain staging changed (to remember open windows).
    var onChange: (() -> Void)?

    func windowDidMove(_ notification: Notification) { onChange?() }
    func windowDidEndLiveResize(_ notification: Notification) { onChange?() }
}
