import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// Below every strip's fader: the same height in all strips (a mix's outputs, the stereo mix's
/// outputs and what it takes; nothing in a source's), so all faders line up.
let stripFooterHeight: CGFloat = 24
/// Below this panel height the strips' effects lists are hidden (the FX bar with the chain's
/// power button stays) and the faders take all the room up to it.
let stripListsHiddenBelow: CGFloat = 420

extension EnvironmentValues {
    // The height of the strips' panel (the faders' share is of it).
    @Entry var stripPanelHeight: CGFloat = 600

    // The height of a strip's fader (its meters beside it).
    @Entry var stripTopHeight: CGFloat = 240
}

/// The top of a strip: a large icon and the name.
struct StripHeader<Icon: View, Title: View>: View {
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title

    var body: some View {
        // Only as high as its content, so the effects below get the room (the faders still line
        // up: they have the same height at the strips' bottom).
        VStack(spacing: 2) {
            icon.frame(width: 24, height: 24)
            title
                .font(.callout.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A name that is renamed with a double-click (when it can be).
struct RenameOnDoubleClick: ViewModifier {
    let rename: (() -> Void)?

    func body(content: Content) -> some View {
        if let rename {
            content
                .onTapGesture(count: 2, perform: rename)
                .help("Double-click to rename")
        } else {
            content
        }
    }
}

/// A strip's top part (effects and their views, outputs): what the fader leaves.
struct StripTop: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A channel strip's frame.
struct StripBackground: ViewModifier {
    @Environment(RouterModel.self) private var model
    var highlighted = false
    /// A mix's color (color coding on): its tint and frame – a mix's or an output's strip
    /// strongly, its sources' strips lightly (the same color everywhere: mixer, matrix, graph,
    /// menu).
    var tint: Color?
    /// Its width is kept under this key (resizable by dragging its edge); nil: fixed.
    var key: String?
    /// Channel columns side by side (a multichannel source): that much wider, never narrower
    /// than they need.
    var columns = 1
    /// Resized at its left edge (strips at the window's right, like the stereo mix's).
    var fromLeading = false
    /// The width while its edge is dragged.
    @State private var dragWidth: CGFloat?
    /// The mouse is over its edge.
    @State private var hovering = false

    private var defaultWidth: CGFloat {
        (highlighted ? 136 : RouterModel.stripWidthRange.lowerBound) + CGFloat(columns - 1) * Self.columnWidth
    }

    /// What each further channel column adds (and needs at least).
    static let columnWidth: CGFloat = 84

    private var minimumWidth: CGFloat {
        // The first column needs room for the mute group column too (`stripWidthRange`).
        RouterModel.stripWidthRange.lowerBound + CGFloat(columns - 1) * Self.columnWidth
    }

    private var maximumWidth: CGFloat {
        RouterModel.stripWidthRange.upperBound * CGFloat(columns)
    }

    /// (Plain statements: as one expression of optionals and ternaries, these took the
    /// compiler seconds to type-check.)
    private var width: CGFloat {
        if let dragWidth {
            return dragWidth
        }
        guard let key else { return defaultWidth }
        return max(model.mixerStripWidth(key, default: defaultWidth), minimumWidth)
    }

    private var fillColor: Color {
        if highlighted {
            let base: Color = tint ?? Color.accentColor
            return base.opacity(0.12)
        }
        if let tint {
            return tint.opacity(0.05)
        }
        return Color.secondary.opacity(0.1)
    }

    private var strokeColor: Color {
        guard let tint else { return Color.secondary.opacity(0.25) }
        return tint.opacity(highlighted ? 0.8 : 0.45)
    }

    private var strokeWidth: CGFloat {
        tint != nil && highlighted ? 1.5 : 1
    }

    func body(content: Content) -> some View {
        content
            .padding(6)
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 6).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(strokeColor, lineWidth: strokeWidth))
            .overlay(alignment: fromLeading ? .leading : .trailing) {
                if let key {
                    resizeHandle(key)
                }
            }
    }

    /// The edge: drag to change the width, double-click (or its menu) for the default. A zone
    /// of 8 points centred on the strip's border (half of it in the gap to the next one), with a
    /// grip that stands out when the mouse is over it. It stays out of the strip's padding (6
    /// points), so it covers none of its controls (the FX bar's ＋ is at the right edge).
    private func resizeHandle(_ key: String) -> some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(handleActive ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: handleActive ? 4 : 3, height: 36)
        }
        .frame(width: 8)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        // Centred on the border: half of it in the gap between the strips.
        .offset(x: fromLeading ? -4 : 4)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                NSCursor.resizeLeftRight.set()
            case .ended:
                hovering = false
                if dragWidth == nil {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                NSCursor.resizeLeftRight.set()
                let start = model.mixerStripWidth(key, default: defaultWidth)
                // Dragging the left edge to the left makes it wider.
                let change = fromLeading ? -drag.translation.width : drag.translation.width
                dragWidth = min(max(start + change, RouterModel.stripWidthRange.lowerBound, minimumWidth),
                                maximumWidth)
            }
            .onEnded { _ in
                if let dragWidth {
                    model.setMixerStripWidth(Double(dragWidth), for: key)
                }
                dragWidth = nil
                if !hovering {
                    NSCursor.arrow.set()
                }
            })
        .onTapGesture(count: 2) { model.setMixerStripWidth(nil, for: key) }
        .contextMenu {
            Button("Reset width") { model.setMixerStripWidth(nil, for: key) }
            Button("Reset all strip widths") { model.resetMixerStripWidths() }
        }
        .help("Drag to change the strip's width; double-click for its usual width")
        .zIndex(2)
    }

    private var handleActive: Bool {
        hovering || dragWidth != nil
    }
}
