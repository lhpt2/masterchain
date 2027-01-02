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

/// Launching: what happens once Core Audio answers (devices, own outputs, chains, mixes, audio,
/// windows), and the check of the input access.
extension RouterModel {
    /// The launch once Core Audio answers (see `init`): devices, outputs, chains, mixes, audio,
    /// windows. Until then the menu shows only that MasterChain is starting (nothing to change,
    /// nothing saved over).
    package func finishLaunch() {
        let began = Date()
        refreshDevices()
        // MasterChain plays on outputs of its own (the combination's channels).
        setUpOwnOutputs()
        // The standard MasterChain devices, if the settings want them (not anew when all were
        // removed).
        masterChainDevicesSettingChanged(atLaunch: true)
        #if AUDIO_UNITS
            // Audio Units of the extra folders, before the chains load them.
            registerExtraAudioUnits()
        #endif
        #if CLAP
            // CLAP effects of the extra folders too.
            CLAPHost.setFolders(clapFolders)
        #endif
        loadRoutes()
        loadVolumes()
        loadEffects()
        loadMixes()
        startAppRules()
        router.onSampleRateChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.pushEffects(); self?.applyOutputDelays() }
        }
        // Own streams: an interface's rate or buffer changed – its latency anew.
        router.onStreamsChanged = { [weak self] in self?.measureLatencies() }
        router.onCaptureChannels = { [weak self] channels in
            MainActor.assumeIsolated { self?.captureChannelsKnown(channels) }
        }
        router.onRestartNeeded = { [weak self] reason in
            MainActor.assumeIsolated { self?.scheduleRestart(reason: reason) }
        }
        observeDeviceList()
        // Colors for color blindness: as set, and following macOS's "Differentiate without color".
        PairColor.colorBlind = audioState.colorsForColorBlindness
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.audioState.systemDifferentiatesWithoutColor = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
            }
        }
        router.upmixCrossover = Stored.defaults.object(forKey: Keys.upmixCrossover) as? Double ?? 120
        pushUpmixLevels()
        // Plugins whose latency changes later (a lookahead setting): the dry signal follows.
        latencyTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.followLatencies()
                self?.followPlayedChannels()
                self?.checkSafetyMute()
                self?.updateHealth()
            }
        }
        pushSafetyLimit()
        updateMediaKeyTap(prompt: false)
        rescanJSFX()
        // What plays now as a scene, current.mcscene (loaded if changed while MasterChain wasn't
        // running).
        startCurrentScene()

        if defaults.bool(forKey: Keys.running) {
            // Once the menu bar is up: setting up Core Audio can take a moment at launch.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.start() } }
            // Started with the Mac (launch at login): Core Audio and the interface often still
            // settle in the first moments (sample rate, clock). Set up once more a little later,
            // on the device as it is then.
            if ProcessInfo.processInfo.systemUptime < 180 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    MainActor.assumeIsolated { self?.scheduleRestart(reason: "launched at login") }
                }
            }
        }
        #if AUDIO_UNITS
            noteAudioUnitCrashedAtQuit()
            // Audio Units keep their settings themselves; copy them into the slots now and then.
            effectState.auStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.captureAudioUnitStates(onlyChanged: true) }
            }
        #endif
        urlCommands = URLCommandHandler(model: self)
        remoteControl = RemoteControl(model: self)
        updateOverviewHotKey()
        // JSFX plugins' own data (ReEQ's bands …) copied into their slots now and then.
        jsfxStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureJSFXStates() }
        }
        #if !MINIMAL
            reopenObserver = NotificationCenter.default.addObserver(forName: .masterChainReopened, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.showOverview() }
            }
        #endif
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isTerminating = true
                // Plugins aren't processing audio while their state is read.
                self?.router.stop(waiting: true)
                self?.captureJSFXStates()
                // What plays to the MasterChain audioState.devices goes on where the stereo mix took it from.
                if let self {
                    // The system output back to the one before "MasterChain System".
                    self.restoreSystemOutput()
                    let captured = self.capturesAllDevices ? CA.defaultOutputDeviceUID() : (self.captureDevice?.uid ?? CA.defaultOutputDeviceUID())
                    if let captured {
                        MasterChainDevices.handOver(to: captured)
                    }
                }
                self?.captureAudioUnitStates(quitting: true)
                self?.saveEffectsNow()
                self?.saveMixesNow()
                self?.eqSave.flush()
            }
        }
        // FX windows that were open when the app quit, at their places – after the chains are
        // loaded and audio has started (plugins are then running at the device's sample rate).
        // Pairs set to start with a saved chain get it now (with its FX windows); the others
        // keep their last state and reopen their FX windows.
        onMainSoon { [weak self] in
            // A state set for launch sets up everything; otherwise the pairs' launch chains.
            if self?.applyStartupScene() != true {
                self?.applyStartupChains()
            }
            self?.reopenPluginWindows()
        }
        let openRacks = defaults.stringArray(forKey: Keys.rackOpen) ?? []
        if !openRacks.isEmpty {
            // After the device and chains are set up, so the racks show the plugins' graphics.
            // Without taking focus from the app you're using.
            DispatchQueue.main.async { [weak self] in
                for key in openRacks {
                    self?.showRack(key: key, activate: false)
                }
            }
        }
        // Undo from the setup as it is once launched (the launch's own changes are no steps).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.undoHistory = UndoHistory(model: self)
            }
        }
        audioState.launched = true
        // Audio starts right after (if it ran when quit): it stays "starting" until then.
        if !defaults.bool(forKey: Keys.running) {
            audioState.phase = audioState.phase.setupEnded(running: false)
        }
        catchUpOnDeviceList()
        let took = Date().timeIntervalSince(began)
        if took > 0.2 {
            Log.model.note("the launch's setup took %.0f ms on the main thread", took * 1000)
        }
    }

    /// Routes and input mixes that take an input need the microphone permission: asks for it
    /// (then sets up the audio again, so the inputs come through), or says how to allow it.
    /// Something plays the interface's inputs (needs the microphone permission).
    package var usesInputs: Bool {
        routes.contains { $0.inputIndex != nil } || mixSources.contains { source in
            switch source.kind {
            case .input, .inputPair: true
            case .app, .device, .others: false
            }
        }
    }

    package func checkInputAccess() {
        guard usesInputs, !InputAccess.isGranted else { return }
        if InputAccess.isDenied {
            audioState.errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
            return
        }
        InputAccess.request { [weak self] granted in
            guard let self else { return }
            if granted {
                if audioState.isRunning {
                    start()
                }
            } else {
                audioState.errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
            }
        }
    }
}

extension RouterModel {
    /// Quits and launches MasterChain again (e.g. for another language).
    package func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        ui?.quit()
    }
}
