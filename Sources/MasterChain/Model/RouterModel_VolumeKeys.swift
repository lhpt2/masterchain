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


/// The volume keys (they set the outputs' volumes) and their permission.
extension RouterModel {
    // MARK: Volume keys

    func openAccessibilitySettings() {
        MediaKeyTap.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func updateMediaKeyTap(prompt: Bool) {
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
    func handleVolumeKey(_ key: VolumeKey, isDown: Bool, fine: Bool) -> Bool {
        // Outputs nothing is routed to stay as they are (unless set otherwise in Settings).
        var following = pairVolumes
        if !audioState.volumeKeysChangeIdleOutputs {
            for pair in following.indices where !pairReceivesAudio(pair) {
                following[pair].followsVolumeKeys = false
            }
        }
        // Only take over the keys while MasterChain plays and at least one pair follows them.
        guard audioState.isRunning, Volume.summary(following) != nil else { return false }
        guard isDown else { return true }

        let changed = Volume.apply(key, fine: fine, to: following)
        pairVolumes = changed.indices.map { pair in
            var volume = changed[pair]
            volume.followsVolumeKeys = pairVolumes[pair].followsVolumeKeys
            return volume
        }
        if let summary = Volume.summary(changed) {
            let labels = changed.indices.filter { changed[$0].followsVolumeKeys }.map(pairLabel)
            hud.show(level: summary.level, muted: summary.muted, label: labels.joined(separator: " · "))
        }
        return true
    }
}
