import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// The overview: columns of plugins with their graphics on top, the mixer below.
@MainActor
final class OverviewWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var glass: AnyCancellable?
    private weak var model: RouterModel?
    /// Dragging with the middle mouse button scrolls the column or row under it.
    /// Live resizing: the content keeps its size until the mouse is let go.
    private let liveResize = OverviewLiveResize()

    func windowWillStartLiveResize(_: Notification) {
        liveResize.active = true
    }

    func windowDidEndLiveResize(_: Notification) {
        liveResize.active = false
    }

    /// Shown as an overlay (over every window, in every space, like Spotlight); hidden again with
    /// the shortcut, Esc, or when MasterChain loses focus.
    private(set) var isOverlay = false
    private var previousApp: NSRunningApplication?
    /// The window was open as a normal window before: it stays, as such, when the overlay goes.
    private var staysAfterOverlay = false
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    /// The overlay: shown (on the screen with the mouse, above everything), or hidden again.
    func toggleOverlay(model: RouterModel) {
        if isOverlay, window?.isVisible == true, NSApp.isActive {
            hideOverlay()
            return
        }
        staysAfterOverlay = !isOverlay && window?.isVisible == true
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        show(model: model, overlay: true)
    }

    /// Another of MasterChain's windows is opened from the overlay: the overlay goes (it would
    /// cover it), MasterChain stays in front.
    func endOverlay() {
        guard isOverlay else { return }
        previousApp = nil
        hideOverlay()
    }

    private func hideOverlay() {
        guard isOverlay else { return }
        isOverlay = false
        hideBackdrop()
        if !staysAfterOverlay, let window {
            // Fades out, then goes.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                window.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated {
                    guard !self.isOverlay else { return }
                    window.orderOut(nil)
                    window.alphaValue = 1
                    // It keeps the overlay's look while hidden: changing it lays the whole
                    // overview out anew (a large part of the next overlay's delay). Shown as a
                    // window, it gets the normal look back then.
                }
            }
        } else {
            restoreNormalWindow()
        }
        previousApp?.activate()
        previousApp = nil
    }

    private func restoreNormalWindow() {
        guard let window else { return }
        window.level = .normal
        window.collectionBehavior = []
        setOverlayLook(false)
    }

    /// The overlay's look: no title bar (only the content – on glass if "Glass windows" is on,
    /// else on the window's background –, with rounded corners and a shadow); back: a normal window.
    /// The look it has now (nil: not set yet): set again only when it changes.
    private var overlayLook: Bool?
    private var glassLook = false

    private func setOverlayLook(_ overlay: Bool) {
        guard let window, overlayLook != overlay || overlay && glassLook != (model?.viewState.glassWindows ?? false) else { return }
        overlayLook = overlay
        glassLook = model?.viewState.glassWindows ?? false
        window.titleVisibility = overlay ? .hidden : .visible
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = overlay
        }
        let glass: Bool = model?.viewState.glassWindows ?? false
        if overlay {
            window.styleMask.insert(.fullSizeContentView)
            if glass {
                WindowGlass.install(in: window, tint: nil)
            } else {
                // Without "Glass windows": opaque, the window's own background, in the rounded
                // corners of the content (the window itself stays clear so they show).
                WindowGlass.remove(from: window)
                window.isOpaque = false
                window.backgroundColor = .clear
                window.titlebarAppearsTransparent = true
            }
        } else {
            window.styleMask.remove(.fullSizeContentView)
            if !glass {
                WindowGlass.remove(from: window)
                window.backgroundColor = .windowBackgroundColor
                window.titlebarAppearsTransparent = false
            }
        }
        // Moved by the grip at the top left or ⌘-drag – not by its background: that took the
        // drags of the mixer's bar and the columns' edges.
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        if let layer = window.contentView?.layer ?? { window.contentView?.wantsLayer = true; return window.contentView?.layer }() {
            layer.cornerRadius = overlay ? 16 : 0
            layer.masksToBounds = overlay
            var background: CGColor?
            if overlay, !glass {
                window.contentView?.effectiveAppearance.performAsCurrentDrawingAppearance {
                    background = NSColor.windowBackgroundColor.cgColor
                }
            }
            layer.backgroundColor = background
        }
        window.invalidateShadow()
    }

    // --- The dimmed screen behind the overlay (a click on it hides the overlay) ---------------

    private var backdrop: OverlayBackdrop?

    private func showBackdrop(on screen: NSScreen) {
        let backdrop = backdrop ?? OverlayBackdrop { [weak self] in self?.hideOverlay() }
        self.backdrop = backdrop
        backdrop.setFrame(screen.frame, display: false)
        backdrop.alphaValue = 0
        backdrop.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            backdrop.animator().alphaValue = 1
        }
    }

    private func hideBackdrop() {
        guard let backdrop else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            backdrop.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                if !self.isOverlay {
                    backdrop.orderOut(nil)
                }
            }
        }
    }

    func show(model: RouterModel) {
        show(model: model, overlay: false)
    }

    /// Open as a normal window (not the overlay).
    var isOpenAsWindow: Bool {
        window?.isVisible == true && !isOverlay
    }

    /// Closed, as with its close button.
    func close() {
        window?.performClose(nil)
    }

    private func show(model: RouterModel, overlay: Bool) {
        self.model = model
        // (Scrolling with the middle mouse button: in every window, see MiddleButtonScrolling.)
        if window == nil {
            let hosting = NSHostingController(rootView: OverviewView().environment(model).environmentObject(liveResize))
            // Its size is the window's own (the content never grows it past the screen).
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.contentMinSize = NSSize(width: 700, height: 520)
            window.title = String(localized: "Overview")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 1100, height: 820))
            window.setFrameAutosaveName("MasterChainOverview")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            glass = WindowGlass.follow(window, model: model)
            CommandDragMovesWindow.install(on: window)
            self.window = window
        }
        if keyMonitor == nil {
            // Esc closes the overlay (not the normal window).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                nonisolated(unsafe) let event = event
                let used = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.isOverlay, event.window === self.window, event.keyCode == 53 else { return false }
                    self.hideOverlay()
                    return true
                }
                return used ? nil : event
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main,
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Another application came to the front: the overlay goes, as Spotlight does.
                    guard let self, self.isOverlay else { return }
                    self.previousApp = nil
                    self.hideOverlay()
                }
            }
        }
        isOverlay = overlay
        if let window {
            if overlay {
                // A normal level (in front because MasterChain comes to the front): plugins' own
                // pop-up menus and dialogs (separate windows, e.g. JUCE's) must come above it –
                // at a raised level they opened behind it and held on to the mouse.
                window.level = .normal
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                setOverlayLook(true)
                // On the screen with the mouse, in its middle, over the dimmed screen; fading in.
                let mouse = NSEvent.mouseLocation
                if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
                    showBackdrop(on: screen)
                    if !window.isVisible {
                        window.alphaValue = 0
                    }
                    let visible = screen.visibleFrame
                    var frame = window.frame
                    frame.size.width = min(frame.width, visible.width)
                    frame.size.height = min(frame.height, visible.height)
                    frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
                    window.setFrame(frame, display: true)
                }
            } else {
                restoreNormalWindow()
                DockIcon.set(true, for: "overview")
            }
            Self.fitOnScreen(window)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if overlay, let window {
            if let backdrop {
                window.order(.above, relativeTo: backdrop.windowNumber)
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                window.animator().alphaValue = 1
            }
        }
    }

    /// Keeps the window within its screen (a kept frame may be from a larger screen).
    private static func fitOnScreen(_ window: NSWindow) {
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = window.frame
        frame.size.height = min(frame.height, visible.height)
        frame.size.width = min(frame.width, visible.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        if frame != window.frame {
            window.setFrame(frame, display: true)
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // Never higher than the screen.
        guard let visible = (sender.screen ?? NSScreen.main)?.visibleFrame else { return frameSize }
        return NSSize(width: frameSize.width, height: min(frameSize.height, visible.height))
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            Self.fitOnScreen(window)
        }
    }

    func windowWillClose(_: Notification) {
        if isOverlay {
            isOverlay = false
            hideBackdrop()
            restoreNormalWindow()
            previousApp = nil
        }
        DockIcon.set(false, for: "overview")
    }
}

/// A grip that moves its window when dragged.
struct WindowDragGrip: NSViewRepresentable {
    final class GripView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func draw(_: NSRect) {
            let image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
            NSColor.secondaryLabelColor.set()
            image?.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))?.draw(in: bounds.insetBy(dx: 2, dy: 4))
        }
    }

    func makeNSView(context _: Context) -> GripView {
        GripView()
    }

    func updateNSView(_: GripView, context _: Context) {}
}
