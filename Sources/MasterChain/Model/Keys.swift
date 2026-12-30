import Foundation

/// The keys of MasterChain's settings in the user defaults, all in one place (a typo can't make
/// a setting silently start anew).
enum Keys {
    static let appleLanguages = "AppleLanguages"
    static let appRules = "appRules"
    static let auCrashedAtQuit = "auCrashedAtQuit"
    static let auFolders = "auFolders"
    static let clapFolders = "clapFolders"
    /// Whether the standard MasterChain devices (Tab 1, 2 …) are made by default, and how many.
    static let masterChainDevicesByDefault = "masterChainDevicesByDefault"
    static let masterChainDeviceCount = "masterChainDeviceCount"
    /// MasterChain devices were made once (removed since: not made anew at launch).
    static let masterChainDevicesMade = "masterChainDevicesMade"
    /// The saved chain applications without a rule get in their mixes (Rules).
    static let newAppChain = "newAppChain"
    static let outputDefaultChains = "outputDefaultChains"
    static let sceneLoadWithoutRestart = "scenes.load_without_restart"
    /// Seconds a recalled scene's levels take to arrive (0: at once).
    static let sceneCrossfade = "scenes.crossfade"
    static let combinationAddsChannels = "audio.combination_adds_channels"
    /// Output volume always in MasterChain, not on the interfaces' own level controls.
    static let virtualOutputVolume = "virtualOutputVolume"
    /// Applications muted while audio (re)starts (on by default).
    static let silenceWhileStarting = "silenceWhileStarting"
    static let limiterAfterPost = "limiterAfterPost"
    /// Outputs ("out:<pair>") and mixes ("mix:<ID>") a scene leaves as they are (Recall Safe).
    static let recallSafe = "recallSafe"
    static let mixerGroups = "mixerGroups"
    /// A digest of current.mcscene as last written (a file changed meanwhile is loaded).
    static let currentSceneDigest = "currentSceneDigest"
    static let auInterfaceScaling = "auInterfaceScaling"
    static let auMoveInterfaces = "auMoveInterfaces"
    static let auReadingStateAtQuit = "auReadingStateAtQuit"
    static let capture = "captureDevice"
    static let chainAutoGain = "chainAutoGainByDevice"
    static let chainBypass = "chainBypassByDevice"
    static let channelNamesToDevice = "channelNamesToDevice"
    static let channelNamesWritten = "channelNamesWritten"
    static let colorCodePairs = "colorCodePairs"
    static let currentStates = "currentStatesByDevice"
    static let newAppMixIDs = "newAppMixIDs"
    /// The minimal edition's one mix (apart from the other editions' mixes).
    static let minimalMix = "minimalMix"
    static let dockedMixID = "dockedMixID"
    static let device = "outputDeviceUID"
    /// Identical interfaces (the same model) on different USB ports told apart (default: no – an
    /// interface is recognized on any port).
    static let devicesByPort = "devicesByUSBPort"
    /// Delay compensation per interface output too, not only per interface (Settings → Audio).
    static let delayPerOutput = "delayPerOutput"
    /// Experimental (docs/OWN_AGGREGATE.md): each interface of the combination with its own
    /// clock and IOProc, the engine on an aggregate of only the taps – Settings → Audio.
    static let ownOutputStreams = "ownOutputStreams"
    /// "MasterChain System" is the system output while MasterChain runs (Settings → Audio).
    static let systemOutputOnMasterChain = "systemOutputOnMasterChain"
    /// The system output before (given back when MasterChain quits or the setting is off).
    /// The device the MasterChain devices are made on (nil: chosen automatically).
    static let masterChainBaseDevice = "masterChainBaseDevice"
    static let systemOutputBefore = "systemOutputBefore"
    /// Own streams with the smaller safety margin (less latency, a dropout more likely).
    static let ownStreamsLowLatency = "ownStreamsLowLatency"
    /// The interface to play on while the chosen one is gone (empty: none) – Settings → Audio.
    static let fallbackDevice = "fallbackDeviceUID"
    /// Playing on the fallback: the interface it stands in for (switched back once it's there).
    static let failoverFrom = "failoverFromUID"
    /// MasterChain's audio ran once with its taps: the recording permission is granted (macOS
    /// has no way to ask for it before).
    static let audioCaptureGranted = "audioCaptureGranted"
    static let distinctColors = "distinctColors"
    static let dockQuitBehavior = "dockQuitBehavior"
    static let effects = "effectChainsByDevice"
    static let effectsWindowCurveHeight = "effectsWindowCurveHeight"
    static let eqProfiles = "eqProfiles"
    static let hideAppleAudioUnits = "hideAppleAudioUnits"
    static let hideGraphicsOnlyJSFX = "hideGraphicsOnlyJSFX"
    static let hideNonAudioJSFX = "hideNonAudioJSFX"
    static let inputMixes = "inputMixes"
    static let invertedSources = "invertedSources"
    static let effectsDetailMode = "effectsDetailMode"
    static let effectsControlsCollapsed = "effectsControlsCollapsed"
    static let jsfxFolders = "jsfxFolders"
    static let loadedChains = "loadedChains"
    static let menuEffectsMode = "menuEffectsMode"
    static let menuSelectedSlots = "menuSelectedSlots"
    /// The menu's effects view per chain (where it differs from `menuEffectsMode`).
    static let menuEffectsModes = "menuEffectsModes"
    /// The outputs (pair numbers, comma-separated) whose effects the menu leaves out.
    static let menuHiddenEffectPairs = "menuHiddenEffectPairs"
    static let mixerFaderShare = "mixerFaderShare"
    static let mixerShownViews = "mixerShownViews"
    static let mixerCollapsedMixes = "mixerCollapsedMixes"
    static let mixerShowsIdleDevices = "mixerShowsIdleDevices"
    static let mixerShowsIdleSources = "mixerShowsIdleSources"
    static let mixerShowsGroupBar = "mixerShowsGroupBar"
    static let mixerShowsLoudness = "mixerShowsLoudness"
    /// The sources' faders show their RMS and loudness too (the engine measures them then).
    static let sourceMeterDetail = "sourceMeterDetail"
    static let mixerShowsOutputs = "mixerShowsOutputs"
    static let mixerStripWidths = "mixerStripWidths"
    static let mixerTab = "mixerTab"
    static let openPluginWindows = "openPluginWindows"
    static let overviewColumns = "overviewColumns"
    static let overviewHotKey = "overviewHotKey"
    static let overviewShortcut = "overviewShortcut"
    /// The overview's layout (`OverviewLayout`, JSON).
    static let overviewLayout = "overviewLayout"
    static let overviewViews = "overviewViews"
    static let pairColors = "pairColors"
    static let pluginFavorites = "pluginFavorites"
    static let pluginMinimalTitleBars = "pluginMinimalTitleBars"
    static let pluginWindowGainStaging = "pluginWindowGainStaging"
    static let pluginWindowPlacement = "pluginWindowPlacements"
    static let pluginWindowReflow = "pluginWindowReflow"
    static let rackInterfaceModes = "rackInterfaceModes"
    static let rackOpen = "openRacks"
    static let rackPlacement = "rackPlacements"
    static let rackWindowsWithChains = "rackWindowsWithChains"
    /// Remote control (Settings → Remote control): OSC – on, its port, where feedback goes, a
    /// pattern config (.ReaperOSC; empty: MasterChain's default) – and MIDI (on, its ports).
    static let oscEnabled = "oscEnabled"
    static let oscPort = "oscPort"
    static let oscHost = "oscHost"
    static let oscSendPort = "oscSendPort"
    static let oscPatternFile = "oscPatternFile"
    /// How many tracks get OSC feedback (0: all; a pattern file's DEVICE_TRACK_COUNT limits it too).
    static let oscFeedbackTracks = "oscFeedbackTracks"
    /// Whether a level set by OSC or MIDI shows the volume overlay (as the volume keys do).
    static let remoteVolumeOverlay = "remoteVolumeOverlay"
    static let midiEnabled = "midiEnabled"
    static let midiInput = "midiInput"
    static let midiOutput = "midiOutput"
    /// Chains saved in REAPER's FX chains folder (else MasterChain's own).
    static let chainFolderOrder = "chainFolderOrder"
    /// Your presets saved in REAPER's presets folder (else MasterChain's own).
    static let presetFolderOrder = "presetFolderOrder"
    static let realtimeBufferFrames = "realtimeBufferFrames"
    static let restoreWindowsWithChains = "restoreWindowsWithChains"
    static let routes = "routesByDevice"
    static let routingMatrixSinglePoints = "routingMatrixSinglePoints"
    static let routingShowsAllOutputs = "routingShowsAllOutputs"
    static let running = "wasRunning"
    static let safetyLimitDB = "safetyLimitDB"
    static let safetyMute = "safetyMute"
    static let sampleRateRestarts = "sampleRateRestarts"
    static let saveWindowsWithChains = "saveWindowsWithChains"
    static let sceneFingerprints = "sceneFingerprintsByDevice"
    static let sceneIncludesDisplay = "sceneIncludesDisplay"
    static let sceneIncludesWindows = "sceneIncludesWindows"
    static let sceneLoadParts = "sceneLoadParts"
    static let sceneSaveParts = "sceneSaveParts"
    static let showGainStaging = "showGainStaging"
    static let showPlacementInPluginWindows = "showPlacementInPluginWindows"
    static let singleViews = "singleViews"
    static let sourceInputGains = "sourceInputGains"
    static let startupChains = "startupChains"
    static let startupStates = "startupStatesByDevice"
    static let volumeKeys = "volumeKeysEnabled"
    static let volumeKeysChangeIdleOutputs = "volumeKeysChangeIdleOutputs"
    static let deviceButtonsTarget = "deviceButtonsTarget"
    static let deviceButtonMixes = "deviceButtonMixes"
    static let deviceButtonPairs = "deviceButtonPairs"
    static let menuMixes = "menuMixes"
    static let volumeKeyMixes = "volumeKeyMixes"
    static let volumes = "pairVolumesByDevice"

    /// Keys deliberately in no settings file or scene: markers of what MasterChain did or saw
    /// (each other key has its place in a `settingFields` list; scripts/check_setting_keys.py
    /// checks that in CI).
    static let transient: Set<String> = [masterChainDevicesMade, currentSceneDigest, failoverFrom, audioCaptureGranted, systemOutputBefore]
}

/// A setting kept in the user defaults, typed: its saved value, else `fallback`. For property
/// list types (Bool, Int, Double, String, arrays and string-keyed tables of them).
@propertyWrapper
struct Default<Value> {
    let key: String
    let fallback: Value

    init(_ key: String, _ fallback: Value) {
        self.key = key
        self.fallback = fallback
    }

    var wrappedValue: Value {
        get { Stored.defaults.object(forKey: key) as? Value ?? fallback }
        nonmutating set { Stored.defaults.set(newValue, forKey: key) }
    }
}

/// Settings kept in the user defaults: their saved value, else the default.
enum Stored {
    /// Where the settings live: the app's user defaults; a test can put its own suite here.
    nonisolated(unsafe) static var defaults = UserDefaults.standard

    static func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        Stored.defaults.object(forKey: key) as? Bool ?? fallback
    }

    static func int(_ key: String, _ fallback: Int) -> Int {
        Stored.defaults.object(forKey: key) as? Int ?? fallback
    }

    static func string(_ key: String, _ fallback: String = "") -> String {
        Stored.defaults.string(forKey: key) ?? fallback
    }

    static func double(_ key: String, _ fallback: Double) -> Double {
        Stored.defaults.object(forKey: key) as? Double ?? fallback
    }

    static func strings(_ key: String) -> [String] {
        Stored.defaults.stringArray(forKey: key) ?? []
    }

    /// A table by name (`[:]` if none). Typed calls keep the stored properties' initializers
    /// cheap for the type checker.
    static func table<Value>(_ key: String, of _: Value.Type) -> [String: Value] {
        Stored.defaults.dictionary(forKey: key) as? [String: Value] ?? [:]
    }
}
