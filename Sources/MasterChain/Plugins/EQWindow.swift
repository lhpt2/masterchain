import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// Contents of a 10-band EQ's own window: the curve, and – with the gain staging button – the
/// In/Out strips left and right and the band controls below the curve.
private struct EQWindowContent: View {
    @Environment(RouterModel.self) private var model
    @ObservedObject var state: PluginWindowState
    let slotID: UUID

    var body: some View {
        if let found = model.locateSlot(slotID), let profileID = found.slot.eqProfileID,
           let profile = model.eqProfile(profileID)
        {
            HStack(spacing: 0) {
                if state.showGainStaging {
                    GainStagingSideStrip(slotID: slotID, side: .input)
                    Divider()
                }
                VStack(alignment: .leading, spacing: 10) {
                    EQCurveView(profile: profile)
                        .frame(minHeight: 100, maxHeight: .infinity)
                    if state.showGainStaging {
                        EQBandControls(profileID: profileID, compact: true)
                    }
                }
                .padding(10)
                .opacity(found.slot.bypassed ? 0.5 : 1)
                if state.showGainStaging {
                    Divider()
                    GainStagingSideStrip(slotID: slotID, side: .output)
                }
            }
        } else {
            Text("This effect is no longer in the chain.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A 10-band EQ in its own window, like a plugin window.
@MainActor
final class EQWindowController: PluginWindowController {
    /// Extra size the gain staging strips and band controls need.
    private static let controlsExtra = NSSize(width: 2 * GainStagingSideStrip.width, height: 250)

    init(title: String, slotID: UUID, model: RouterModel,
         placement: RackPlacement, showPlacementControls: Bool, showGainStaging: Bool,
         onPlacementChange: @escaping (RackPlacement) -> Void,
         onGainStagingChange: @escaping (Bool) -> Void,
         onHidePlacementControls: @escaping () -> Void,
         onClose: @escaping () -> Void)
    {
        let state = PluginWindowState(placement: placement, showGainStaging: showGainStaging)
        let base = NSSize(width: 520, height: 220)
        let size = showGainStaging
            ? NSSize(width: base.width + Self.controlsExtra.width, height: base.height + Self.controlsExtra.height)
            : base
        let content = NSHostingView(rootView: EQWindowContent(state: state, slotID: slotID).environment(model))
        // The window decides the size; the curve fills it.
        content.sizingOptions = []
        // A lighter tint than the plugins' (the EQ's curve is colored already).
        super.init(title: title, size: size, minSize: NSSize(width: 240, height: 120), content: content, state: state,
                   slotID: slotID, model: model, tint: .subtle, showPlacementControls: showPlacementControls,
                   onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                   onHidePlacementControls: onHidePlacementControls, onClose: onClose)
    }

    /// Grows or shrinks by the controls: the top stays, and the middle (the strips come on both
    /// sides, as in every plugin window).
    override func gainStagingChanged(_ show: Bool) {
        var frame = window.frame
        let dw = show ? Self.controlsExtra.width : -Self.controlsExtra.width
        let dh = show ? Self.controlsExtra.height : -Self.controlsExtra.height
        let newWidth = max(frame.size.width + dw, window.minSize.width)
        frame.origin.x += (frame.size.width - newWidth) / 2
        frame.size.width = newWidth
        let newHeight = max(frame.size.height + dh, window.minSize.height)
        frame.origin.y += frame.size.height - newHeight
        frame.size.height = newHeight
        window.setFrame(frame, display: true, animate: false)
    }
}
