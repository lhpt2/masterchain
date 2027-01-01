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


/// The combined interfaces as set up and edited (Settings → Audio).
extension RouterModel {
    package func syncInterfaceCombination() {
        rehomeDevices()
        guard var combination = InterfaceCombination.current, !combination.members.isEmpty else { return }
        let before = combination
        combination.refreshMembers(from: CA.outputDevices().filter { !InterfaceCombination.isCombined($0.uid) })
        if combination != before {
            InterfaceCombination.current = combination
        }
        if !combination.deviceIsCurrent, let error = combination.apply() {
            audioState.errorMessage = error
        }
    }

    /// MasterChain plays on outputs of its own – the channel list of the combination (Settings →
    /// Audio), with interfaces behind them. The first time: the default output's interface
    /// behind them, its channels the outputs.
    package func setUpOwnOutputs() {
        if InterfaceCombination.current?.members.isEmpty ?? true {
            var combination = InterfaceCombination()
            // An interface with several outputs (else the default output).
            let interfaces = audioState.devices.filter { !InterfaceCombination.isCombined($0.uid) }
            if let device = interfaces.first(where: { $0.outputChannels >= 4 })
                ?? interfaces.first(where: { $0.uid == CA.defaultOutputDeviceUID() }) ?? interfaces.first
            {
                combination.members = [.init(uid: device.uid, name: device.name,
                                             outputNames: device.channelNames, inputNames: device.inputNames)]
                combination.outputChannels = InterfaceCombination.inOrder(combination.members, inputs: false)
                combination.inputChannels = InterfaceCombination.inOrder(combination.members, inputs: true)
            }
            // One interface: no extra device for other applications.
            combination.publishesDevice = false
            InterfaceCombination.current = combination
        }
        guard selectedUID != InterfaceCombination.uid else { return }
        selectedUID = InterfaceCombination.uid
        defaults.set(InterfaceCombination.uid, forKey: Keys.device)
        refreshDevices()
    }

    /// Your name for one of MasterChain's channels (0-based `number`; empty: the interface
    /// channel's name again). Taken at once – no new audio setup – into the combination in use
    /// and the one being edited.
    package func renameCombinedChannel(_ number: Int, inputs: Bool, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let value: String? = trimmed.isEmpty ? nil : trimmed
        func renamed(_ combination: InterfaceCombination, like reference: InterfaceCombination.Channel?) -> InterfaceCombination? {
            var list = combination.channels(inputs: inputs)
            guard number < list.count else { return nil }
            // In the other list: only where the same interface channel is at that number.
            if let reference, list[number].device != reference.device || list[number].index != reference.index {
                return nil
            }
            list[number].name = value
            var changed = combination
            if inputs {
                changed.inputChannels = list
            } else {
                changed.outputChannels = list
            }
            return changed
        }
        let edited = audioState.editedInterfaceCombination
        let current = InterfaceCombination.current
        let reference = (edited ?? current).flatMap { number < $0.channels(inputs: inputs).count ? $0.channels(inputs: inputs)[number] : nil }
        if let edited, let changed = renamed(edited, like: nil) {
            audioState.editedInterfaceCombination = changed
        }
        if let current, let changed = renamed(current, like: edited == nil ? nil : reference) {
            InterfaceCombination.current = changed
        }
        refreshDevices()
    }

    package var interfaceCombinationEdited: Bool {
        audioState.editedInterfaceCombination.map { $0 != (InterfaceCombination.current ?? InterfaceCombination()) } ?? false
    }

    package func applyEditedInterfaceCombination() {
        guard let edited = audioState.editedInterfaceCombination, interfaceCombinationEdited else { return }
        setInterfaceCombination(edited.members.isEmpty ? nil : edited)
        audioState.editedInterfaceCombination = nil
    }

    /// Settings → Audio: the combination changed – kept, its device made anew, played on.
    package func setInterfaceCombination(_ combination: InterfaceCombination?) {
        // Playing on it: the applications silent from now on – remaking the device already
        // takes MasterChain's output away (released once audio has started again).
        let restarts = audioState.isRunning && InterfaceCombination.isCombined(selectedUID)
        if restarts {
            holdStartSilence()
        }
        InterfaceCombination.current = combination
        if let combination, !combination.members.isEmpty {
            if let error = combination.apply() {
                audioState.errorMessage = error
            }
        } else {
            InterfaceCombination.destroyDevice()
        }
        refreshDevices()
        // Its mono and surround outputs (Settings → Audio, the channel list).
        applyOutputGains()
        pushMonoPairs()
        pushLimits()
        // Inputs that would feed back now (or no longer): the mixes as the engine runs them.
        mixesChanged()
        if audioState.isRunning, InterfaceCombination.isCombined(selectedUID) {
            start()
        } else if restarts {
            StartSilencer.release()
        }
    }
}
