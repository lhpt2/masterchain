import MasterChainCore
import MasterChainModel
import SwiftUI

/// An effect's graphics in a small place (the menu, a mixer strip): the EQ's curve, a JSFX
/// plugin's graphics, an Audio Unit's or CLAP effect's interface (not with "Reduce graphics load"). The one place
/// that knows how each format shows itself there; nothing for effects without graphics.
struct EffectGraphics: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    /// Where it is shown (an Audio Unit's interface is in one place at a time).
    let place: String
    let maxHeight: CGFloat
    /// The EQ curve's height; nil: a third of its width (it grows with the place, up to
    /// `maxHeight`).
    let eqHeight: CGFloat?
    /// A JSFX plugin's embedded view at this height (its compact view, if it has one), instead
    /// of its graphics fitted in.
    var embeddedJSFXHeight: CGFloat?
    /// An Audio Unit: its interface, its controls, or both (one below the other).
    var interfaceMode: RackInterfaceMode = .interface

    var body: some View {
        switch slot.kind {
        case let .eq(profileID):
            if let profile = model.eqProfile(profileID) {
                if let eqHeight {
                    EQCurveView(profile: profile).frame(height: eqHeight)
                } else {
                    EQCurveView(profile: profile)
                        .aspectRatio(3, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: maxHeight)
                }
            }
        case .jsfx:
            #if JSFX && !MINIMAL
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
                    VStack(alignment: .leading, spacing: 6) {
                        if interfaceMode.showsInterface {
                            AUInterfacePanel(unit: unit, slotID: slot.id, place: place, maxHeight: maxHeight)
                                .id(ObjectIdentifier(unit))
                        }
                        if interfaceMode != .interface {
                            ScrollView(.vertical) {
                                AUParameterList(unit: unit)
                                    .font(.caption)
                            }
                            .frame(maxHeight: interfaceMode == .controls ? maxHeight : 300)
                        }
                    }
                }
            #else
                EmptyView()
            #endif
        case .clap:
            #if CLAP
                if let node = model.clapNode(slot.id), !model.viewState.reduceGraphics {
                    VStack(alignment: .leading, spacing: 6) {
                        if interfaceMode.showsInterface, node.hasGUI {
                            CLAPInterfacePanel(slotID: slot.id, node: node, place: place, maxHeight: maxHeight)
                                .id(ObjectIdentifier(node))
                        }
                        if interfaceMode != .interface || !node.hasGUI {
                            ScrollView(.vertical) {
                                CLAPParameterList(slotID: slot.id, node: node, compact: true)
                                    .font(.caption)
                            }
                            .frame(maxHeight: interfaceMode == .controls ? maxHeight : 300)
                        }
                    }
                }
            #else
                EmptyView()
            #endif
        }
    }
}
