import AppKit
import Combine
import SwiftUI

/// What a plugin window shows: its placement and whether the gain staging strips are visible.
@MainActor
final class PluginWindowState: ObservableObject {
    @Published var placement: RackPlacement
    @Published var showGainStaging: Bool
    /// The plugin gets the window's size (for plugins with resizable interfaces); otherwise
    /// resizing the window zooms the plugin.
    @Published var reflow: Bool
    /// Whether the window offers the reflow switch (plugin windows; not the EQ).
    let offersReflow: Bool
    init(placement: RackPlacement, showGainStaging: Bool, reflow: Bool = false, offersReflow: Bool = false) {
        self.placement = placement
        self.showGainStaging = showGainStaging
        self.reflow = reflow
        self.offersReflow = offersReflow
    }
}

/// Buttons in a plugin window's title bar: gain staging strips, and the placement
/// (window / always on top / on desktop).
struct PluginWindowAccessory: View {
    @ObservedObject var state: PluginWindowState
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if state.offersReflow {
                Toggle(isOn: $state.reflow) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Plugin follows the window size (for plugins with resizable interfaces). Off: resizing the window zooms the plugin, and the other views keep its own size.")
            }
            Toggle(isOn: $state.showGainStaging) {
                Image(systemName: "dial.medium")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show gain staging: input/output gain, meters and Match, left and right of the plugin")
            Picker("Placement", selection: $state.placement) {
                ForEach(RackPlacement.allCases) { placement in
                    Image(systemName: placement.symbol)
                        .help(Text(placement.label))
                        .tag(placement)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// Where a rack or plugin window sits.
enum RackPlacement: String, CaseIterable, Identifiable {
    /// A regular window.
    case normal
    /// Stays above other windows, on all Spaces.
    case floating
    /// Sits on the desktop behind all windows, on all Spaces, like a desktop widget.
    case desktop

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .normal: "Window"
        case .floating: "Always on top"
        case .desktop: "On desktop"
        }
    }

    var symbol: String {
        switch self {
        case .normal: "macwindow"
        case .floating: "pin"
        case .desktop: "menubar.dock.rectangle"
        }
    }

    func apply(to window: NSWindow) {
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

enum ScrollBar {
    /// Room kept free for a scroll bar (none with overlay scroll bars). Content that fits its
    /// width to the space always leaves it, so a scroll bar appearing doesn't narrow the
    /// content: otherwise width-fitted graphics would shrink, the scroll bar vanish, the
    /// graphics grow again, … – a layout loop that made the views lag.
    static var reserve: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}
