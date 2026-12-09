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

/// MasterChain's own audio devices (what other applications play to, to be mixed).
extension RouterModel {
    /// Makes the MasterChain audioState.devices other applications (browser tabs) can play to, on the
    /// selected interface.
    func createMasterChainDevices(quietly: Bool = false) {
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
    func masterChainDevicesSettingChanged(atLaunch: Bool = false) {
        guard MasterChainDevices.count > 0 else { return }
        let existing = MasterChainDevices.existing()
        if atLaunch, existing.isEmpty, defaults.bool(forKey: Keys.masterChainDevicesMade) { return }
        guard MasterChainDevices.usable().count < MasterChainDevices.count else { return }
        createMasterChainDevices(quietly: true)
    }

    /// Removes the MasterChain audioState.devices and makes them anew on the selected interface (same
    /// UIDs and names): for a device that misbehaves. Applications playing to them stop.
    func recreateMasterChainDevices() {
        MasterChainDevices.remove()
        createMasterChainDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains(where: { $0.hasPrefix("device:") }) {
            scheduleRestart(reason: "MasterChain devices made anew")
        }
    }

    /// Adds a MasterChain device to the standard ones (Tab 5, 6, …), on the selected interface.
    func addMasterChainDevice() {
        guard let interface = selectedDevice?.uid else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            return
        }
        if let error = MasterChainDevices.add(on: StereoRouter.subDevices(of: interface)?.main ?? interface) {
            audioState.errorMessage = error
        }
        refreshDevices()
    }

    /// Removes an added MasterChain device. Mixes keep its source (silent until a device with
    /// that UID is there again).
    func removeMasterChainDevice(_ uid: String) {
        MasterChainDevices.removeAdded(uid)
        refreshDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains("device:\(uid)") {
            scheduleRestart(reason: "MasterChain device removed")
        }
    }

    /// Renames a MasterChain device (empty: its default name); the mixes' sources follow.
    func renameMasterChainDevice(_ uid: String, to name: String) {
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
