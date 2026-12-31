#if CLAP
    import AppKit
    import Combine
    import MasterChainCore
    import MasterChainModel
    import SwiftUI

    /// A CLAP effect's own window: the plugin's interface embedded into it (CLAP's Cocoa window
    /// API), at the size the plugin wants; resizable if the plugin allows it, and following the
    /// plugin when it resizes itself. The window, its chrome, closing and gain staging are the
    /// shared ones of `PluginWindowController`.
    @MainActor
    final class CLAPWindowController: PluginWindowController {
        /// The instance it shows.
        let node: CLAPNode
        override var shows: EffectWindowContent {
            .clap(node)
        }
        /// The plugin's interface in the middle, the gain staging strips left and right.
        private let host: FlippedView
        private let content: CLAPWindowContentView
        private var timer: Timer?
        /// The size last set by us (window resizes we make ourselves aren't passed back).
        private var settingSize = false

        init?(title: String, node: CLAPNode, slotID: UUID, model: RouterModel, placement: RackPlacement,
              showPlacementControls: Bool = true, showGainStaging: Bool,
              onPlacementChange: @escaping (RackPlacement) -> Void, onGainStagingChange: @escaping (Bool) -> Void,
              onHidePlacementControls: @escaping () -> Void = {},
              onClose: @escaping () -> Void, error: inout String?)
        {
            self.node = node
            let host = FlippedView()
            self.host = host
            let content = CLAPWindowContentView(host: host, slotID: slotID, model: model, showStrips: showGainStaging)
            self.content = content
            super.init(title: title, size: NSSize(width: 480, height: 320), minSize: NSSize(width: 80, height: 60),
                       content: content, state: PluginWindowState(placement: placement, showGainStaging: showGainStaging),
                       slotID: slotID, model: model, showPlacementControls: showPlacementControls,
                       onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                       onHidePlacementControls: onHidePlacementControls, onClose: onClose)

            // The plugin's interface into our view; resizable only if the plugin allows it.
            switch node.openGUI(in: host) {
            case let .success(size):
                if !node.guiCanResize {
                    window.styleMask.remove(.resizable)
                }
                setContentSize(size)
            case let .failure(message):
                error = message.message
                return nil
            }
            window.center()

            // A minimal title bar lets the content reach under it: the plugin stays below it.
            content.onTopInsetChange = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.refit() } }
            }

            // The plugin asking for another size, or closing its window itself.
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPlugin() }
            }
        }

        override func gainStagingChanged(_ show: Bool) {
            content.showStrips = show
            refit(keepingCenter: true)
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
            // Resizable plugins down to a quarter of this size (the plugin adjusts it to what it can be).
            window.contentMinSize = node.guiCanResize
                ? NSSize(width: max(size.width / 4, 80) + content.stripsWidth, height: max(size.height / 4, 60) + top)
                : NSSize(width: size.width + content.stripsWidth, height: size.height + top)
            settingSize = false
        }

        /// The window around the plugin's size again (the strips or the title bar changed).
        private func refit(keepingCenter: Bool = false) {
            setContentSize(content.pluginSize, keepingCenter: keepingCenter)
        }

        /// The user resized the window: the plugin gets the size (adjusted to what it can be).
        override func windowDidResize(_: Notification) {
            guard !settingSize, node.guiCanResize else { return }
            let area = content.safeAreaRect
            let size = NSSize(width: max(area.width - content.stripsWidth, 50), height: max(area.height, 50))
            if let taken = node.setGUISize(size), abs(taken.width - size.width) > 1 || abs(taken.height - size.height) > 1 {
                setContentSize(taken)
            }
        }

        /// Whether the plugin's interface was put in again once the window was on screen.
        private var embeddedOnScreen = false

        override func show() {
            super.show()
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
            OpenGLView.fixSurfaces(in: host)
            CLAPGUIDiagnostics.write(host: host, window: window, plugin: node.name)
        }

        override func restoreFrame(_ frame: NSRect) {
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

        override func windowWillClose(_ notification: Notification) {
            timer?.invalidate()
            timer = nil
            node.closeGUI()
            super.windowWillClose(notification)
        }
    }

    /// A CLAP window's content: the shared gain staging frame (strips left and right, when
    /// shown), the plugin's interface between them at its own size, below the title bar.
    final class CLAPWindowContentView: GainStagingFrameView {
        private let host: NSView
        /// The plugin interface's size (the window is made around it).
        var pluginSize = NSSize(width: 400, height: 300) {
            didSet { layoutParts() }
        }

        var stripsWidth: CGFloat {
            showStrips ? 2 * Self.stripWidth : 0
        }

        /// Called when the room the title bar takes changed (minimal title bar on or off).
        var onTopInsetChange: (() -> Void)?
        private var lastTopInset: CGFloat?

        init(host: NSView, slotID: UUID, model: RouterModel, showStrips: Bool) {
            self.host = host
            super.init(slotID: slotID, model: model, showStrips: showStrips)
            addMiddle(host)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("not used")
        }

        /// Below the title bar, also when the window's content reaches under it.
        override var contentArea: NSRect {
            safeAreaRect
        }

        override func layoutMiddle(in rect: NSRect) {
            // The plugin between the strips (the window is made around its size).
            host.frame = rect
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

        /// OpenGL plugin views (DPF's) on Retina screens: the surface at the screen's resolution,
        /// as their drawing (at the screen's scale) expects; else they draw twice as large.
        @MainActor
        static func fixSurfaces(in view: NSView) {
            for sub in view.subviews {
                if let best = bestResolution(sub), !best {
                    sub.setValue(true, forKey: bestResolutionKey)
                    sub.perform(NSSelectorFromString("reshape"))
                }
                if let scale = view.window?.backingScaleFactor {
                    sub.layer?.contentsScale = scale
                }
                sub.needsDisplay = true
                fixSurfaces(in: sub)
            }
        }

        /// Whether a view has an OpenGL view inside (such plugins can't be scaled by AppKit).
        static func contains(in view: NSView) -> Bool {
            view.subviews.contains { bestResolution($0) != nil || contains(in: $0) }
        }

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
