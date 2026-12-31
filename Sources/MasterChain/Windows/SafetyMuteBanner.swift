import MasterChainModel
import SwiftUI

/// Outputs the safety mute silenced (a level far too high – feedback, a plugin gone wild): which,
/// why, and a button to let them play again. In the menu and the mixer, above everything else.
struct SafetyMuteBanner: View {
    @Environment(RouterModel.self) private var model
    var compact = false

    var body: some View {
        let pairs = model.safetyMutedPairs()
        if !pairs.isEmpty {
            let outputs = pairs.map { model.numberedPairLabel($0) }.joined(separator: ", ")
            let limit = String(format: "%+.0f", model.safetyLimitDB)
            let full = Text("Outputs \(outputs) muted for safety: the level went over \(limit) dBFS (feedback? a plugin?). Find the cause, then let them play again.")
            // In the menu: the short version, the button below it (the menu keeps its width).
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Label {
                    (compact ? Text("Outputs \(outputs) muted for safety (over \(limit) dBFS).") : full)
                        .lineLimit(compact ? 2 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill")
                }
                .font(compact ? .caption : .callout)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(full)
                Button("Let play again") { model.releaseSafetyMute() }
                    .controlSize(compact ? .small : .regular)
                    .help("Let the outputs play again (they go silent again if the level goes over the limit)")
            }
            .padding(compact ? 6 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
        }
    }
}
