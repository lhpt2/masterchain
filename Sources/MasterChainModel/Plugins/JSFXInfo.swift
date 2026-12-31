import Foundation
import MasterChainCore

/// What the editor needs to know about a loaded JSFX plugin.
package struct JSFXInfo: Equatable {
    package var name: String
    package var author: String
    package var inputs: Int
    package var outputs: Int
    package var sliders: [JSFXSlider]
    /// Has its own graphics (`@gfx`).
    package var hasGraphics: Bool
    /// The plugin's own preset library (`.rpl` next to it), or "" if it has none.
    package var factoryBankPath: String
}

package struct JSFXLoadError: LocalizedError {
    package let message: String
    package var errorDescription: String? {
        message
    }
}
