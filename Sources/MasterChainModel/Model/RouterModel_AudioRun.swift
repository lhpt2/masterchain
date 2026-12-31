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


/// Audio started, stopped and set up anew.
extension RouterModel {
    package func toggleRunning() {
        audioState.isRunning || audioState.isStarting ? stop() : start()
    }

    /// Mutes the other applications while audio is set up – only once the permissions it needs
    /// are granted: their dialogs would otherwise come up while the Mac is silent (and the
    /// silencing tap itself would ask for the recording permission first).
    package func holdStartSilence() {
        guard defaults.bool(forKey: Keys.audioCaptureGranted),
              !usesInputs || InputAccess.isGranted else { return }
        StartSilencer.hold()
    }

    package func start() {
        refreshFeedbackInputs(force: true)
        audioState.errorMessage = nil
        // Nothing plays past MasterChain while it sets up (released in `started`).
        if selectedDevice != nil {
            holdStartSilence()
        }
        guard selectedDevice != nil else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            audioState.phase = audioState.phase.setupEnded(running: audioState.isRunning)
            catchUpOnDeviceList()
            return
        }
        // Right after a stop, Core Audio still needs a moment: wait for it without blocking
        // the interface (the menu bar stays responsive).
        pendingStart?.cancel()
        let wait = router.settleTime()
        guard wait > 0 else { return startNow() }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.startNow() } }
        pendingStart = item
        audioState.phase = audioState.phase.waitingToSetUp
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func startNow() {
        pendingStart = nil
        guard let device = selectedDevice else { return }
        audioState.combinationPresentAtStart = InterfaceCombination.current?.presentUIDs ?? []
        // Before the taps are made: they tap the system output.
        moveSystemOutputToMasterChain()
        audioState.phase = audioState.phase.settingUp
        let uid = device.uid
        // Set up off the main thread (Core Audio can take its time): the menu bar stays
        // responsive meanwhile and shows that audio is starting.
        // On "MasterChain System": that one tapped, even if Core Audio reports the new system
        // output a moment later (the tap would sit on the one before – nothing to hear).
        let systemOutput = systemOutputOnMasterChain && CA.deviceID(forUID: MasterChainDevices.systemUID) != nil ? MasterChainDevices.systemUID : nil
        router.start(outputDeviceUID: uid, captureUID: captureDevice?.uid ?? systemOutput, captureAll: capturesAllDevices, before: {
            // The MasterChain devices back where they wait while MasterChain runs (handed to the
            // stereo mix's device when it quit).
            MasterChainDevices.takeBack(playingOn: StereoRouter.subDevices(of: uid)?.main ?? uid)
        }) { [weak self] error in
            MainActor.assumeIsolated { self?.started(error) }
        }
    }

    /// The router is done setting up (`error` nil: audio runs).
    private func started(_ error: Error?) {
        defer { catchUpOnDeviceList() }
        // Running (its tap has the applications), or not trying again: they may play.
        let retries = selectedDevice != nil && defaults.bool(forKey: Keys.running) && audioState.startRetries < 3
        if error == nil || !retries {
            StartSilencer.release()
        }
        if let error {
            audioState.phase = .stopped
            audioState.errorMessage = error.localizedDescription
            retryFailedStart()
            return
        }
        audioState.startRetries = 0
        audioState.capturing = captureKey
        audioState.phase = .running
        defaults.set(true, forKey: Keys.audioCaptureGranted)
        pushEffects() // filters depend on the device's sample rate
        defaults.set(true, forKey: Keys.running)
        measureLatencies()
        applyOutputDelays()
        applyOutputGains()
        applyNewOutputDefaultChains()
        checkSystemOutput()
        checkInputAccess()
    }

    package func scheduleRestart(reason: String) {
        if reason == "overloads" {
            let now = Date()
            overloadRestarts = overloadRestarts.filter { now.timeIntervalSince($0) < 300 }
            guard overloadRestarts.count < 2 else { return }
            overloadRestarts.append(now)
        }
        restartLater.schedule { [weak self] in
            guard let self, audioState.isRunning else { return }
            Log.model.note("restarting audio (%@)", reason)
            start()
        }
    }

    package func stop() {
        restartLater.cancel()
        pendingStart?.cancel()
        pendingStart = nil
        router.stop()
        StartSilencer.release()
        audioState.phase = .stopped
        defaults.set(false, forKey: Keys.running)
    }
}
