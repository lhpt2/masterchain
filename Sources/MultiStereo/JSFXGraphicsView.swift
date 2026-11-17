import AppKit
import CYSFX

/// Shows a JSFX plugin's `@gfx` output and forwards mouse and keyboard input to it.
///
/// ysfx draws into a BGRA frame buffer owned by this view. A timer runs `@gfx` at the rate the
/// plugin asks for; changed frames are shown as the layer's contents. Everything runs on the
/// main thread, as ysfx requires for its graphics functions.
final class JSFXGraphicsView: NSView {
    /// Returns the current node for the slot (it changes on reload or sample rate changes).
    private let nodeProvider: () -> JSFXNode?
    private var node: JSFXNode?

    private var pixels: UnsafeMutablePointer<UInt8>?
    private var pixelWidth = 0
    private var pixelHeight = 0
    private var scale: CGFloat = 1

    private var timer: Timer?
    private var lastRun: CFTimeInterval = 0
    /// `@gfx` can open a menu, which runs a nested event loop; don't re-enter it from the timer.
    private var isRunningGraphics = false
    private var mustRedraw = true

    // Input state, sent with every frame.
    private var mouseX: Int32 = 0
    private var mouseY: Int32 = 0
    private var mouseButtons: UInt32 = 0
    private var mods: UInt32 = 0
    private var wheel: Double = 0
    private var hwheel: Double = 0
    private var mouseInside = false
    private var trackingArea: NSTrackingArea?

    // Menu shown by `gfx_showmenu`.
    private var selectedMenuItem: Int32 = 0

    init(nodeProvider: @escaping () -> JSFXNode?) {
        self.nodeProvider = nodeProvider
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .topLeft
        layer?.magnificationFilter = .nearest
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        pixels?.deallocate()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        // 60 Hz tick; `@gfx` itself runs at the plugin's requested rate.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        window?.makeFirstResponder(self)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Rendering

    private func tick() {
        guard !isRunningGraphics, let window, window.occlusionState.contains(.visible) else { return }

        // Follow node changes (reload, sample rate change).
        let current = nodeProvider()
        if current !== node {
            node = current
            mustRedraw = true
            lastRun = 0
        }
        guard let node else {
            layer?.contents = nil
            return
        }

        let now = CACurrentMediaTime()
        guard now - lastRun >= 1.0 / Double(node.graphicsFrameRate) - 0.002 else { return }
        lastRun = now

        let newScale = node.graphicsWantsRetina ? (window.backingScaleFactor) : 1
        let width = max(1, Int(bounds.width * newScale))
        let height = max(1, Int(bounds.height * newScale))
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

        var config = ysfx_gfx_config_t()
        config.user_data = Unmanaged.passUnretained(self).toOpaque()
        config.pixel_width = UInt32(pixelWidth)
        config.pixel_height = UInt32(pixelHeight)
        config.pixel_stride = UInt32(pixelWidth * 4)
        config.pixels = pixels
        config.scale_factor = Double(scale)
        config.show_menu = { userData, spec, x, y in
            guard let userData, let spec else { return 0 }
            let view = Unmanaged<JSFXGraphicsView>.fromOpaque(userData).takeUnretainedValue()
            return MainActor.assumeIsolated { view.showMenu(spec: spec, x: x, y: y) }
        }
        config.set_cursor = { userData, cursor in
            guard let userData else { return }
            let view = Unmanaged<JSFXGraphicsView>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { view.setCursor(cursor) }
        }
        config.get_drop_file = { _, _ in nil }

        isRunningGraphics = true
        node.graphicsSetup(&config)
        node.graphicsUpdateMouse(mods: mods, x: mouseX, y: mouseY, buttons: mouseButtons, wheel: wheel, hwheel: hwheel)
        wheel = 0
        hwheel = 0
        node.graphicsSetWindowState(focused: window.isKeyWindow, visible: true, mouseOver: mouseInside)
        let changed = node.graphicsRun()
        isRunningGraphics = false

        if changed || mustRedraw {
            mustRedraw = false
            showFrame()
        }
    }

    private func showFrame() {
        guard let pixels, pixelWidth > 0, pixelHeight > 0 else { return }
        let byteCount = pixelWidth * pixelHeight * 4
        // ysfx writes BGRA in little-endian order; the alpha byte is ignored.
        let data = Data(bytes: pixels, count: byteCount) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: pixelWidth, height: pixelHeight,
                                  bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixelWidth * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                                           | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        layer?.contents = image
        CATransaction.commit()
    }

    // MARK: Mouse

    private func updateMouse(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseX = Int32((point.x * scale).rounded())
        mouseY = Int32((point.y * scale).rounded())
        mods = Self.translate(event.modifierFlags)
    }

    override func mouseEntered(with event: NSEvent) { mouseInside = true; updateMouse(event) }
    override func mouseExited(with event: NSEvent) { mouseInside = false }
    override func mouseMoved(with event: NSEvent) { updateMouse(event) }
    override func mouseDragged(with event: NSEvent) { updateMouse(event) }
    override func rightMouseDragged(with event: NSEvent) { updateMouse(event) }
    override func otherMouseDragged(with event: NSEvent) { updateMouse(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        updateMouse(event)
        mouseButtons |= UInt32(ysfx_button_left)
    }
    override func mouseUp(with event: NSEvent) {
        updateMouse(event)
        mouseButtons &= ~UInt32(ysfx_button_left)
    }
    override func rightMouseDown(with event: NSEvent) {
        updateMouse(event)
        mouseButtons |= UInt32(ysfx_button_right)
    }
    override func rightMouseUp(with event: NSEvent) {
        updateMouse(event)
        mouseButtons &= ~UInt32(ysfx_button_right)
    }
    override func otherMouseDown(with event: NSEvent) {
        updateMouse(event)
        mouseButtons |= UInt32(ysfx_button_middle)
    }
    override func otherMouseUp(with event: NSEvent) {
        updateMouse(event)
        mouseButtons &= ~UInt32(ysfx_button_middle)
    }

    override func scrollWheel(with event: NSEvent) {
        updateMouse(event)
        // ysfx wants wheel steps normalized to ±1; trackpads send many small precise deltas.
        let factor = event.hasPreciseScrollingDeltas ? 0.1 : 1
        wheel += Double(event.scrollingDeltaY) * factor
        hwheel += Double(event.scrollingDeltaX) * factor
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) { sendKey(event, press: true) }
    override func keyUp(with event: NSEvent) { sendKey(event, press: false) }

    override func flagsChanged(with event: NSEvent) {
        mods = Self.translate(event.modifierFlags)
    }

    private func sendKey(_ event: NSEvent, press: Bool) {
        guard let node, let key = Self.translateKey(event) else { return }
        mods = Self.translate(event.modifierFlags)
        node.graphicsAddKey(mods: mods, key: key, press: press)
    }

    /// Same mapping as ysfx's own plugin (JUCE): Control → ctrl, Command → super.
    static func translate(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.shift) { m |= UInt32(ysfx_mod_shift) }
        if flags.contains(.control) { m |= UInt32(ysfx_mod_ctrl) }
        if flags.contains(.option) { m |= UInt32(ysfx_mod_alt) }
        if flags.contains(.command) { m |= UInt32(ysfx_mod_super) }
        return m
    }

    static func translateKey(_ event: NSEvent) -> UInt32? {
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
        // Plain characters: the character without modifiers applied (like REAPER), lowercase.
        guard let scalar = (event.charactersIgnoringModifiers ?? event.characters)?.unicodeScalars.first else { return nil }
        return scalar.value
    }

    // MARK: Menu and cursor (called from inside @gfx)

    private func showMenu(spec: UnsafePointer<CChar>, x: Int32, y: Int32) -> Int32 {
        guard let parsed = ysfx_parse_menu(spec) else { return 0 }
        defer { ysfx_menu_free(parsed) }

        let root = NSMenu()
        root.autoenablesItems = false
        var stack = [root]
        for i in 0..<Int(parsed.pointee.insn_count) {
            let insn = parsed.pointee.insns[i]
            let name = insn.name.map { String(cString: $0) } ?? ""
            let flags = insn.item_flags
            switch insn.opcode {
            case ysfx_menu_item:
                let item = NSMenuItem(title: name, action: #selector(menuItemChosen(_:)), keyEquivalent: "")
                item.target = self
                item.tag = Int(insn.id)
                item.isEnabled = flags & UInt32(ysfx_menu_item_disabled.rawValue) == 0
                item.state = flags & UInt32(ysfx_menu_item_checked.rawValue) != 0 ? .on : .off
                stack.last?.addItem(item)
            case ysfx_menu_separator:
                stack.last?.addItem(.separator())
            case ysfx_menu_sub:
                let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
                item.isEnabled = flags & UInt32(ysfx_menu_item_disabled.rawValue) == 0
                item.state = flags & UInt32(ysfx_menu_item_checked.rawValue) != 0 ? .on : .off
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

        selectedMenuItem = 0
        let point = NSPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
        root.popUp(positioning: nil, at: point, in: self) // returns when the menu closes
        // The mouse button was released while the menu was open.
        mouseButtons = 0
        return selectedMenuItem
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        selectedMenuItem = Int32(sender.tag)
    }

    /// `gfx_setcursor` uses Windows cursor resource IDs.
    private func setCursor(_ id: Int32) {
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
        if mouseInside { cursor.set() }
    }
}

/// Window showing a JSFX plugin's graphics.
@MainActor
final class JSFXGraphicsWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let view: JSFXGraphicsView
    private let onClose: () -> Void

    init(title: String, size: (width: Int, height: Int), nodeProvider: @escaping () -> JSFXNode?, onClose: @escaping () -> Void) {
        let width = size.width > 0 ? size.width : 640
        let height = size.height > 0 ? size.height : 400
        view = JSFXGraphicsView(nodeProvider: nodeProvider)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        self.onClose = onClose
        super.init()
        window.title = title
        window.contentView = view
        window.contentMinSize = NSSize(width: 100, height: 60)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        view.stop()
        onClose()
    }
}
