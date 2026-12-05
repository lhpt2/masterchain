import AppKit
import SwiftUI

extension View {
    /// Resizes the hosting window to this view's size whenever the size changes, keeping the
    /// window's top edge in place.
    ///
    /// Needed for `MenuBarExtra` windows: they grow with their content but never shrink back,
    /// so smaller content ends up vertically centered in a window that is too tall.
    func fitsWindowToContent() -> some View {
        fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { geo in
                WindowContentSizer(size: geo.size)
            })
    }
}

private struct WindowContentSizer: NSViewRepresentable {
    let size: CGSize

    func makeNSView(context _: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context _: Context) {
        let size = size
        // Wait until SwiftUI has finished its layout pass and the view is in a window.
        DispatchQueue.main.async {
            guard let window = view.window, size.width > 0, size.height > 0 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            guard abs(content.height - size.height) > 0.5 || abs(content.width - size.width) > 0.5 else { return }
            var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
            frame.origin.y = window.frame.maxY - frame.height // keep the top edge under the menu bar
            window.setFrame(frame, display: true, animate: false)
        }
    }
}
