import AppKit
import Combine

/// Translucent window backgrounds ("Glass windows" in the menu): Liquid Glass on macOS 26,
/// the vibrant blur of earlier versions otherwise. The glass sits behind the window's content
/// (also under the title bar); the content's own backgrounds stay as they are.
/// Main thread only, like `PairWindowTint`.
enum WindowGlass {
    /// UserDefaults key of the setting (also read by views, e.g. the EQ curve's backing).
    static let defaultsKey = "glassWindows"

    /// Puts glass behind the window's content (or updates its tint).
    static func install(in window: NSWindow, tint: NSColor?) {
        guard let content = window.contentView, let frame = content.superview else { return }
        let glass = frame.subviews.compactMap { $0 as? GlassBackgroundView }.first ?? {
            let view = GlassBackgroundView(frame: frame.bounds)
            view.autoresizingMask = [.width, .height]
            frame.addSubview(view, positioned: .below, relativeTo: frame.subviews.first)
            return view
        }()
        glass.tint = tint
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
    }

    /// A window that follows "Glass windows" (now and when it changes), without a tint – the
    /// mixer, graph, matrix and settings windows. Keep the returned subscription.
    @MainActor
    static func follow(_ window: NSWindow, model: RouterModel) -> AnyCancellable {
        func apply(_ glass: Bool) {
            if glass {
                install(in: window, tint: nil)
            } else {
                remove(from: window)
                window.backgroundColor = .windowBackgroundColor
                window.titlebarAppearsTransparent = false
            }
        }
        var applied: Bool?
        return ModelObservation.applying { [weak model] in
            guard let glass = model?.viewState.glassWindows, glass != applied else { return }
            applied = glass
            apply(glass)
        }
    }

    /// Back to an opaque window (the caller sets its background color).
    static func remove(from window: NSWindow) {
        guard let frame = window.contentView?.superview else { return }
        for view in frame.subviews where view is GlassBackgroundView {
            view.removeFromSuperview()
        }
        window.isOpaque = true
    }
}

/// The glass itself, with an optional tint (the pair color) on top.
private final class GlassBackgroundView: NSView {
    private let tintLayerView = NSView()
    private var glassTint: ((NSColor?) -> Void)?

    var tint: NSColor? {
        didSet {
            if let glassTint {
                glassTint(tint)
            } else {
                tintLayerView.layer?.backgroundColor = tint?.cgColor
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let effect: NSView
        #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = 16
                glassTint = { [weak glass] color in glass?.tintColor = color }
                effect = glass
            } else {
                effect = Self.visualEffect()
            }
        #else
            effect = Self.visualEffect()
        #endif
        effect.frame = bounds
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
        tintLayerView.wantsLayer = true
        tintLayerView.frame = bounds
        tintLayerView.autoresizingMask = [.width, .height]
        addSubview(tintLayerView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not used")
    }

    private static func visualEffect() -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active // stays translucent when the window isn't key
        return view
    }

    /// Clicks go to the window's content, never to the glass.
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}
