import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// Where a rack or plugin window sits.
package enum RackPlacement: String, CaseIterable, Identifiable {
    /// A regular window.
    case normal
    /// Stays above other windows, on all Spaces.
    case floating
    /// Sits on the desktop behind all windows, on all Spaces, like a desktop widget.
    case desktop

    package var id: String {
        rawValue
    }

    package var label: LocalizedStringKey {
        switch self {
        case .normal: "Window"
        case .floating: "Always on top"
        case .desktop: "On desktop"
        }
    }

    package var symbol: String {
        switch self {
        case .normal: "macwindow"
        case .floating: "pin"
        case .desktop: "menubar.dock.rectangle"
        }
    }

    package func apply(to window: NSWindow) {
        switch self {
        case .normal:
            window.level = .normal
            window.collectionBehavior = []
        case .floating:
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        case .desktop:
            // Just above the desktop icons, below all regular windows.
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
    }
}
