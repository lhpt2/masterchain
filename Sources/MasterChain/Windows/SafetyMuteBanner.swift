import SwiftUI

/// Outputs the safety mute silenced (a level far too high – feedback, a plugin gone wild): which,
/// why, and a button to let them play again. In the menu and the mixer, above everything else.
struct SafetyMuteBanner: View {
    @Environment(RouterModel.self) private var model
    var compact = false

    var body: some View {
        let pairs = model.safetyMutedPairs()
        if !pairs.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    Text("Outputs \(pairs.map { model.pairLabel($0) }.joined(separator: ", ")) muted for safety: the level went over \(String(format: "%+.0f", model.safetyLimitDB)) dBFS (feedback? a plugin?). Find the cause, then let them play again.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill")
                }
                .font(compact ? .caption : .callout)
                .foregroundStyle(.red)
                Spacer(minLength: 4)
                Button("Let play again") { model.releaseSafetyMute() }
                    .controlSize(compact ? .small : .regular)
                    .help("Let the outputs play again (they go silent again if the level goes over the limit)")
            }
            .padding(compact ? 6 : 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
        }
    }
}
