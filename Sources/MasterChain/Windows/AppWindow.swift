import AppKit
import Combine
import MasterChainModel
import SwiftUI

/// A window of MasterChain's own (settings, the mixer with its matrix, graph and rules): made when first
/// shown, its frame kept between launches, glass as set, a Dock icon while it is open.
@MainActor
class AppWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var glass: AnyCancellable?
    private(set) weak var model: RouterModel?
    private let title: String
    private let autosaveName: String
    private let dockKey: String
    private let size: NSSize?
    private let sizing: NSHostingSizingOptions
    private let content: () -> AnyView

    /// `dockKey`: its name for the Dock icon; `size`: its first size (else the content's).
    init(title: String, autosaveName: String, dockKey: String, size: NSSize? = nil,
         sizing: NSHostingSizingOptions = [.minSize], @ViewBuilder content: @escaping () -> some View)
    {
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
            let window = NSWindow(contentViewController: hosting)
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            if let size {
                window.setContentSize(size)
            }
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

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    /// Larger by `extra` (at most as large as the screen allows), and at least `minimumContent`
    /// big; its top left corner kept where it can be. Never smaller: the content's layout keeps
    /// its own smallest size, a window set below it lets the content stick out.
    func grow(by extra: CGSize, minimumContent: CGSize = .zero) {
        guard let window else { return }
        let screen = window.screen?.visibleFrame ?? window.frame
        var frame = window.frame
        let smallest = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimumContent)).size
        let size = CGSize(width: min(max(frame.width + max(0, extra.width), minimumContent.width > 0 ? smallest.width : 0), screen.width),
                          height: min(max(frame.height + max(0, extra.height), minimumContent.height > 0 ? smallest.height : 0), screen.height))
        guard size.width > frame.width + 0.5 || size.height > frame.height + 0.5 else { return }
        frame.origin.y = max(screen.minY, frame.maxY - size.height)
        frame.origin.x = min(frame.minX, screen.maxX - size.width)
        frame.size = size
        window.setFrame(frame, display: true, animate: true)
    }

    func hide() {
        window?.orderOut(nil)
        DockIcon.set(false, for: dockKey)
    }

    /// Closed: subclasses add what they do then (calling this).
    func windowWillClose(_: Notification) {
        DockIcon.set(false, for: dockKey)
    }
}
