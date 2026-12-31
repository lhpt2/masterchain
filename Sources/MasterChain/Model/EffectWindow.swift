import AppKit
import AudioToolbox
import Foundation
import MasterChainCore

/// What the model needs from an effect's own window (plugin graphics or EQ).
@MainActor
protocol EffectWindow: AnyObject {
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
protocol RackWindow: AnyObject {
    /// Position, size and placement, to remember open racks and save them with chains.
    var rackState: ChainPreset.RackWindowState { get }
    func show(placement: RackPlacement, activate: Bool)
    func apply(_ placement: RackPlacement)
    func restoreFrame(_ frame: NSRect)
    func close()
}

/// What an effect's own window shows.
enum EffectWindowContent {
    /// Its own view (JSFX graphics, the EQ).
    case own
    /// That CLAP instance's interface.
    case clap(AnyObject)
    /// That Audio Unit's interface.
    case audioUnit(AnyObject)
}

/// What the model hands the app (`AppUI.makePluginWindow`) to make an effect's own window.
@MainActor
struct PluginWindowRequest {
    enum Kind {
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

    let kind: Kind
    let title: String
    let slotID: UUID
    let placement: RackPlacement
    let showPlacementControls: Bool
    let showGainStaging: Bool
    /// JSFX: the graphics follow the window's size.
    let reflow: Bool
    let onPlacementChange: (RackPlacement) -> Void
    let onGainStagingChange: (Bool) -> Void
    let onReflowChange: (Bool) -> Void
    let onHidePlacementControls: () -> Void
    let onClose: () -> Void
}
