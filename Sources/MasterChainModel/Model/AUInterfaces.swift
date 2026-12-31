#if AUDIO_UNITS
    import AppKit
    import Foundation

    /// What the app keeps of the Audio Units' interfaces – asked for once per slot and then moved
    /// between the places that show it: many plugins have only one interface, and asking again moves
    /// it away from where it is shown, leaves that place empty, or even crashes them. Bookkeeping of
    /// `RouterModel` (RouterModel_Plugins.swift); no view watches it.
    @MainActor
    package final class AUInterfaces {
        /// Each Audio Unit's interface, per slot (with the unit it belongs to).
        package var controllers: [UUID: (unit: ObjectIdentifier, controller: NSViewController)] = [:]
        /// Slots whose kept interface was handed to a place already (it is never handed out twice).
        package var handedOut = Set<UUID>()
        /// Places waiting while a unit is asked for its interface (it's asked only once).
        package var requests: [UUID: [(place: String, completion: (NSViewController?) -> Void)]] = [:]
        /// Units that gave no interface when asked.
        package var withoutInterface: Set<ObjectIdentifier> = []
        /// Units that gave an interface once: when one gives none on a later request (it may hand
        /// out only one, until the old one is gone), it is asked again a moment later.
        package var hadInterface: Set<ObjectIdentifier> = []
        /// The interface last closed per slot (never shown again: iPlug2 plugins crash then). A unit
        /// that hands it out again counts as giving none.
        package var closedControllers: [UUID: WeakController] = [:]
        /// Units loaded anew for an interface that haven't given it yet: not loaded anew again.
        package var freshUnits: Set<ObjectIdentifier> = []
        /// The last picture of each interface, for the previews (taken at most once a second: drawing
        /// a plugin's interface off-screen can be slow).
        package var snapshots: [UUID: (time: Date, image: NSImage)] = [:]
    }

    /// A weak reference to an interface (to recognize it, without keeping it alive).
    package final class WeakController {
        package weak var value: NSViewController?
        package init(_ value: NSViewController) {
            self.value = value
        }
    }
#endif
