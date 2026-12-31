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

    /// Returns whether the key was handled (and should not change the system volume).
    package func handleVolumeKey(_ key: VolumeKey, isDown: Bool, fine: Bool) -> Bool {
        // Outputs nothing is routed to stay as they are (unless set otherwise in Settings).
        var following = pairVolumes
        if !audioState.volumeKeysChangeIdleOutputs {
            for pair in following.indices where !pairReceivesAudio(pair) {
                following[pair].followsVolumeKeys = false
            }
        }
        // Only take over the keys while MasterChain plays and at least one pair or mix follows them.
        let keyMixes = mixIDs(audioState.volumeKeyMixes)
        guard audioState.isRunning, Volume.summary(following) != nil || !keyMixes.isEmpty else { return false }
        guard isDown else { return true }

        stepMixes(keyMixes, key: key, fine: fine)
        guard Volume.summary(following) != nil else {
            if let first = keyMixes.first, let mix = inputMixes.first(where: { $0.id == first }) {
                hud.show(level: MixVolumeStep.level(ofDB: mix.volumeDB), muted: mix.muted,
                         label: keyMixes.map { displayName(ofMix: $0) }.joined(separator: " · "))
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
            let labels = changed.indices.filter { changed[$0].followsVolumeKeys }.map(pairLabel)
            hud.show(level: summary.level, muted: summary.muted, label: labels.joined(separator: " · "))
        }
        return true
    }

    // MARK: Mixes following the volume keys or a device's buttons

    /// The mixes among stored IDs that exist (in the mixer's order).
    package func mixIDs(_ stored: [String]) -> [UUID] {
        let wanted = Set(stored)
        return inputMixes.map(\.id).filter { wanted.contains($0.uuidString) }
    }

    /// A volume key onto mixes: up/down a step in dB (and unmuted), mute toggles them all.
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
                    mix.muted = false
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
