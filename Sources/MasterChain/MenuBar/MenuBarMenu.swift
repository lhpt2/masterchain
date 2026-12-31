import AppKit
import Foundation
import MasterChainCore

/// The menu bar menu. macOS offers no call to open a menu bar extra, so this clicks
/// MasterChain's status item (found in the app's status bar window).
@MainActor
enum MenuBarMenu {
    static var isOpen: Bool {
        NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtraWindow") }
    }

    static func click() {
        for window in NSApp.windows where String(describing: type(of: window)).contains("NSStatusBarWindow") {
            if let button = statusButton(in: window.contentView) {
                button.performClick(nil)
                return
            }
        }
    }

    private static func statusButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton {
            return button
        }
        for subview in view.subviews {
            if let button = statusButton(in: subview) {
                return button
            }
        }
        return nil
    }
}
