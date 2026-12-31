import AppKit
import Foundation
import MasterChainModel

#if JSFX && !MINIMAL
    /// The JSFX slots' graphics renderers (one per slot, shared by all places that show its
    /// graphics; the mixer slots' embedded views have their own). The app's: the model asks for
    /// a size and drops them (`AppUI`).
    @MainActor
    final class JSFXRenderers {
        private var shared: [UUID: JSFXGraphicsRenderer] = [:]
        /// Embedded views in the mixer's slots (own canvas size, `gfx_ext_flags` 1).
        private var embedded: [UUID: JSFXGraphicsRenderer] = [:]

        func renderer(_ slotID: UUID, model: RouterModel, embedded inSlot: Bool) -> JSFXGraphicsRenderer? {
            if let renderer = inSlot ? embedded[slotID] : shared[slotID] {
                return renderer
            }
            guard let node = model.effectState.effectNodes[slotID] as? JSFXNode, node.info.hasGraphics else { return nil }
            // The node changes on reload or sample rate changes; the renderer follows it.
            let renderer = JSFXGraphicsRenderer(embedded: inSlot) { [weak model] in model?.effectState.effectNodes[slotID] as? JSFXNode }
            if inSlot {
                embedded[slotID] = renderer
            } else {
                shared[slotID] = renderer
            }
            return renderer
        }

        func size(_ slotID: UUID) -> CGSize? {
            shared[slotID]?.size
        }

        /// Stops and forgets the renderers of the slots `drop` names; returns the slots whose
        /// shared renderer went (their graphics windows close).
        func drop(where drop: (UUID) -> Bool) -> [UUID] {
            let gone = shared.keys.filter(drop)
            for id in gone {
                shared[id]?.stop()
                shared[id] = nil
            }
            for id in embedded.keys.filter(drop) {
                embedded[id]?.stop()
                embedded[id] = nil
            }
            return gone
        }
    }

    extension RouterModel {
        /// The renderer of a JSFX slot's graphics (nil without graphics, or without the app's UI).
        func graphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
            windows?.jsfxRenderers.renderer(slotID, model: self, embedded: false)
        }

        /// The renderer of a JSFX slot's embedded view (mixer slots): the plugin draws at the
        /// slot's size with `gfx_ext_flags & 1` set, like in REAPER's track and mixer panels.
        func embeddedGraphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
            windows?.jsfxRenderers.renderer(slotID, model: self, embedded: true)
        }
    }
#endif
