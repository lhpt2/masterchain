import Foundation

/// The keys of MasterChain's settings in the user defaults, all in one place (a typo can't make
/// a setting silently start anew).
package enum Keys {
    package static let appleLanguages = "AppleLanguages"
    package static let appRules = "appRules"
    package static let auCrashedAtQuit = "auCrashedAtQuit"
    package static let auFolders = "auFolders"
    package static let clapFolders = "clapFolders"
    /// Windows with the glass look (Settings → Display).
    package static let glassWindows = "glassWindows"
    /// Set while MasterChain has set interfaces' own output levels (to put them back once it
    /// scales the signal itself again): the state of this Mac's hardware, not a choice (transient).
    package static let hardwareOutputLevelsSet = "hardwareOutputLevelsSet"
    /// Whether the standard MasterChain devices (Tab 1, 2 …) are made by default, and how many.
    package static let masterChainDevicesByDefault = "masterChainDevicesByDefault"
    package static let masterChainDeviceCount = "masterChainDeviceCount"
    /// MasterChain devices were made once (removed since: not made anew at launch).
    package static let masterChainDevicesMade = "masterChainDevicesMade"
    /// "Minimal title bars": FX, EQ and rack windows hide their title and show a see-through
    /// title bar (controls and dragging stay), to look more like widgets.
    package static let minimalTitleBars = "minimalTitleBars"
    /// The saved chain applications without a rule get in their mixes (Rules).
    package static let newAppChain = "newAppChain"
    package static let outputDefaultChains = "outputDefaultChains"
    /// Interfaces ("uid") and outputs ("uid|out3") left out when delays are aligned to the slowest.
    package static let outputDelaysNotAligned = "outputDelaysNotAligned"
    /// How many output pairs were there so far (pairs from there on are new and get the default
    /// chains): bookkeeping of this Mac's outputs, not a choice (transient – without it, the
    /// outputs there count as seen).
    package static let outputPairsSeen = "outputPairsSeen"
    /// Real-time mode (Settings → Audio): audio first – graphics refresh less often too.
    package static let realtimeMode = "realtimeMode"
    /// "Reduce graphics load" (menu): plugin graphics, meters and previews refresh less often.
    package static let reduceGraphics = "reduceGraphics"
    package static let sceneLoadWithoutRestart = "scenes.load_without_restart"
    /// Seconds a recalled scene's levels take to arrive (0: at once).
    package static let sceneCrossfade = "scenes.crossfade"
    package static let combinationAddsChannels = "audio.combination_adds_channels"
    /// Output volume always in MasterChain, not on the interfaces' own level controls.
    package static let virtualOutputVolume = "virtualOutputVolume"
    /// Applications muted while audio (re)starts (on by default).
    package static let silenceWhileStarting = "silenceWhileStarting"
    package static let limiterAfterPost = "limiterAfterPost"
    /// Outputs ("out:<pair>") and mixes ("mix:<ID>") a scene leaves as they are (Recall Safe).
    package static let recallSafe = "recallSafe"
    package static let mixerGroups = "mixerGroups"
    package static let outputStripOrder = "mixer.outputStripOrder"
    /// A digest of current.mcscene as last written (a file changed meanwhile is loaded).
    package static let currentSceneDigest = "currentSceneDigest"
    package static let auInterfaceScaling = "auInterfaceScaling"
    package static let auMoveInterfaces = "auMoveInterfaces"
    package static let auReadingStateAtQuit = "auReadingStateAtQuit"
    package static let capture = "captureDevice"
    package static let chainAutoGain = "chainAutoGainByDevice"
    package static let chainBypass = "chainBypassByDevice"
    package static let channelNamesToDevice = "channelNamesToDevice"
    package static let channelNamesWritten = "channelNamesWritten"
    package static let colorCodePairs = "colorCodePairs"
    package static let currentStates = "currentStatesByDevice"
    package static let newAppMixIDs = "newAppMixIDs"
    /// The minimal edition's one mix (apart from the other editions' mixes).
    package static let minimalMix = "minimalMix"
    package static let dockedMixID = "dockedMixID"
    package static let device = "outputDeviceUID"
    /// Identical interfaces (the same model) on different USB ports told apart (default: no – an
    /// interface is recognized on any port).
    package static let devicesByPort = "devicesByUSBPort"
    /// Delay compensation per interface output too, not only per interface (Settings → Audio).
    package static let delayPerOutput = "delayPerOutput"
    /// Experimental (docs/OWN_AGGREGATE.md): each interface of the combination with its own
    /// clock and IOProc, the engine on an aggregate of only the taps – Settings → Audio.
    package static let ownOutputStreams = "ownOutputStreams"
    /// "MasterChain System" is the system output while MasterChain runs (Settings → Audio).
    package static let systemOutputOnMasterChain = "systemOutputOnMasterChain"
    /// The system output before (given back when MasterChain quits or the setting is off).
    /// The device the MasterChain devices are made on (nil: chosen automatically).
    package static let masterChainBaseDevice = "masterChainBaseDevice"
    package static let systemOutputBefore = "systemOutputBefore"
    /// Own streams with the smaller safety margin (less latency, a dropout more likely).
    package static let ownStreamsLowLatency = "ownStreamsLowLatency"
    /// The interface to play on while the chosen one is gone (empty: none) – Settings → Audio.
    package static let fallbackDevice = "fallbackDeviceUID"
    /// Playing on the fallback: the interface it stands in for (switched back once it's there).
    package static let failoverFrom = "failoverFromUID"
    /// MasterChain's audio ran once with its taps: the recording permission is granted (macOS
    /// has no way to ask for it before).
    package static let audioCaptureGranted = "audioCaptureGranted"
    package static let distinctColors = "distinctColors"
    package static let colorBlindColors = "colorBlindColors"
    package static let dockQuitBehavior = "dockQuitBehavior"
    package static let effects = "effectChainsByDevice"
    package static let effectsWindowCurveHeight = "effectsWindowCurveHeight"
    package static let eqProfiles = "eqProfiles"
    package static let hideAppleAudioUnits = "hideAppleAudioUnits"
    package static let hideGraphicsOnlyJSFX = "hideGraphicsOnlyJSFX"
    package static let hideNonAudioJSFX = "hideNonAudioJSFX"
    package static let inputMixes = "inputMixes"
    package static let invertedSources = "invertedSources"
    package static let effectsDetailMode = "effectsDetailMode"
    package static let effectsControlsCollapsed = "effectsControlsCollapsed"
    package static let jsfxFolders = "jsfxFolders"
    package static let loadedChains = "loadedChains"
    package static let menuEffectsMode = "menuEffectsMode"
    package static let menuSelectedSlots = "menuSelectedSlots"
    /// The menu's effects view per chain (where it differs from `menuEffectsMode`).
    package static let menuEffectsModes = "menuEffectsModes"
    /// The outputs (pair numbers, comma-separated) whose effects the menu leaves out.
    package static let menuHiddenEffectPairs = "menuHiddenEffectPairs"
    package static let mixerFaderShare = "mixerFaderShare"
    package static let mixerShownViews = "mixerShownViews"
    package static let mixerCollapsedMixes = "mixerCollapsedMixes"
    package static let mixerShowsIdleDevices = "mixerShowsIdleDevices"
    /// Multichannel sources: seconds of sound on fewer channels before their strips are fewer
    /// (0: never fewer on their own), and seconds of silence before they are stereo again (0:
    /// never) – Settings → Mixer.
    package static let multichannelNarrowAfter = "multichannelNarrowAfter"
    package static let multichannelSilentAfter = "multichannelSilentAfter"
    /// Where upmixes (a stereo source to L, R, C, LFE) split off their LFE, in Hz (Settings →
    /// Mixer).
    package static let upmixCrossover = "upmixCrossover"
    /// Upmixes: the center's and the LFE's level (dB), and L and R full range (Settings → Mixer).
    package static let upmixCenterDB = "upmixCenterDB"
    package static let upmixLFEDB = "upmixLFEDB"
    package static let upmixFullRange = "upmixFullRange"
    package static let mixerShowsIdleSources = "mixerShowsIdleSources"
    package static let mixerShowsGroupBar = "mixerShowsGroupBar"
    package static let mixerShowsLoudness = "mixerShowsLoudness"
    /// The sources' faders show their RMS and loudness too (the engine measures them then).
    package static let sourceMeterDetail = "sourceMeterDetail"
    package static let mixerShowsOutputs = "mixerShowsOutputs"
    package static let mixerStripWidths = "mixerStripWidths"
    package static let mixerJSFXHeights = "mixerJSFXHeights"
    package static let mixerJSFXFreeScaling = "mixerJSFXFreeScaling"
    package static let mixerTab = "mixerTab"
    package static let openPluginWindows = "openPluginWindows"
    package static let overviewColumns = "overviewColumns"
    package static let overviewHotKey = "overviewHotKey"
    package static let overviewShortcut = "overviewShortcut"
    /// The overview's layout (`OverviewLayout`, JSON).
    package static let overviewLayout = "overviewLayout"
    package static let overviewViews = "overviewViews"
    package static let pairColors = "pairColors"
    package static let pluginFavorites = "pluginFavorites"
    package static let pluginMinimalTitleBars = "pluginMinimalTitleBars"
    package static let pluginWindowGainStaging = "pluginWindowGainStaging"
    package static let pluginWindowPlacement = "pluginWindowPlacements"
    package static let pluginWindowReflow = "pluginWindowReflow"
    package static let rackInterfaceModes = "rackInterfaceModes"
    package static let rackOpen = "openRacks"
    package static let rackPlacement = "rackPlacements"
    package static let rackWindowsWithChains = "rackWindowsWithChains"
    /// Remote control (Settings → Remote control): OSC – on, its port, where feedback goes, a
    /// pattern config (.ReaperOSC; empty: MasterChain's default) – and MIDI (on, its ports).
    package static let oscEnabled = "oscEnabled"
    package static let oscPort = "oscPort"
    package static let oscHost = "oscHost"
    package static let oscSendPort = "oscSendPort"
    package static let oscPatternFile = "oscPatternFile"
    /// How many tracks get OSC feedback (0: all; a pattern file's DEVICE_TRACK_COUNT limits it too).
    package static let oscFeedbackTracks = "oscFeedbackTracks"
    /// Whether a level set by OSC or MIDI shows the volume overlay (as the volume keys do).
    package static let remoteVolumeOverlay = "remoteVolumeOverlay"
    package static let midiEnabled = "midiEnabled"
    package static let midiInput = "midiInput"
    package static let midiOutput = "midiOutput"
    /// Chains saved in REAPER's FX chains folder (else MasterChain's own).
    package static let chainFolderOrder = "chainFolderOrder"
    /// Your presets saved in REAPER's presets folder (else MasterChain's own).
    package static let presetFolderOrder = "presetFolderOrder"
    package static let realtimeBufferFrames = "realtimeBufferFrames"
    package static let restoreWindowsWithChains = "restoreWindowsWithChains"
    package static let routes = "routesByDevice"
    package static let routingMatrixSinglePoints = "routingMatrixSinglePoints"
    package static let routingShowsAllOutputs = "routingShowsAllOutputs"
    package static let running = "wasRunning"
    package static let safetyLimitDB = "safetyLimitDB"
    package static let safetyMute = "safetyMute"
    package static let sampleRateRestarts = "sampleRateRestarts"
    package static let saveWindowsWithChains = "saveWindowsWithChains"
    package static let sceneFingerprints = "sceneFingerprintsByDevice"
    package static let sceneIncludesDisplay = "sceneIncludesDisplay"
    package static let sceneIncludesWindows = "sceneIncludesWindows"
    package static let sceneLoadParts = "sceneLoadParts"
    package static let sceneSaveParts = "sceneSaveParts"
    package static let showGainStaging = "showGainStaging"
    package static let showPlacementInPluginWindows = "showPlacementInPluginWindows"
    package static let singleViews = "singleViews"
    package static let sourceInputGains = "sourceInputGains"
    package static let startupChains = "startupChains"
    package static let startupStates = "startupStatesByDevice"
    package static let volumeKeys = "volumeKeysEnabled"
    package static let volumeKeysChangeIdleOutputs = "volumeKeysChangeIdleOutputs"
    package static let deviceButtonsTarget = "deviceButtonsTarget"
    package static let deviceButtonMixes = "deviceButtonMixes"
    package static let deviceButtonPairs = "deviceButtonPairs"
    package static let menuMixes = "menuMixes"
    package static let volumeKeyMixes = "volumeKeyMixes"
    package static let volumes = "pairVolumesByDevice"

    /// Keys deliberately in no settings file or scene: markers of what MasterChain did or saw
    /// (each other key has its place in a `settingFields` list; scripts/check_setting_keys.py
    /// checks that in CI).
    package static let transient: Set<String> = [masterChainDevicesMade, currentSceneDigest, failoverFrom, audioCaptureGranted, systemOutputBefore, outputPairsSeen, hardwareOutputLevelsSet]
}

/// A setting kept in the user defaults, typed: its saved value, else `fallback`. For property
/// list types (Bool, Int, Double, String, arrays and string-keyed tables of them).
@propertyWrapper
package struct Default<Value> {
    package let key: String
    package let fallback: Value

    package init(_ key: String, _ fallback: Value) {
        self.key = key
        self.fallback = fallback
    }

    package var wrappedValue: Value {
        get { Stored.defaults.object(forKey: key) as? Value ?? fallback }
        nonmutating set { Stored.defaults.set(newValue, forKey: key) }
    }
}

/// Settings kept in the user defaults: their saved value, else the default.
package enum Stored {
    /// Where the settings live: the app's user defaults; a test can put its own suite here.
    nonisolated(unsafe) package static var defaults = UserDefaults.standard

    package static func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        Stored.defaults.object(forKey: key) as? Bool ?? fallback
    }

    package static func int(_ key: String, _ fallback: Int) -> Int {
        Stored.defaults.object(forKey: key) as? Int ?? fallback
    }

    package static func string(_ key: String, _ fallback: String = "") -> String {
        Stored.defaults.string(forKey: key) ?? fallback
    }

    package static func double(_ key: String, _ fallback: Double) -> Double {
        Stored.defaults.object(forKey: key) as? Double ?? fallback
    }

    package static func strings(_ key: String) -> [String] {
        Stored.defaults.stringArray(forKey: key) ?? []
    }

    /// A table by name (`[:]` if none). Typed calls keep the stored properties' initializers
    /// cheap for the type checker.
    package static func table<Value>(_ key: String, of _: Value.Type) -> [String: Value] {
        Stored.defaults.dictionary(forKey: key) as? [String: Value] ?? [:]
    }
}
