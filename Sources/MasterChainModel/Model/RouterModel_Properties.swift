import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The model's settings and setup as properties: each reads and writes its state class (and keeps
/// the working copy of what is saved), so views and the engine see one place.
extension RouterModel {
    package var selectedUID: String {
        get { audioState.selectedUID }
        set {
            saveEffectsNow()
            audioState.selectedUID = newValue
            defaults.set(audioState.selectedUID, forKey: Keys.device)
            loadRoutes()
            loadVolumes()
            loadEffects()
            if audioState.isRunning {
                start()
            }
        }
    }

    /// Whose output MasterChain captures as the stereo mix: empty for the system output (it
    /// follows System Settings → Sound), or a device's UID – e.g. BlackHole, so only the apps
    /// playing there go through MasterChain. A device that isn't there: the system output.
    package var captureUID: String {
        get { audioState.captureUID }
        set {
            let oldValue = audioState.captureUID
            audioState.captureUID = newValue
            guard audioState.captureUID != oldValue else { return }
            defaults.set(audioState.captureUID, forKey: Keys.capture)
            if audioState.isRunning {
                start()
            }
        }
    }

    /// Source per output channel of the selected device (index 0 = output 1).
    /// Saved per device, so every audio interface keeps its own routing.
    package var routes: [ChannelSource] {
        get { audioState.routes }
        set {
            audioState.routes = newValue
            router.setRoutes(audioState.routes)
            store(RoutingStorage.encode(audioState.routes), Keys.routes)
        }
    }

    /// Volume per output pair of the selected device (index 0 = 1/2). Saved per device.
    package var pairVolumes: [PairVolume] {
        get { audioState.pairVolumes }
        set {
            audioState.pairVolumes = newValue
            applyOutputGains()
            router.setMonoPairs(Self.monoMask(audioState.pairVolumes))
            router.setLimits(audioState.pairVolumes.map { $0.limitDB.map { Float(Decibels.gain($0)) } ?? 0 })
            if let data = Volume.encode(audioState.pairVolumes) {
                store(data, Keys.volumes)
            }
        }
    }

    /// The settings of every EQ in all chains (of all audioState.devices), each stored under its slot's ID.
    /// (Called profiles for historical reasons: EQs used to share named profiles.)
    package var eqProfiles: [EQProfile] {
        get { effectState.eqProfiles }
        set {
            effectState.eqProfiles = newValue
            scheduleEQSave()
            effectsChanged()
        }
    }

    /// Whole chain bypassed per output pair (the effects keep their own on/off state). Saved per device.
    package var chainBypassed: [Bool] {
        get { effectState.chainBypassed }
        set {
            effectState.chainBypassed = newValue
            pushEffects()
            store(effectState.chainBypassed, Keys.chainBypass)
        }
    }

    /// Automatic gain compensation for the whole chain, per output pair. Saved per device.
    package var chainAutoGain: [Bool] {
        get { effectState.chainAutoGain }
        set {
            effectState.chainAutoGain = newValue
            pushAutoGain()
            store(effectState.chainAutoGain, Keys.chainAutoGain)
        }
    }

    /// Effect chain per output pair of the selected device (index 0 = 1/2). Saved per device.
    package var pairEffects: [[EffectSlot]] {
        get { effectState.pairEffects }
        set {
            effectState.pairEffects = newValue
            // Only a captured Audio Unit state (nothing that changes the sound): no new chains.
            if !capturingStates {
                effectsChanged()
            }
            scheduleEffectsSave()
        }
    }

    /// The input mixes (Mixer window): applications and inputs, on output pairs or as a
    /// routing source. Saved for all interfaces.
    package var inputMixes: [InputMix] {
        get { mixerState.inputMixes }
        set {
            let old = mixerState.inputMixes
            #if MINIMAL
                mixerState.inputMixes = Self.minimalMixes(newValue)
            #else
                mixerState.inputMixes = newValue
            #endif
            inheritStereoChains(from: old)
            mixesChanged()
        }
    }

    /// The mixes as the engine runs them.
    /// The mixes as the engine runs them: without sources that would feed MasterChain back into
    /// itself (see `feedbackInputs`).
    package var engineMixes: [InputMix] {
        let blocked = feedbackInputs
        let mixes = mixerGroups.isEmpty ? inputMixes : inputMixes.map(applyingGroups)
        guard !blocked.isEmpty else { return mixes }
        return mixes.map { mix in
            var mix = mix
            mix.sources.removeAll { Self.source($0.kind, uses: blocked) }
            return mix
        }
    }

    /// Per mix source (by chain key): its input gain in dB, before its effect chain.
    package var sourceInputGains: [String: Double] {
        get { mixerState.sourceInputGains }
        set {
            mixerState.sourceInputGains = newValue
            pushSourceInputGains()
            defaults.set(mixerState.sourceInputGains, forKey: Keys.sourceInputGains)
        }
    }

    /// Safety mute: an output pair whose level goes above the limit goes silent at once (feedback,
    /// a plugin gone wild), until it is let play again (REAPER does that too).
    package var safetyMute: Bool {
        get { audioState.safetyMute }
        set {
            audioState.safetyMute = newValue
            defaults.set(newValue, forKey: Keys.safetyMute)
            pushSafetyLimit()
        }
    }

    package var safetyLimitDB: Double {
        get { audioState.safetyLimitDB }
        set {
            audioState.safetyLimitDB = newValue
            defaults.set(newValue, forKey: Keys.safetyLimitDB)
            pushSafetyLimit()
        }
    }

    /// Mix sources (by chain key) whose polarity is inverted (Ø): their input gain negative.
    package var invertedSources: Set<String> {
        get { mixerState.invertedSources }
        set {
            mixerState.invertedSources = newValue
            pushSourceInputGains()
            defaults.set(newValue.sorted(), forKey: Keys.invertedSources)
        }
    }

    /// Per mix source (application, input): its effect chain, the same in every mix it is in
    /// (it runs once). Kept for sources no mix takes right now, too.
    package var sourceChains: [SourceChain] {
        get { mixerState.sourceChains }
        set {
            mixerState.sourceChains = newValue
            pushAutoGain()
            if !capturingStates {
                effectsChanged()
            }
            scheduleMixesSave()
        }
    }

    /// Whether the keyboard volume keys control MasterChain instead of the system volume.
    package var volumeKeysEnabled: Bool {
        get { audioState.volumeKeysEnabled }
        set {
            audioState.volumeKeysEnabled = newValue
            defaults.set(audioState.volumeKeysEnabled, forKey: Keys.volumeKeys)
            updateMediaKeyTap(prompt: audioState.volumeKeysEnabled)
        }
    }

    package var launchAtLogin: Bool {
        get { audioState.launchAtLogin }
        set {
            audioState.launchAtLogin = newValue
            guard audioState.launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if audioState.launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                audioState.errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
            }
        }
    }

    /// Folders searched for JSFX plugins (default: REAPER's Effects folder).
    package var jsfxFolders: [String] {
        get { effectState.jsfxFolders }
        set {
            effectState.jsfxFolders = newValue
            defaults.set(effectState.jsfxFolders, forKey: Keys.jsfxFolders)
            rescanJSFX()
        }
    }

    /// Name of the saved chain each pair was last loaded from or saved as, with the effects it
    /// had then (to show "modified"). Per pair. Saved.
    package var loadedChains: [String: LoadedChain] {
        get { effectState.loadedChains }
        set {
            effectState.loadedChains = newValue
            if let data = try? JSONEncoder().encode(effectState.loadedChains) {
                defaults.set(data, forKey: Keys.loadedChains)
            }
        }
    }

    /// Plugins whose window has its own "minimal title bar" choice (slot → on or off).
    package var pluginMinimalTitleBars: [UUID: Bool] {
        get { viewState.pluginMinimalTitleBars }
        set {
            viewState.pluginMinimalTitleBars = newValue
            defaults.set(Dictionary(uniqueKeysWithValues: viewState.pluginMinimalTitleBars.map { ($0.key.uuidString, $0.value) }),
                         forKey: Keys.pluginMinimalTitleBars)
        }
    }

    /// See `Keys.minimalTitleBars`; open windows follow on model changes.
    package var minimalTitleBars: Bool {
        get { viewState.minimalTitleBars }
        set {
            let oldValue = viewState.minimalTitleBars
            viewState.minimalTitleBars = newValue
            defaults.set(viewState.minimalTitleBars, forKey: Keys.minimalTitleBars)
            // Switched for all: every plugin window follows (their own choices go).
            if viewState.minimalTitleBars != oldValue, !pluginMinimalTitleBars.isEmpty {
                pluginMinimalTitleBars = [:]
            }
        }
    }

    /// The chains' single views (windows of their own, a column or a row each), by chain key.
    package var singleViews: [String: OverviewColumn] {
        get { viewState.singleViews }
        set {
            viewState.singleViews = newValue
            if let data = try? JSONEncoder().encode(viewState.singleViews) {
                defaults.set(data, forKey: Keys.singleViews)
            }
        }
    }

    /// Placement per JSFX plugin window (by slot), saved.
    package var pluginWindowPlacements: [UUID: RackPlacement] {
        get { viewState.pluginWindowPlacements }
        set {
            viewState.pluginWindowPlacements = newValue
            let raw = Dictionary(uniqueKeysWithValues: viewState.pluginWindowPlacements.map { ($0.key.uuidString, $0.value.rawValue) })
            defaults.set(raw, forKey: Keys.pluginWindowPlacement)
        }
    }

    /// Whether plugin windows show the placement buttons in their title bar.
    package var showPlacementInPluginWindows: Bool {
        get { viewState.showPlacementInPluginWindows }
        set {
            viewState.showPlacementInPluginWindows = newValue
            defaults.set(viewState.showPlacementInPluginWindows, forKey: Keys.showPlacementInPluginWindows)
            for window in viewState.jsfxGraphicsWindows.values {
                window.setPlacementControlsVisible(viewState.showPlacementInPluginWindows)
            }
        }
    }

    /// What MasterChain does with applications on its own (leave out, into a mix with a chain).
    package var appRules: [AppRule] {
        get { mixerState.appRules }
        set {
            mixerState.appRules = newValue
            appRulesChanged()
        }
    }

    /// The overview's columns of docked plugins (see OverviewWindow.swift).
    package var overviewColumns: [OverviewColumn] {
        get { viewState.overviewColumns }
        set {
            viewState.overviewColumns = newValue
            saveOverviewColumns()
        }
    }

    /// The shortcut that shows and hides the overview overlay, in every application (⇧⌘M unless
    /// chosen in Settings → General).
    package var overviewShortcut: KeyShortcut {
        get { viewState.overviewShortcut }
        set {
            viewState.overviewShortcut = newValue
            viewState.overviewShortcut.save(key: Keys.overviewShortcut)
            updateOverviewHotKey()
        }
    }

    package var overviewHotKeyEnabled: Bool {
        get { viewState.overviewHotKeyEnabled }
        set {
            viewState.overviewHotKeyEnabled = newValue
            defaults.set(viewState.overviewHotKeyEnabled, forKey: Keys.overviewHotKey)
            updateOverviewHotKey()
        }
    }

    /// A sample rate change sets audio up anew (default, the safer way) instead of being followed
    /// live.
    /// Real-time mode: a small audio buffer (low latency) and fewer screen updates (meters, plugin
    /// graphics) – audio first.
    package var realtimeMode: Bool {
        get { audioState.realtimeMode }
        set {
            audioState.realtimeMode = newValue
            defaults.set(audioState.realtimeMode, forKey: Keys.realtimeMode)
            if audioState.isRunning {
                scheduleRestart(reason: "real-time mode")
            }
        }
    }

    /// The real-time mode's buffer (frames).
    package var realtimeBufferFrames: Int {
        get { audioState.realtimeBufferFrames }
        set {
            audioState.realtimeBufferFrames = newValue
            defaults.set(audioState.realtimeBufferFrames, forKey: Keys.realtimeBufferFrames)
            if audioState.isRunning, realtimeMode {
                scheduleRestart(reason: "real-time buffer")
            }
        }
    }
}
