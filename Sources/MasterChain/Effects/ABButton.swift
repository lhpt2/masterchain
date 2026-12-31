import MasterChainModel
import SwiftUI

/// A/B: an effect's two settings, to compare them by ear (the one shown is the one played and
/// changed). Beside its presets.
struct ABButton: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        let showsB = model.isShowingB(slotID)
        Button {
            model.toggleAB(slotID)
        } label: {
            HStack(spacing: 0) {
                Text(verbatim: "A").fontWeight(showsB ? .regular : .bold).foregroundStyle(showsB ? .secondary : .primary)
                Text(verbatim: "/").foregroundStyle(.tertiary)
                Text(verbatim: "B").fontWeight(showsB ? .bold : .regular).foregroundStyle(showsB ? .primary : .secondary)
            }
            .font(.caption.monospaced())
        }
        .help(Text("Compare two settings of this effect: switches between A and B (changes go to the one shown; B starts as a copy of A)"))
        .accessibilityLabel(Text("Compare A/B"))
        .accessibilityValue(Text(verbatim: showsB ? "B" : "A"))
    }
}
