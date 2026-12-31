import MasterChainModel
import SwiftUI

/// A message to read (a scene that didn't load, a plugin that failed …), with × to close it.
/// Problems of the audio go by themselves once it runs again.
struct MessageBanner: View {
    @Environment(RouterModel.self) private var model
    let text: String
    /// In the menu: a smaller font, at most a few lines (the rest on request and in the tooltip),
    /// so a long message (a path, a driver's text) never widens or garbles the menu.
    var compact = false
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(compact ? .caption : .callout)
                    .foregroundStyle(.red)
                    .lineLimit(compact && !expanded ? 3 : nil)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(text)
                    .textSelection(.enabled)
                if compact, text.count > 160 {
                    Button(expanded ? "Less" : "More") { expanded.toggle() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            .layoutPriority(-1)
            Button {
                model.audioState.errorMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Close the message")
            .accessibilityLabel(Text("Close the message"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
