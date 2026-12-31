import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Keeping the setup: the mixes and chains written to the working copy (what changed, when), the
/// safety mute, loading the mixes.
extension RouterModel {
    package func mixesChanged() {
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
    package func checkSafetyMute() {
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
    package func loadMixes() {
        #if MINIMAL
            // Its own: the other editions' mixes stay as they are (the same settings).
            let saved = defaults.data(forKey: Keys.minimalMix) ?? defaults.data(forKey: Keys.inputMixes)
            let setup = InputMixStorage.decode(saved)
        #else
            let setup = InputMixStorage.decode(defaults.data(forKey: Keys.inputMixes))
        #endif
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

    package func writeMixes() {
        let setup = InputMixSetup(mixes: inputMixes, chains: sourceChains)
        if let data = InputMixStorage.encode(setup) {
            #if MINIMAL
                defaults.set(data, forKey: Keys.minimalMix)
            #else
                defaults.set(data, forKey: Keys.inputMixes)
            #endif
        }
    }

    /// The minimal edition's mixes: one, everything that plays as it is (the stereo sum) – the
    /// one of `mixes` that plays everything else keeps its place on the outputs.
    package static func minimalMixes(_ mixes: [InputMix]) -> [InputMix] {
        var mix = mixes.first { $0.sources.contains { $0.kind == .others } } ?? mixes.first ?? InputMix(name: "")
        // Only what its menu bar shows counts: levels, pan and mutes of the full version
        // (no fader for them here) are left at their defaults, not loaded quieter.
        mix.sources = [MixSource(kind: .others)]
        mix.volumeDB = 0
        mix.pan = 0
        mix.muted = false
        mix.solo = false
        mix.intoMixes = []
        mix.intoRoutes = [:]
        if mix.outputPairs.isEmpty {
            mix.setRoutes(InputMix.RouteBit.straight, onPair: 0)
        }
        return [mix]
    }

    package func writeEffects() {
        if let data = EffectStorage.encode(pairEffects) {
            store(data, Keys.effects)
        }
    }
}
