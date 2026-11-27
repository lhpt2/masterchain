import SwiftUI

/// A message to read (a scene that didn't load, a plugin that failed …), with × to close it.
/// Problems of the audio go by themselves once it runs again.
struct MessageBanner: View {
    @Environment(RouterModel.self) private var model
    let text: String
    var compact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(compact ? .caption : .callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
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
    }
}
