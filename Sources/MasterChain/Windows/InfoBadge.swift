import MasterChainModel
import SwiftUI

/// An (i) that explains something: its text as soon as the mouse is over it (not after a
/// tooltip's delay), and on a click.
struct InfoBadge: View {
    let text: Text
    var symbol = "info.circle"
    /// The symbol's colors (primary, secondary); nil: secondary.
    var colors: (Color, Color)?
    @State private var shown = false

    var body: some View {
        Group {
            if let colors {
                Image(systemName: symbol).foregroundStyle(colors.0, colors.1)
            } else {
                Image(systemName: symbol).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onHover { shown = $0 }
        .onTapGesture { shown.toggle() }
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            text
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(12)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Information"))
        .accessibilityValue(text)
    }
}
