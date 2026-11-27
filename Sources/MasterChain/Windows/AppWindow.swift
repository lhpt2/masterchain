import AppKit
import Combine
import SwiftUI

/// A window of MasterChain's own (settings, the mixer with its matrix, graph and rules): made when first
/// shown, its frame kept between launches, glass as set, a Dock icon while it is open.
@MainActor
class AppWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    /// The content's smallest size, as SwiftUI lays it out (the window is never set below it).
    private var contentMinimum: () -> CGSize = { .zero }
    private var glass: AnyCancellable?
    private(set) weak var model: RouterModel?
    private let title: String
    private let autosaveName: String
    private let dockKey: String
    private let size: NSSize?
    private let sizing: NSHostingSizingOptions
    private let content: () -> AnyView

    /// `dockKey`: its name for the Dock icon; `size`: its first size (else the content's).
    init<Content: View>(title: String, autosaveName: String, dockKey: String, size: NSSize? = nil,
                        sizing: NSHostingSizingOptions = [.minSize], @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.autosaveName = autosaveName
        self.dockKey = dockKey
        self.size = size
        self.sizing = sizing
        self.content = { AnyView(content()) }
    }

    func show(model: RouterModel) {
        self.model = model
        if window == nil {
            let hosting = NSHostingController(rootView: content().environment(model))
            hosting.sizingOptions = sizing
            contentMinimum = { [weak hosting] in hosting?.sizeThatFits(in: .zero) ?? .zero }
            let window = NSWindow(contentViewController: hosting)
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            if let size { window.setContentSize(size) }
            window.setFrameAutosaveName(autosaveName)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            glass = WindowGlass.follow(window, model: model)
            self.window = window
        }
        DockIcon.set(true, for: dockKey)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Larger or smaller by `change` (at most as large as the screen allows, never smaller than
    /// its content's smallest size or `minimumContent`), its top left corner kept where it can be.
    func resize(by change: CGSize, minimumContent: CGSize = .zero) {
        guard let window else { return }
        let screen = window.screen?.visibleFrame ?? window.frame
        var frame = window.frame
        let content = contentMinimum()
        let minimum = CGSize(width: max(window.contentMinSize.width, minimumContent.width, content.width),
                             height: max(window.contentMinSize.height, minimumContent.height, content.height))
        let smallest = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimum)).size
        let size = CGSize(width: min(max(frame.width + change.width, smallest.width), screen.width),
                          height: min(max(frame.height + change.height, smallest.height), screen.height))
        guard abs(size.width - frame.width) > 2 || abs(size.height - frame.height) > 2 else { return }
        frame.origin.y = max(screen.minY, frame.maxY - size.height)
        frame.origin.x = min(frame.minX, screen.maxX - size.width)
        frame.size = size
        // Without animation, then laid out at once: an animated frame change left the content
        // arranged for the old size until the window was resized by hand.
        window.setFrame(frame, display: true, animate: false)
        window.contentView?.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        // SwiftUI arranges again once it has the new size.
        DispatchQueue.main.async { [weak window] in
            window?.contentView?.needsLayout = true
            window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    func hide() {
        window?.orderOut(nil)
        DockIcon.set(false, for: dockKey)
    }

    /// Closed: subclasses add what they do then (calling this).
    func windowWillClose(_ notification: Notification) {
        DockIcon.set(false, for: dockKey)
    }
}
