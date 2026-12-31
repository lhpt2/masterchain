import AppKit
import AudioToolbox
import Foundation
import MasterChainCore

/// What the model needs from an effect's own window (plugin graphics or EQ).
@MainActor
package protocol EffectWindow: AnyObject {
    /// Position, size and options, to remember open windows and save them with chains.
    var windowState: ChainPreset.WindowState { get }
    /// Called when position, size, placement or gain staging changed.
    var onChange: (() -> Void)? { get set }
    func show()
    func close()
    func setTitle(_ title: String)
    func setPlacementControlsVisible(_ visible: Bool)
    func restoreFrame(_ frame: NSRect)
    /// What it shows: its own view, or a plugin instance (it closes when the slot gets another).
    var shows: EffectWindowContent { get }
}

/// What the model needs from a rack window (a chain's effects side by side, or all chains).
@MainActor
package protocol RackWindow: AnyObject {
    /// Position, size and placement, to remember open racks and save them with chains.
    var rackState: ChainPreset.RackWindowState { get }
    func show(placement: RackPlacement, activate: Bool)
    func apply(_ placement: RackPlacement)
    func restoreFrame(_ frame: NSRect)
    func close()
}

/// What an effect's own window shows.
package enum EffectWindowContent {
    /// Its own view (JSFX graphics, the EQ).
    case own
    /// That CLAP instance's interface.
    case clap(AnyObject)
    /// That Audio Unit's interface.
    case audioUnit(AnyObject)
}

/// What the model hands the app (`AppUI.makePluginWindow`) to make an effect's own window.
@MainActor
package struct PluginWindowRequest {
    package enum Kind {
        /// The JSFX plugin's graphics (its renderer is the app's).
        case jsfx
        case eq
        #if AUDIO_UNITS
            case audioUnit(AUAudioUnit)
        #endif
        #if CLAP
            case clap(CLAPNode)
        #endif
    }

    package let kind: Kind
    package let title: String
    package let slotID: UUID
    package let placement: RackPlacement
    package let showPlacementControls: Bool
    package let showGainStaging: Bool
    /// JSFX: the graphics follow the window's size.
    package let reflow: Bool
    package let onPlacementChange: (RackPlacement) -> Void
    package let onGainStagingChange: (Bool) -> Void
    package let onReflowChange: (Bool) -> Void
    package let onHidePlacementControls: () -> Void
    package let onClose: () -> Void
}
