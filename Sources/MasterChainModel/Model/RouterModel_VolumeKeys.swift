import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers


/// The volume keys (they set the outputs' volumes) and their permission.
extension RouterModel {
    // MARK: Volume keys

    package func openAccessibilitySettings() {
        MediaKeyTap.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    package func updateMediaKeyTap(prompt: Bool) {
        permissionTimer?.invalidate()
        permissionTimer = nil

        guard volumeKeysEnabled else {
            mediaKeyTap?.stop()
            mediaKeyTap = nil
            audioState.needsAccessibilityPermission = false
            return
        }

        let tap = mediaKeyTap ?? MediaKeyTap { [weak self] key, isDown, fine in
            self?.handleVolumeKey(key, isDown: isDown, fine: fine) ?? false
        }
        mediaKeyTap = tap
        if tap.start() {
            audioState.needsAccessibilityPermission = false
            return
        }

        // No Accessibility permission yet: ask once, then retry until it is granted.
        audioState.needsAccessibilityPermission = true
        if prompt {
            MediaKeyTap.requestAccessibilityPermission()
        }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.volumeKeysEnabled, MediaKeyTap.hasAccessibilityPermission else { return }
                self.updateMediaKeyTap(prompt: false)
            }
        }
    }

    /// The pair volumes, following the keys only where the keys change them now (outputs nothing
    /// is routed to stay as they are, unless set otherwise in Settings).
    private func volumeKeyPairs() -> [PairVolume] {
        var following = pairVolumes
        if !audioState.volumeKeysChangeIdleOutputs {
            for pair in following.indices where !pairReceivesAudio(pair) {
                following[pair].followsVolumeKeys = false
            }
        }
        return following
    }

    /// What the volume keys change, as one fader (remote control): the loudest level (pairs
    /// first, else the first mix), muted if all are, and their names. `nil` if nothing follows them.
    package func volumeKeysState() -> (level: Double, muted: Bool, label: String)? {
        let following = volumeKeyPairs()
        let mixes = inputMixes.filter { mixIDs(audioState.volumeKeyMixes).contains($0.id) }
        let labels = following.indices.filter { following[$0].followsVolumeKeys }.map(numberedPairLabel) + mixes.map { displayName(ofMix: $0.id) }
        guard !labels.isEmpty else { return nil }
        let summary = Volume.summary(following)
        let level = summary?.level ?? mixes.map { MixVolumeStep.level(ofDB: $0.volumeDB) }.max() ?? 0
        let muted = (summary?.muted ?? true) && mixes.allSatisfy(\.muted)
        return (level, muted, labels.joined(separator: " · "))
    }

    /// The volume keys' color: their first output pair's, else their first mix's (the mixer's
    /// color coding, whether or not it is on: for OSC; nil: they change nothing).
    package func volumeKeysColor() -> Color? {
        let following = volumeKeyPairs()
        if let pair = following.indices.first(where: { following[$0].followsVolumeKeys }) {
            return pairColorValue(pair)
        }
        guard let first = mixIDs(audioState.volumeKeyMixes).first, let index = inputMixes.firstIndex(where: { $0.id == first }) else { return nil }
        return pairColorValue(ChainLayout.mixChain(index))
    }

    /// Moves everything the volume keys change to `position` (0…1) as one fader: each by the same
    /// amount, so their balance stays.
    package func setVolumeKeysLevel(_ position: Double) {
        guard let current = volumeKeysState() else { return }
        let delta = min(max(position, 0), 1) - current.level
        let following = volumeKeyPairs()
        for pair in following.indices where following[pair].followsVolumeKeys {
            updateVolume(for: pair) { $0.level = min(max($0.level + delta, 0), 1) }
        }
        let range = InputMix.volumeRange
        for id in mixIDs(audioState.volumeKeyMixes) {
            updateMix(id) { mix in
                let level = min(max(MixVolumeStep.level(ofDB: mix.volumeDB) + delta, 0), 1)
                mix.volumeDB = MixVolumeStep.clamp(range.lowerBound + level * (range.upperBound - range.lowerBound))
            }
        }
    }

    /// Mutes (or unmutes; `nil`: toggles) everything the volume keys change.
    package func setVolumeKeysMuted(_ on: Bool?) {
        guard let current = volumeKeysState() else { return }
        let mute = on ?? !current.muted
        let following = volumeKeyPairs()
        for pair in following.indices where following[pair].followsVolumeKeys {
            updateVolume(for: pair) { $0.muted = mute }
        }
        for id in mixIDs(audioState.volumeKeyMixes) {
            updateMix(id) { $0.muted = mute }
        }
    }

    /// Returns whether the key was handled (and should not change the system volume).
    package func handleVolumeKey(_ key: VolumeKey, isDown: Bool, fine: Bool) -> Bool {
        let following = volumeKeyPairs()
        // Only take over the keys while MasterChain plays and at least one pair or mix follows them.
        let keyMixes = mixIDs(audioState.volumeKeyMixes)
        guard audioState.isRunning, Volume.summary(following) != nil || !keyMixes.isEmpty else { return false }
        guard isDown else { return true }

        stepMixes(keyMixes, key: key, fine: fine)
        guard Volume.summary(following) != nil else {
            if let first = keyMixes.first, let mix = inputMixes.first(where: { $0.id == first }) {
                hud.show(level: MixVolumeStep.level(ofDB: mix.volumeDB), muted: mix.muted,
                         label: keyMixes.map { displayName(ofMix: $0) }.joined(separator: " · "),
                         linked: linkedOverlayNames(of: keyMixes), color: overlayColor(of: first),
                         toggleMute: { [weak self] in self?.setVolumeKeysMuted(nil) })
            }
            return true
        }
        let changed = Volume.apply(key, fine: fine, to: following)
        setPairVolumesFollowingLinks(changed.indices.map { pair in
            var volume = changed[pair]
            volume.followsVolumeKeys = pairVolumes[pair].followsVolumeKeys
            return volume
        })
        if let summary = Volume.summary(changed) {
            let pairs = changed.indices.filter { changed[$0].followsVolumeKeys }
            hud.show(level: summary.level, muted: summary.muted, label: pairs.map(numberedPairLabel).joined(separator: " · "),
                     linked: linkedOverlayNames(of: pairs.map(Self.outputStripID) + keyMixes),
                     color: pairs.first.flatMap { pairColor($0) },
                     toggleMute: { [weak self] in self?.setVolumeKeysMuted(nil) })
        }
        return true
    }

    // MARK: Mixes following the volume keys or a device's buttons

    /// The mixes among stored IDs that exist (in the mixer's order).
    /// Whether a strip (an output pair's by its strip ID, a mix) follows the volume keys – the
    /// mixer's "Volume keys" group.
    package func followsVolumeKeys(_ strip: UUID) -> Bool {
        switch faderStrip(strip) {
        case let .output(pair): pairVolumes.indices.contains(pair) && pairVolumes[pair].followsVolumeKeys
        case .mix: audioState.volumeKeyMixes.contains(strip.uuidString)
        default: false
        }
    }

    /// A strip into the volume keys' group or out of it (the same switches as the menu's and the
    /// settings').
    package func setFollowsVolumeKeys(_ strip: UUID, _ on: Bool) {
        switch faderStrip(strip) {
        case let .output(pair):
            updateVolume(for: pair) { $0.followsVolumeKeys = on }
        case .mix:
            var mixes = audioState.volumeKeyMixes.filter { $0 != strip.uuidString }
            if on { mixes.append(strip.uuidString) }
            audioState.volumeKeyMixes = mixes
        default: break
        }
    }

    /// How many strips follow the volume keys.
    package var volumeKeyStripCount: Int {
        pairVolumes.filter(\.followsVolumeKeys).count + mixIDs(audioState.volumeKeyMixes).count
    }

    package func mixIDs(_ stored: [String]) -> [UUID] {
        let wanted = Set(stored)
        return inputMixes.map(\.id).filter { wanted.contains($0.uuidString) }
    }

    /// A volume key onto mixes: up/down a step in dB (a muted one stays muted), mute toggles them all.
    package func stepMixes(_ ids: [UUID], key: VolumeKey, fine: Bool) {
        guard !ids.isEmpty else { return }
        let mixes = inputMixes.filter { ids.contains($0.id) }
        let mute = mixes.contains { !$0.muted }
        for id in ids {
            updateMix(id) { mix in
                switch key {
                case .mute: mix.muted = mute
                case .up, .down:
                    let step = fine ? MixVolumeStep.fineDB : MixVolumeStep.db
                    mix.volumeDB = MixVolumeStep.clamp(mix.volumeDB + (key == .up ? step : -step))
                }
            }
        }
    }

    /// A device's level change (0…1 scale) onto mixes, by the same share of their range.
    package func shiftMixes(_ ids: [UUID], levelDelta: Double, muted: Bool?) {
        for id in ids {
            updateMix(id) { mix in
                if abs(levelDelta) > 0.0005 {
                    mix.volumeDB = MixVolumeStep.clamp(mix.volumeDB + levelDelta * MixVolumeStep.span)
                }
                if let muted { mix.muted = muted }
            }
        }
    }

    /// Whether a mix follows the volume keys.
    package func mixFollowsVolumeKeys(_ id: UUID) -> Bool {
        audioState.volumeKeyMixes.contains(id.uuidString)
    }

    package func setMixFollowsVolumeKeys(_ id: UUID, _ follows: Bool) {
        var list = audioState.volumeKeyMixes.filter { $0 != id.uuidString }
        if follows { list.append(id.uuidString) }
        audioState.volumeKeyMixes = list
    }
}

/// Steps of a mix's fader by keys and device buttons.
package enum MixVolumeStep {
    /// A volume key's step (dB); with ⌥⇧ the fine one.
    package static let db = 2.0
    package static let fineDB = 0.5
    /// The dB a device's whole level range (0…1) stands for on a mix.
    package static let span = 48.0

    package static func clamp(_ db: Double) -> Double {
        min(max(db, InputMix.volumeRange.lowerBound), InputMix.volumeRange.upperBound)
    }

    /// A mix's volume as 0…1 for the on-screen display.
    package static func level(ofDB db: Double) -> Double {
        let range = InputMix.volumeRange
        return (clamp(db) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }
}
