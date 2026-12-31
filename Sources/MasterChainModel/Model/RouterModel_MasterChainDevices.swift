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

/// MasterChain's own audio devices (what other applications play to, to be mixed).
extension RouterModel {
    /// Makes the MasterChain audioState.devices other applications (browser tabs) can play to, on the
    /// selected interface.
    package func createMasterChainDevices(quietly: Bool = false) {
        guard let interface = selectedDevice?.uid else {
            if !quietly {
                audioState.errorMessage = String(localized: "Please select an output device.")
            }
            return
        }
        // The interface behind MasterChain's outputs (their clock interface).
        let hardware = StereoRouter.subDevices(of: interface)?.main ?? interface
        if let error = MasterChainDevices.create(on: hardware) {
            audioState.errorMessage = error
        }
        if !MasterChainDevices.existing().isEmpty { defaults.set(true, forKey: Keys.masterChainDevicesMade) }
        refreshDevices()
    }

    /// What the settings say about the standard devices changed: made now if they are wanted and
    /// something is missing (fewer or none: the extra ones stay, to remove in the mixer's menu).
    /// `atLaunch`: none made when there are none – made once and all removed since (in Audio
    /// MIDI Setup, or by hand), they stay away until you make them (mixer, Settings → Audio).
    package func masterChainDevicesSettingChanged(atLaunch: Bool = false) {
        // "MasterChain System" is always there (the system output while MasterChain runs).
        guard MasterChainDevices.count > 0 || CA.deviceID(forUID: MasterChainDevices.systemUID) == nil else { return }
        let existing = MasterChainDevices.existing()
        if atLaunch, existing.isEmpty, defaults.bool(forKey: Keys.masterChainDevicesMade) { return }
        guard MasterChainDevices.usable().count < MasterChainDevices.count || CA.deviceID(forUID: MasterChainDevices.systemUID) == nil else { return }
        createMasterChainDevices(quietly: true)
    }

    /// Whether "MasterChain System" is to be the system output now (Settings → Audio, default on).
    package var systemOutputOnMasterChain: Bool {
        Stored.bool(Keys.systemOutputOnMasterChain, true)
    }

    /// The system output on "MasterChain System": an interface unplugged then never changes the
    /// system output, so the tap never has to follow it (audio set up anew, or with own streams
    /// the taps changed live – each change a dropout). The one before is remembered.
    package func moveSystemOutputToMasterChain() {
        guard systemOutputOnMasterChain else { return restoreSystemOutput() }
        if CA.deviceID(forUID: MasterChainDevices.systemUID) == nil {
            createMasterChainDevices(quietly: true)
        }
        guard let current = CA.defaultOutputDeviceUID(), current != MasterChainDevices.systemUID,
              CA.deviceID(forUID: MasterChainDevices.systemUID) != nil else { return }
        defaults.set(current, forKey: Keys.systemOutputBefore)
        if !CA.setDefaultOutputDevice(uid: MasterChainDevices.systemUID) {
            audioState.errorMessage = String(localized: "The system output could not be set to “\(MasterChainDevices.systemName)”. Choose it in System Settings → Sound.")
        }
    }

    /// The system output back to the one before "MasterChain System" (quitting, or the setting
    /// off), if it is still on it and the other one is there.
    package func restoreSystemOutput() {
        guard let before = defaults.string(forKey: Keys.systemOutputBefore) else { return }
        defaults.removeObject(forKey: Keys.systemOutputBefore)
        if CA.defaultOutputDeviceUID() == MasterChainDevices.systemUID, CA.deviceID(forUID: before) != nil {
            _ = CA.setDefaultOutputDevice(uid: before)
        }
    }

    /// Removes the MasterChain audioState.devices and makes them anew on the selected interface (same
    /// UIDs and names): for a device that misbehaves. Applications playing to them stop.
    package func recreateMasterChainDevices() {
        MasterChainDevices.remove()
        createMasterChainDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains(where: { $0.hasPrefix("device:") }) {
            scheduleRestart(reason: "MasterChain devices made anew")
        }
    }

    /// Adds a MasterChain device to the standard ones (Tab 5, 6, …), on the selected interface.
    package func addMasterChainDevice() {
        guard let interface = selectedDevice?.uid else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            return
        }
        if let error = MasterChainDevices.add(on: StereoRouter.subDevices(of: interface)?.main ?? interface) {
            audioState.errorMessage = error
        }
        refreshDevices()
    }

    /// Whether a source is a MasterChain device that isn't there (any more): removed, or deleted
    /// in Audio MIDI Setup. Not shown (mixer, matrix, graph); its place in the mixes stays, in
    /// case a device with that UID is made again ("Make all MasterChain devices anew").
    package func isGoneMasterChainDevice(_ kind: MixSource.Kind) -> Bool {
        guard case let .device(uid, _) = kind, uid.hasPrefix(MasterChainDevices.uidPrefix) else { return false }
        return !MasterChainDevices.usable().contains { $0.uid == uid }
    }

    /// Removes an added MasterChain device, and its source from the mixes.
    package func removeMasterChainDevice(_ uid: String) {
        MasterChainDevices.removeAdded(uid)
        let key = MixSource.Kind.device(uid: uid, name: "").key
        if inputMixes.contains(where: { $0.sources.contains { $0.kind.key == key } }) {
            inputMixes = inputMixes.map { mix in
                var mix = mix
                mix.sources.removeAll { $0.kind.key == key }
                return mix
            }
        }
        refreshDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains("device:\(uid)") {
            scheduleRestart(reason: "MasterChain device removed")
        }
    }

    /// Renames a MasterChain device (empty: its default name); the mixes' sources follow.
    package func renameMasterChainDevice(_ uid: String, to name: String) {
        let result = MasterChainDevices.rename(uid, to: name)
        if let error = result.error {
            audioState.errorMessage = error
        }
        let newName = MasterChainDevices.existing().first { $0.uid == uid }?.name ?? name
        func renamed(_ mix: InputMix) -> InputMix {
            var mix = mix
            for index in mix.sources.indices {
                if case let .device(deviceUID, _) = mix.sources[index].kind, deviceUID == uid {
                    mix.sources[index].kind = .device(uid: uid, name: newName)
                }
            }
            return mix
        }
        inputMixes = inputMixes.map(renamed)
        refreshDevices()
        // Renamed in place: nothing else changes. Made anew (another device for Core Audio,
        // the same UID): its taps take it again live – audio is set up anew only if Core Audio
        // doesn't take that.
        if result.madeAnew, audioState.isRunning, !router.retapDevice(uid) {
            scheduleRestart(reason: "MasterChain device renamed")
        }
    }
}
