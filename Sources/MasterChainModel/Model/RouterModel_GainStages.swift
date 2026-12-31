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

// MARK: Gain stages (a strip's tooltip)

extension RouterModel {
    /// What a chain's gain staging adds (each effect's input and output gain, the automatic gain
    /// while on; not what the plugins themselves do), in dB; 0 while it is bypassed.
    package func chainGainDB(_ index: Int) -> Double {
        guard !isChainBypassed(index) else { return 0 }
        var db = 0.0
        for slot in chain(for: index) where !slot.bypassed {
            db += slot.inputGain + slot.outputGain
        }
        if isAutoGainOn(index) {
            db += autoGainDB(index)
        }
        return db
    }

    /// A source's gain stages in a mix, and their sum: "In +0.0 · FX −1.5 · Fader −6.0 · Mix
    /// −3.0 = −10.5 dB".
    package func gainStages(of source: MixSource, in mix: InputMix) -> String {
        var stages: [(String, Double)] = [(String(localized: "In"), sourceInputGain(source.chainKey))]
        if let chain = sourceChain(of: source) {
            stages.append((String(localized: "FX"), chainGainDB(chain)))
        }
        stages.append((String(localized: "Fader"), source.muted || source.gainDB <= MixSource.gainRange.lowerBound ? -.infinity : source.gainDB))
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    /// A mix's gain stages: its chain's gain staging and its fader.
    package func gainStages(of mix: InputMix) -> String {
        var stages: [(String, Double)] = []
        if let chain = mixChain(of: mix.id) {
            stages.append((String(localized: "FX"), chainGainDB(chain)))
        }
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    package static func gainStagesText(_ stages: [(String, Double)]) -> String {
        func db(_ value: Double) -> String {
            value.isFinite ? String(format: "%+.1f", value) : "−∞"
        }
        let total = stages.reduce(0.0) { $0 + $1.1 }
        let parts = stages.map { "\($0.0) \(db($0.1))" }.joined(separator: " · ")
        return String(localized: "Gain stages: \(parts) = \(db(total)) dB")
    }
}
