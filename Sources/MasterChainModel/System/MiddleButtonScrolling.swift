import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// The middle mouse button held and moved scrolls what is under it, in every window of
/// MasterChain (mixer, overview, single views, effects, matrix, graph …), as if the content were
/// dragged.
@MainActor
package enum MiddleButtonScrolling {
    private static var monitor: Any?
    private static var pan: MiddleButtonPan?

    package static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]) { event in
            // Only whether it was used crosses into the main actor (NSEvent isn't Sendable).
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated { handle(event) }
            return used ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        guard event.buttonNumber == 2 else { return false }
        switch event.type {
        case .otherMouseDown:
            guard let window = event.window, let start = MiddleButtonPan(window: window, at: event.locationInWindow) else { return false }
            pan = start
            NSCursor.closedHand.push()
            return true
        case .otherMouseDragged:
            guard pan != nil else { return false }
            pan?.drag(to: event.locationInWindow)
            return true
        default:
            guard pan != nil else { return false }
            pan = nil
            NSCursor.pop()
            return true
        }
    }
}

/// Scrolling by dragging with the middle mouse button: the innermost scroll view under the mouse
/// that can scroll vertically takes the vertical movement, the one that can scroll horizontally
/// the horizontal one (a column's list inside the row of columns, a row's effects, a rack).
@MainActor
package struct MiddleButtonPan {
    private var last: NSPoint
    private let vertical: NSScrollView?
    private let horizontal: NSScrollView?

    package init?(window: NSWindow, at point: NSPoint) {
        guard let content = window.contentView, var view = content.hitTest(point) else { return nil }
        var vertical: NSScrollView?
        var horizontal: NSScrollView?
        while true {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let visible = scroll.contentView.bounds.size
                if vertical == nil, document.frame.height > visible.height + 1 {
                    vertical = scroll
                }
                if horizontal == nil, document.frame.width > visible.width + 1 {
                    horizontal = scroll
                }
            }
            guard let parent = view.superview else { break }
            view = parent
        }
        guard vertical != nil || horizontal != nil else { return nil }
        last = point
        self.vertical = vertical
        self.horizontal = horizontal
    }

    package mutating func drag(to point: NSPoint) {
        let (dx, dy) = (point.x - last.x, point.y - last.y)
        last = point
        if let scroll = horizontal {
            Self.move(scroll, dx: -dx, dy: 0)
        }
        if let scroll = vertical {
            Self.move(scroll, dx: 0, dy: dy)
        }
    }

    /// Moves what the scroll view shows by (dx, dy) in window terms (y up), within its content.
    private static func move(_ scroll: NSScrollView, dx: CGFloat, dy: CGFloat) {
        guard let document = scroll.documentView else { return }
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        origin.x += dx
        origin.y += clip.isFlipped ? dy : -dy
        origin.x = min(max(origin.x, 0), max(document.frame.width - clip.bounds.width, 0))
        origin.y = min(max(origin.y, 0), max(document.frame.height - clip.bounds.height, 0))
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}
