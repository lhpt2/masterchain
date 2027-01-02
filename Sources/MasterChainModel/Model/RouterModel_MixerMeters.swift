import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The mixer's meters: peaks and RMS of the mixes, sources and outputs, falling smoothly.
extension RouterModel {
    /// An input mix's meter levels (left, right; linear), for the meters (called per frame).
    package func mixMeters(_ index: Int) -> (left: Float, right: Float) {
        falling(router.takeMixMeters(index), key: "mix-\(index)")
    }

    /// A multichannel mix's meters, one per channel (peak, RMS; linear): from its lanes in the
    /// engine. A mix of two channels or fewer: nil (its two meters, `mixMeters`).
    /// Whether the mixer shows a mix as multichannel (a meter per channel, the channel matrix):
    /// only while one of its multichannel sources shows a strip per channel – one hidden as idle
    /// (the mixer's "Show idle" options) leaves it a plain stereo mix there.
    package func showsWide(_ mix: InputMix) -> Bool {
        guard !mix.playsStereo else { return false }
        let idleDevices = Stored.defaults.object(forKey: Keys.mixerShowsIdleDevices) as? Bool ?? false
        let idleSources = Stored.defaults.object(forKey: Keys.mixerShowsIdleSources) as? Bool ?? true
        return mix.sources.contains { source in
            source.kind != .others && source.strips > 1 && !source.intoStereo && !isGoneMasterChainDevice(source.kind)
                && (idleDevices || !isIdleDevice(source.kind)) && (idleSources || !isIdleApp(source.kind))
        }
    }

    package func mixChannelMeters(_ index: Int) -> [(peak: Float, rms: Float)]? {
        let mixes = router.mixes
        guard index < mixes.count, mixes[index].channels > 2, showsWide(mixes[index]) else { return nil }
        let mix = mixes[index]
        let lanes = index < router.engineLanes.count ? router.engineLanes[index] : [index]
        let peaks = lanes.enumerated().map { lane, engineMix in
            (falling(router.takeMixMeters(engineMix), key: "mix-\(index)-lane\(lane)"), router.mixRMS(engineMix))
        }
        return (0 ..< mix.channels).map { channel in
            let place = mix.place(ofChannel: channel)
            guard place.lane < peaks.count else { return (0, 0) }
            let (peak, rms) = peaks[place.lane]
            return place.side == 0 ? (peak.left, rms.left) : (peak.right, rms.right)
        }
    }

    /// A mix's source's level after its chain (left, right; linear), for the meters. Sources
    /// sharing a chain share it: read by one meter per mix (`mix`), each falling on its own.
    package func sourceMeters(_ source: MixSource, in mix: UUID) -> (left: Float, right: Float) {
        guard let index = sourceIndex(source.chainKey) else { return (0, 0) }
        // The engine's peaks reset when read: meters of other mixes in the same frame reuse them.
        let key = source.chainKey
        let now = Date()
        let peaks: (left: Float, right: Float)
        if let cached = sourcePeaks[key], now.timeIntervalSince(cached.time) < 0.02 {
            peaks = (cached.left, cached.right)
        } else {
            peaks = router.takeSourceMeters(index)
            sourcePeaks[key] = (peaks.left, peaks.right, now)
        }
        return falling(peaks, key: "source-\(mix)-\(key)")
    }

    /// An output pair's meter levels (left, right; linear, after its volume), for the meters.
    /// An output pair's RMS level (left, right; linear).
    /// A source's place in the engine by its chain key (cached until the mixes change).
    package func sourceIndex(_ chainKey: String) -> Int? {
        if sourceIndexCache == nil {
            var map: [String: Int] = [:]
            for (index, source) in mixSources.enumerated() where map[source.chainKey] == nil {
                map[source.chainKey] = index
            }
            sourceIndexCache = map
        }
        return sourceIndexCache?[chainKey]
    }

    package func outputRMS(_ pair: Int) -> (left: Float, right: Float) {
        // Once per frame for all strips (each asked for every channel).
        let now = Date()
        if now.timeIntervalSince(channelRMSRead.time) > 0.015 {
            channelRMSRead = (router.channelRMS(), now)
        }
        let rms = channelRMSRead.rms
        let left = 2 * pair < rms.count ? rms[2 * pair] : 0
        let right = 2 * pair + 1 < rms.count ? rms[2 * pair + 1] : left
        return (left, right)
    }

    package func outputMeters(_ pair: Int) -> (left: Float, right: Float) {
        let now = Date()
        if now.timeIntervalSince(channelPeaks.time) > 0.015 {
            channelPeaks = (router.takeChannelMeters(), now)
        }
        let peaks = channelPeaks.peaks
        let left = 2 * pair < peaks.count ? peaks[2 * pair] : 0
        let right = 2 * pair + 1 < peaks.count ? peaks[2 * pair + 1] : left
        return falling((left, right), key: "out-\(pair)")
    }

    package func falling(_ peaks: (left: Float, right: Float), key: String) -> (left: Float, right: Float) {
        meters.falling(peaks, key: key)
    }
}
