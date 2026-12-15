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
        /// Title bar buttons, badge, tint, placement – the same in every plugin window.
        private var chrome: PluginWindowChrome?
        private var timer: Timer?
        /// The size last set by us (window resizes we make ourselves aren't passed back).
        private var settingSize = false
        var onChange: (() -> Void)?

        init?(title: String, node: CLAPNode, slotID: UUID, model: RouterModel, placement: RackPlacement,
              showPlacementControls: Bool = true, showGainStaging: Bool,
              onPlacementChange: @escaping (RackPlacement) -> Void, onGainStagingChange: @escaping (Bool) -> Void,
              onHidePlacementControls: @escaping () -> Void = {},
              onClose: @escaping () -> Void, error: inout String?)
        {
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
            window.delegate = self

            // The plugin's interface into our view.
            switch node.openGUI(in: host) {
            case let .success(size):
                // Plugins of a fixed size are scaled (see `CLAPWindowContentView.scalesPlugin`).
                window.styleMask.insert(.resizable)
                content.scalesPlugin = !node.guiCanResize
                setContentSize(size)
            case let .failure(message):
                error = message.message
                return nil
            }
            window.center()

            chrome = PluginWindowChrome(window: window, state: state, slotID: slotID, model: model,
                                        showPlacementControls: showPlacementControls,
                                        onHidePlacementControls: onHidePlacementControls,
                                        onPlacementChange: onPlacementChange,
                                        onChange: { [weak self] in self?.onChange?() })

            // A minimal title bar lets the content reach under it: the plugin stays below it.
            content.onTopInsetChange = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refit() } }
            }

            observers.append(state.$showGainStaging.dropFirst().removeDuplicates().sink { [weak self] show in
                onGainStagingChange(show)
                // Deferred: never resize a window from inside a SwiftUI update.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.content.showStrips = show
                        self.refit(keepingCenter: true)
                        self.onChange?()
                    }
                }
            })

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
        private func setContentSize(_ size: CGSize, keepingCenter: Bool = false) {
            settingSize = true
            content.pluginSize = size
            let top = content.safeAreaInsets.top
            window.setPluginContentSize(NSSize(width: size.width + content.stripsWidth, height: size.height + top),
                                        keepingCenter: keepingCenter)
            // Resizable plugins down to a quarter of this size (the plugin adjusts it to what it
            // can be); scaled ones down to half, keeping their proportions.
            if node.guiCanResize {
                window.contentMinSize = NSSize(width: max(size.width / 4, 80) + content.stripsWidth, height: max(size.height / 4, 60) + top)
            } else {
                window.contentMinSize = NSSize(width: size.width / 2 + content.stripsWidth, height: size.height / 2 + top)
                window.contentAspectRatio = NSSize(width: size.width + content.stripsWidth, height: size.height + top)
            }
            settingSize = false
        }

        /// The window around the plugin's size again (the strips or the title bar changed).
        private func refit(keepingCenter: Bool = false) {
            setContentSize(content.pluginSize, keepingCenter: keepingCenter)
        }

        /// The user resized the window: the plugin gets the size (adjusted to what it can be).
        func windowDidResize(_: Notification) {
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

        /// Whether the plugin's interface was put in again once the window was on screen.
        private var embeddedOnScreen = false

        func show() {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            guard !embeddedOnScreen else { return }
            embeddedOnScreen = true
            // Plugins drawing with OpenGL (DPF, e.g. Dragonfly) take the screen's scale and their
            // surface when put into the window; before it is on screen (and laid out) they get
            // them wrong and draw twice as large, showing only a corner. So: once more, now.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.embedAgain() }
            }
        }

        private func embedAgain() {
            content.layoutSubtreeIfNeeded()
            node.closeGUI()
            switch node.openGUI(in: host) {
            case let .success(size):
                setContentSize(size)
            case .failure:
                break
            }
            fixOpenGLSurfaces(in: host)
            CLAPGUIDiagnostics.write(host: host, window: window, plugin: node.name)
        }

        /// OpenGL plugin views (DPF's) on Retina screens: the surface at the screen's resolution,
        /// as their drawing (at the screen's scale) expects; else they draw twice as large.
        private func fixOpenGLSurfaces(in view: NSView) {
            for sub in view.subviews {
                // NSOpenGLView by name: its API is deprecated, the plugins still use it.
                if let best = OpenGLView.bestResolution(sub), !best {
                    sub.setValue(true, forKey: OpenGLView.bestResolutionKey)
                    sub.perform(NSSelectorFromString("reshape"))
                }
                sub.layer?.contentsScale = window.backingScaleFactor
                sub.needsDisplay = true
                fixOpenGLSurfaces(in: sub)
            }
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

        func restoreFrame(_ frame: NSRect) {
            // The position; the size too if the plugin can take it (else it is the plugin's own).
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
            if node.guiCanResize {
                let outer = window.contentRect(forFrameRect: frame).size
                let size = NSSize(width: max(outer.width - content.stripsWidth, 50), height: max(outer.height - content.safeAreaInsets.top, 50))
                if let taken = node.setGUISize(size) {
                    setContentSize(taken)
                }
            }
            if visible {
                window.setFrameOrigin(frame.origin)
            }
        }

        func windowWillClose(_: Notification) {
            timer?.invalidate()
            timer = nil
            node.closeGUI()
            onClose()
        }

        func windowDidMove(_: Notification) {
            onChange?()
        }

        func windowDidEndLiveResize(_: Notification) {
            onChange?()
        }
    }

    /// A CLAP window's content: the gain staging strips left and right (when shown), the plugin's
    /// interface between them at its own size (laid out by hand, like the Audio Unit windows).
    final class CLAPWindowContentView: NSView {
        private let host: NSView
        private let left: NSView
        private let right: NSView
        /// The plugin interface's size (the window is made around it).
        var pluginSize = NSSize(width: 400, height: 300) {
            didSet { layoutParts() }
        }

        /// A plugin of a fixed size: shown scaled to the room it has (its view's bounds stay its
        /// own size, AppKit scales drawing and mouse positions).
        var scalesPlugin = false {
            didSet { layoutParts() }
        }

        var showStrips: Bool {
            didSet {
                left.isHidden = !showStrips
                right.isHidden = !showStrips
                layoutParts()
            }
        }

        var stripsWidth: CGFloat {
            showStrips ? 2 * GainStagingSideStrip.width : 0
        }

        /// Called when the room the title bar takes changed (minimal title bar on or off).
        var onTopInsetChange: (() -> Void)?
        private var lastTopInset: CGFloat?

        init(host: NSView, slotID: UUID, model: RouterModel, showStrips: Bool) {
            self.host = host
            let leftHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .input).environment(model))
            let rightHost = NSHostingView(rootView: GainStagingSideStrip(slotID: slotID, side: .output).environment(model))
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

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used")
        }

        override var isFlipped: Bool {
            true
        }

        override func resizeSubviews(withOldSize _: NSSize) {
            layoutParts()
        }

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
            if scalesPlugin, pluginSize.width > 0, pluginSize.height > 0 {
                host.bounds = NSRect(origin: .zero, size: pluginSize)
            }
            let top = safeAreaInsets.top
            if abs((lastTopInset ?? 0) - top) > 0.5 {
                onTopInsetChange?()
            }
            lastTopInset = top
        }
    }

    /// The view a CLAP plugin's interface is put into (top-left origin, like the plugins expect).
    final class FlippedView: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// An OpenGL view (NSOpenGLView, deprecated but what OpenGL plugins use), reached by name.
    enum OpenGLView {
        static let bestResolutionKey = "wantsBestResolutionOpenGLSurface"
        private static let viewClass: AnyClass? = NSClassFromString("NSOpenGLView")

        /// Whether its surface is at the screen's resolution; nil if it isn't an OpenGL view.
        static func bestResolution(_ view: NSView) -> Bool? {
            guard let viewClass, view.isKind(of: viewClass) else { return nil }
            return view.value(forKey: bestResolutionKey) as? Bool
        }
    }

    /// What a CLAP plugin's interface looks like inside our window – its views, sizes, scales –
    /// written to ~/Library/Logs/MasterChain/clap-gui.log (to find out why one draws wrong).
    @MainActor
    enum CLAPGUIDiagnostics {
        static func write(host: NSView, window: NSWindow, plugin: String) {
            var lines = ["--- \(Date()) \(plugin)",
                         "window backingScale=\(window.backingScaleFactor) screen=\(window.screen?.backingScaleFactor ?? 0) contentLayer=\(window.contentView?.layer != nil)"]
            func walk(_ view: NSView, _ depth: Int) {
                var line = String(repeating: "  ", count: depth) + "\(type(of: view)) frame=\(view.frame) bounds=\(view.bounds)"
                line += " backing=\(view.convertToBacking(view.bounds).size) flipped=\(view.isFlipped)"
                line += " layer=\(view.layer.map { "\(type(of: $0)) scale=\($0.contentsScale)" } ?? "none")"
                if let best = OpenGLView.bestResolution(view) {
                    line += " bestResolution=\(best)"
                }
                lines.append(line)
                view.subviews.forEach { walk($0, depth + 1) }
            }
            walk(host, 0)
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MasterChain", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("clap-gui.log")
            let text = lines.joined(separator: "\n") + "\n"
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: url)
            }
        }
    }
#endif
