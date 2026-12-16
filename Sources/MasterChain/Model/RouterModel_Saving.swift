import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Keeping the setup: the mixes and chains written to the working copy (what changed, when), the
/// safety mute, loading the mixes.
extension RouterModel {
    func mixesChanged() {
        sourceIndexCache = nil
        refreshFeedbackInputs()
        guard !changingMixes else { return }
        // Everything else plays in a mix, whatever changed (a mix removed).
        ensureEverythingElse()
        // Worked out once here (each step of a fader drag comes through).
        let mixes = engineMixes
        if router.setCapturedApps(InputMixStorage.captures(mixes)) {
            scheduleRestart(reason: "applications of the input mixes")
        }
        router.setMixes(mixes)
        // Left out: said once (until it is fixed).
        // Sources that would feed back stay silent (`engineMixes`); the input matrix marks them.
        // Only a change of the sources (whose chains run) rebuilds the chains, not every
        // volume step.
        let sources = InputMixStorage.sources(mixes)
        // The mixes' chains are addressed by the mixes' order.
        let mixIDs = inputMixes.map(\.id)
        if sources != pushedSources || mixIDs != pushedMixIDs {
            pushedSources = sources
            pushedMixIDs = mixIDs
            pushAutoGain()
            if !capturingStates {
                pushEffects()
            }
        }
        scheduleMixesSave()
    }

    /// What the safety mute silenced, from the engine (checked every second).
    func checkSafetyMute() {
        let tripped = router.safetyTripped()
        guard tripped != audioState.safetyMuted else { return }
        let new = tripped & ~audioState.safetyMuted
        audioState.safetyMuted = tripped
        // Newly silenced: said at once, where the user looks (and in the menu and the mixer).
        if new != 0 {
            let pairs = safetyMutedPairs(new).map { pairLabel($0) }.joined(separator: ", ")
            Log.audio.note("safety mute: outputs %@ went over %.0f dBFS", pairs, safetyLimitDB)
            hud.show(message: String(localized: "Outputs \(pairs) muted for safety"), symbol: "exclamationmark.octagon.fill")
        }
    }

    /// (A method: assigned in `init` itself, `didSet` wouldn't run.)
    func loadMixes() {
        let setup = InputMixStorage.decode(defaults.data(forKey: Keys.inputMixes))
        sourceChains = setup.chains
        loadSourceInputGains()
        // Names saved with spaces at their ends (before they were trimmed) without them.
        inputMixes = setup.mixes.map { mix in
            var mix = mix
            mix.name = mix.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return mix
        }
        mixerState.mixesLoaded = true
        ensureEverythingElse()
    }

    func writeMixes() {
        let setup = InputMixSetup(mixes: inputMixes, chains: sourceChains)
        if let data = InputMixStorage.encode(setup) {
            defaults.set(data, forKey: Keys.inputMixes)
        }
    }

    func writeEffects() {
        if let data = EffectStorage.encode(pairEffects) {
            store(data, Keys.effects)
        }
    }
}
