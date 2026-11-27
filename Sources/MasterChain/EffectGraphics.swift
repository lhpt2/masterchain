import MasterChainCore
import SwiftUI

/// An effect's graphics in a small place (the menu, a mixer strip): the EQ's curve, a JSFX
/// plugin's graphics, an Audio Unit's interface (not with "Reduce graphics load"). The one place
/// that knows how each format shows itself there; nothing for effects without graphics.
struct EffectGraphics: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    /// Where it is shown (an Audio Unit's interface is in one place at a time).
    let place: String
    let maxHeight: CGFloat
    let eqHeight: CGFloat
    /// A JSFX plugin's embedded view at this height (its compact view, if it has one), instead
    /// of its graphics fitted in.
    var embeddedJSFXHeight: CGFloat? = nil

    var body: some View {
        switch slot.kind {
        case .eq(let profileID):
            if let profile = model.eqProfile(profileID) {
                EQCurveView(profile: profile).frame(height: eqHeight)
            }
        case .jsfx:
            #if JSFX_GRAPHICS
            if let embeddedJSFXHeight {
                if let renderer = model.embeddedGraphicsRenderer(slot.id) {
                    JSFXGraphicsEmbed(renderer: renderer, drivesCanvasSize: true)
                        .id(ObjectIdentifier(renderer))
                        .frame(maxWidth: .infinity)
                        .frame(height: embeddedJSFXHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            } else if let renderer = model.graphicsRenderer(slot.id) {
                JSFXGraphicsPanel(renderer: renderer, maxHeight: maxHeight)
            }
            #else
            EmptyView()
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
            if let unit = model.audioUnit(slot.id), !model.viewState.reduceGraphics {
                AUInterfacePanel(unit: unit, slotID: slot.id, place: place, maxHeight: maxHeight)
                    .id(ObjectIdentifier(unit))
            }
            #else
            EmptyView()
            #endif
        }
    }
}
