import AppKit
import Carbon.HIToolbox
@preconcurrency import AudioToolbox
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import Observation
import MasterChainCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The interface, routing, volumes, colors and audio settings. Held by `RouterModel` (`audioState`), which hands each property on.
@MainActor
@Observable
final class AudioState {
    var devices: [OutputDevice] = []
    var isRunning: Bool = false
    var errorMessage: String? = nil
    var selectedUID: String = Stored.string(RouterModel.Keys.device)
    var captureUID: String = Stored.string(RouterModel.Keys.capture)
    var capturing: String? = nil
    var routes: [ChannelSource] = []
    var pairVolumes: [PairVolume] = []
    var volumeKeysEnabled: Bool = Stored.bool(RouterModel.Keys.volumeKeys)
    var needsAccessibilityPermission: Bool = false
    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    var colorCodePairs: Bool = Stored.bool(RouterModel.Keys.colorCodePairs)
    var pairColors: [String: String] = [:]
    var distinctColors: Bool = Stored.bool("distinctColors")
    var appliedLatencies: [UUID: Int] = [:]
    var realtimeMode: Bool = Stored.bool(GraphicsLoad.realtimeKey)
    var realtimeBufferFrames: Int = {
        let saved = UserDefaults.standard.integer(forKey: "realtimeBufferFrames")
        return saved > 0 ? saved : 128
    }()
    var sampleRateRestarts: Bool = Stored.bool("sampleRateRestarts", true)
    var volumeKeysChangeIdleOutputs: Bool = Stored.bool("volumeKeysChangeIdleOutputs")
    var systemOutputIsAggregate: Bool = false
    var suggestedSystemOutput: (uid: String, name: String)? = nil
    var combinationPresentAtStart: [String] = []
    var editedInterfaceCombination: InterfaceCombination? = nil
}

/// The effect chains, plugins and their states. Held by `RouterModel` (`effectState`), which hands each property on.
@MainActor
@Observable
final class EffectState {
    var eqProfiles: [EQProfile] = []
    var chainBypassed: [Bool] = []
    var chainAutoGain: [Bool] = []
    var pairEffects: [[EffectSlot]] = []
    var effectNodes: [UUID: EffectNode] = [:]
    var jsfxErrors: [UUID: String] = [:]
    var showGainStaging: Bool = Stored.bool(RouterModel.Keys.showGainStaging)
    var jsfxFolders: [String] = []
    var hideGraphicsOnlyJSFX: Bool = Stored.bool(RouterModel.Keys.hideGraphicsOnlyJSFX, true)
    var hideNonAudioJSFX: Bool = Stored.bool(RouterModel.Keys.hideNonAudioJSFX, true)
    var jsfxCatalog: [JSFXPluginEntry] = []
    var isScanningJSFX: Bool = false
    var scanGeneration: Int = 0
    var saveWindowsWithChains: Bool = Stored.bool(RouterModel.Keys.saveWindowsWithChains, true)
    var restoreWindowsWithChains: Bool = Stored.bool(RouterModel.Keys.restoreWindowsWithChains, true)
    var rackWindowsWithChains: Bool = Stored.bool(RouterModel.Keys.rackWindowsWithChains, true)
    var loadedChains: [String: [String: RouterModel.LoadedChain]] = [:]
    var startupChains: [String: [String: String]] = [:]
    var failedJSFX: [UUID: (path: String, sampleRate: Double)] = [:]
    #if AUDIO_UNITS
    var loadedAUs: [UUID: (unit: AVAudioUnit, component: AUComponent, sampleRate: Double, state: Data?)] = [:]
    #endif
    #if AUDIO_UNITS
    var loadingAUs: [UUID: Double] = [:]
    #endif
    #if AUDIO_UNITS
    var failedAUs: [UUID: (component: AUComponent, sampleRate: Double)] = [:]
    #endif
    #if AUDIO_UNITS
    var auErrors: [UUID: String] = [:]
    #endif
    #if AUDIO_UNITS
    var auStateTimer: Timer? = nil
    #endif
    #if AUDIO_UNITS
    var auInterfaceOwners: [UUID: String] = [:]
    #endif
    #if AUDIO_UNITS
    var auReloads: Set<UUID> = []
    #endif
    #if AUDIO_UNITS
    var auReopenWindows: Set<UUID> = []
    #endif
    var pendingAUWindows: [UUID: ChainPreset.WindowState] = [:]
    var auScalings: [String: String] = (UserDefaults.standard.dictionary(forKey: "auInterfaceScaling") as? [String: String]) ?? [:]
    var remoteAudioUnits: Set<UUID> = []
    #if AUDIO_UNITS
    var auFolders: [String] = UserDefaults.standard.stringArray(forKey: "auFolders") ?? []
    #endif
    #if AUDIO_UNITS
    var extraAudioUnits: [AUComponent] = []
    #endif
    #if AUDIO_UNITS
    var auInterfaceRevision: Int = 0
    #endif
    #if AUDIO_UNITS
    var auInterfaceSizes: [UUID: CGSize] = [:]
    #endif
}

/// The input mixes, their sources and the mixer window. Held by `RouterModel` (`mixerState`), which hands each property on.
@MainActor
@Observable
final class MixerState {
    var inputMixes: [InputMix] = []
    var sourceInputGains: [String: Double] = [:]
    var sourceChains: [SourceChain] = []
    var defaultMixID: UUID? = UserDefaults.standard.string(forKey: "defaultMixID").flatMap(UUID.init)
    var mixerShowsLoudness: Bool = Stored.bool("mixerShowsLoudness", true)
    var mixerDocksDefaultMix: Bool = Stored.bool("mixerDocksDefaultMix", true)
    var mixesLoaded: Bool = false
    var ensuringMainMix: Bool = false
    var mixerShowsOutputs: Bool = Stored.bool("mixerShowsOutputs")
    var mixerStripWidths: [String: Double] = UserDefaults.standard.dictionary(forKey: "mixerStripWidths") as? [String: Double] ?? [:]
    var mixerFaderShare: Double = UserDefaults.standard.object(forKey: "mixerFaderShare") as? Double
        ?? RouterModel.defaultMixerFaderShare
    var mixerFaderDragShare: Double? = nil
    var mixerHiddenViews: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mixerHiddenViews") ?? [])
    var mixerTab: MixerTab = MixerTab(rawValue: Stored.string("mixerTab")) ?? .mixer
    var appRules: [AppRule] = RouterModel.loadAppRules()
}

/// How things are shown: windows, overview, racks, display settings. Held by `RouterModel` (`viewState`), which hands each property on.
@MainActor
@Observable
final class ViewState {
    var jsfxGraphicsWindows: [UUID: any EffectWindow] = [:]
    var menuEffectsMode: MenuEffectsMode = .list
    var glassWindows: Bool = Stored.bool(WindowGlass.defaultsKey)
    var meterFrameRate: Int = GraphicsLoad.meterRate
    var graphicsFrameRate: Int = GraphicsLoad.graphicsRate
    var reduceGraphics: Bool = Stored.bool(GraphicsLoad.defaultsKey)
    var pluginMinimalTitleBars: [UUID: Bool] = Dictionary(uniqueKeysWithValues:
        ((UserDefaults.standard.dictionary(forKey: "pluginMinimalTitleBars") as? [String: Bool]) ?? [:])
            .compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    var minimalTitleBars: Bool = Stored.bool(PairWindowTint.minimalTitleBarsKey)
    var openWindowStates: [UUID: ChainPreset.WindowState] = [:]
    var menuSelectedSlots: [String: [String: String]] = [:]
    var rackPlacements: [String: RackPlacement] = [:]
    #if !MINIMAL
    var rackWindows: [String: RackWindowController] = [:]
    #endif
    #if !MINIMAL
    var singleViews: [String: OverviewColumn] = (UserDefaults.standard.data(forKey: "singleViews")
        .flatMap { try? JSONDecoder().decode([String: OverviewColumn].self, from: $0) }) ?? [:]
    #endif
    var pluginWindowPlacements: [UUID: RackPlacement] = [:]
    var pluginWindowReflow: Set<UUID> = []
    var pluginWindowGainStaging: Set<UUID> = []
    var showPlacementInPluginWindows: Bool = true
    var overviewColumns: [OverviewColumn] = RouterModel.loadOverviewColumns()
    var overviewShortcut: KeyShortcut = KeyShortcut.load(key: "overviewShortcut") ?? .overviewDefault
    var overviewHotKeyEnabled: Bool = Stored.bool("overviewHotKey", true)
    var sceneIncludesWindows: Bool = Stored.bool("sceneIncludesWindows", true)
    var sceneIncludesDisplay: Bool = Stored.bool("sceneIncludesDisplay", true)
    var fileRevision: Int = 0
    var rackInterfaceModes: [String: String] = (UserDefaults.standard.dictionary(forKey: "rackInterfaceModes") as? [String: String]) ?? [:]
}
