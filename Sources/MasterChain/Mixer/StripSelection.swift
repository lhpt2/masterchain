import AppKit
import MasterChainCore
import MasterChainModel
import SwiftUI

/// The marked strips, at the top of a marked strip's context menu: actions on all of them.
struct SelectionMenu: View {
    @Environment(RouterModel.self) private var model
    let ref: StripRef

    var body: some View {
        let selection = model.selectedStrips
        if selection.count > 1, selection.contains(ref) {
            Section("\(selection.count) marked strips") {
                Button("Mute all") { model.applyToSelection(StripChange(mute: true)) }
                Button("Unmute all") { model.applyToSelection(StripChange(mute: false)) }
                Button("All faders to 0 dB") { model.setSelectionLevels(0) }
                Button("Linked fader group of them") { model.groupSelection(.link) }
                Button("Mute group of them") { model.groupSelection(.mute) }
                Button("Unmark all") { model.clearStripSelection() }
            }
            Divider()
        }
    }
}

/// Marks a strip when it is clicked anywhere, and shows it marked.
struct SelectableStrip: ViewModifier {
    @Environment(RouterModel.self) private var model
    let ref: StripRef

    func body(content: Content) -> some View {
        content
            .overlay {
                if model.isSelected(ref) {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
            // The whole strip, its empty spots too (not only where controls are).
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { model.clickStrip(ref) })
    }
}
