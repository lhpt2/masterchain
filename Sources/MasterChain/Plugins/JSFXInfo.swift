import Foundation
import MasterChainCore

/// What the editor needs to know about a loaded JSFX plugin.
struct JSFXInfo: Equatable {
    var name: String
    var author: String
    var inputs: Int
    var outputs: Int
    var sliders: [JSFXSlider]
    /// Has its own graphics (`@gfx`) that this version shows (never without `Features.jsfxGraphics`).
    var hasGraphics: Bool
    /// The plugin's own preset library (`.rpl` next to it), or "" if it has none.
    var factoryBankPath: String
}

struct JSFXLoadError: LocalizedError {
    let message: String
    var errorDescription: String? {
        message
    }
}
