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

/// The interface, routing, volumes, colors and audio settings. Held by `RouterModel` (`audioState`), which hands each property on.
@MainActor
@Observable
package final class AudioState {
    package var devices: [OutputDevice] = []
    /// Where audio is: one state instead of two flags that could contradict each other.
    /// Each change is logged.
    package var phase: AudioPhase = .stopped {
        didSet {
            if phase != oldValue {
                Log.audio.note("audio: %@ → %@", oldValue.rawValue, phase.rawValue)
            }
        }
    }

    /// Audio runs (also while it is set up anew).
    package var isRunning: Bool {
        phase == .running || phase == .restarting
    }

    /// Audio is being set up (off the main thread), or about to be: the interface shows it is
    /// starting.
    package var isStarting: Bool {
        phase == .waiting || phase == .starting || phase == .restarting
    }
    /// The launch is done (Core Audio answered, devices, chains and mixes are loaded).
    package var launched: Bool = false
    /// The system output's UID as last read (`checkSystemOutput`).
    package var systemOutputUID: String?
    package var errorMessage: String?
    package var selectedUID: String = Stored.string(Keys.device)
    package var captureUID: String = Stored.string(Keys.capture)
    /// What the running audio captures (`nil`: the system output), to notice when a chosen
    /// device comes or goes.
    package var capturing: String?
    package var routes: [ChannelSource] = []
    package var pairVolumes: [PairVolume] = []
    package var volumeKeysEnabled: Bool = Stored.bool(Keys.volumeKeys)
    /// `true` while the volume keys are enabled but the Accessibility permission is missing.
    package var needsAccessibilityPermission: Bool = false
    package var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    /// Whether effects are marked with the color of their output pair.
    package var colorCodePairs: Bool = Stored.bool(Keys.colorCodePairs) {
        didSet { Stored.defaults.set(colorCodePairs, forKey: Keys.colorCodePairs) }
    }

    /// Chosen color per routing entity (an output pair: its index; a mix or the stereo mix:
    /// "mix:<ID>" → color); the others use their standard or automatic color.
    package var pairColors: [String: String] = [:] {
        didSet { Stored.defaults.set(pairColors, forKey: Keys.pairColors) }
    }

    /// Colors not chosen are given automatically, as distinct as possible: hues spread evenly
    /// over all output pairs, mixes and the stereo mix (instead of the eight standard colors).
    package var distinctColors: Bool = Stored.bool(Keys.distinctColors) {
        didSet { Stored.defaults.set(distinctColors, forKey: Keys.distinctColors) }
    }

    /// Colors told apart with a color vision deficiency too (Okabe–Ito's palette instead of the
    /// eight standard colors); on by itself with macOS's "Differentiate without color".
    package var colorBlindColors: Bool = Stored.bool(Keys.colorBlindColors) {
        didSet {
            Stored.defaults.set(colorBlindColors, forKey: Keys.colorBlindColors)
            PairColor.colorBlind = colorsForColorBlindness
        }
    }

    /// macOS's "Differentiate without color" (Accessibility → Display), as last read.
    package var systemDifferentiatesWithoutColor = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor {
        didSet { PairColor.colorBlind = colorsForColorBlindness }
    }

    /// Whether the colors are the ones for color vision deficiencies now.
    package var colorsForColorBlindness: Bool {
        colorBlindColors || systemDifferentiatesWithoutColor
    }

    /// The latency (frames) each effect's dry signal was last given.
    package var appliedLatencies: [UUID: Int] = [:]
    /// Safety mute (Settings → Audio): on, its limit in dBFS, and the output pairs it silenced
    /// (a bit each, as the engine reports them).
    package var safetyMute: Bool = Stored.bool(Keys.safetyMute, true)
    package var safetyLimitDB: Double = Stored.double(Keys.safetyLimitDB, 6)
    package var safetyMuted: UInt64 = 0
    package var realtimeMode: Bool = Stored.bool(Keys.realtimeMode)
    package var realtimeBufferFrames: Int = {
        let saved = Stored.defaults.integer(forKey: Keys.realtimeBufferFrames)
        return saved > 0 ? saved : 128
    }()

    package var sampleRateRestarts: Bool = Stored.bool(Keys.sampleRateRestarts, true) {
        didSet { Stored.defaults.set(sampleRateRestarts, forKey: Keys.sampleRateRestarts) }
    }

    /// What a device's own volume buttons (a speaker's, headphones') change besides the outputs
    /// on that device: nothing else, what the volume keys change, or chosen mixes.
    package var deviceButtonsTarget: DeviceButtonsTarget = DeviceButtonsTarget(rawValue: Stored.defaults.string(forKey: Keys.deviceButtonsTarget) ?? "") ?? .own {
        didSet { Stored.defaults.set(deviceButtonsTarget.rawValue, forKey: Keys.deviceButtonsTarget) }
    }

    /// The mixes a device's volume buttons change (`deviceButtonsTarget` == .mixes).
    package var deviceButtonMixes: [String] = Stored.strings(Keys.deviceButtonMixes) {
        didSet { Stored.defaults.set(deviceButtonMixes, forKey: Keys.deviceButtonMixes) }
    }

    /// The output pairs (0 = 1/2) a device's volume buttons change (`deviceButtonsTarget` == .mixes).
    package var deviceButtonPairs: [Int] = Stored.strings(Keys.deviceButtonPairs).compactMap { Int($0) } {
        didSet { Stored.defaults.set(deviceButtonPairs.map(String.init), forKey: Keys.deviceButtonPairs) }
    }

    /// The mixes shown with their faders under the outputs in the menu bar.
    package var menuMixes: [String] = Stored.strings(Keys.menuMixes) {
        didSet { Stored.defaults.set(menuMixes, forKey: Keys.menuMixes) }
    }

    /// The mixes the volume keys change (besides the output pairs following them).
    package var volumeKeyMixes: [String] = Stored.strings(Keys.volumeKeyMixes) {
        didSet { Stored.defaults.set(volumeKeyMixes, forKey: Keys.volumeKeyMixes) }
    }

    /// Whether the volume keys also change outputs nothing is routed to (default: no).
    package var volumeKeysChangeIdleOutputs: Bool = Stored.bool(Keys.volumeKeysChangeIdleOutputs) {
        didSet { Stored.defaults.set(volumeKeysChangeIdleOutputs, forKey: Keys.volumeKeysChangeIdleOutputs) }
    }

    /// The system output is an aggregate device (e.g. interface + BlackHole): the tap then
    /// gets only silence while the apps are muted, so the menu shows a warning.
    /// (MasterChain's own output may be an aggregate device.)
    package var systemOutputIsAggregate: Bool = false
    /// The device to use as system output instead: the aggregate's first sub-device that isn't
    /// a virtual one like BlackHole (usually the audio interface), with its name.
    package var suggestedSystemOutput: (uid: String, name: String)?
    /// The combination's interfaces there when audio was set up last.
    package var combinationPresentAtStart: [String] = []

    /// Operating safety (`RouterModel_Health`)
    /// The audio thread's load in the last second (its longest cycle, as a share of the time a
    /// cycle has; 1 = it just made it).
    package var cpuLoad: Double = 0
    /// The average cycle's share (`cpuLoad` is the longest one's).
    package var cpuLoadAverage: Double = 0
    /// Dropouts since audio was set up (late cycles, overloads).
    package var dropouts: Int = 0
    /// When the last dropout was noticed.
    package var lastDropout: Date?
    /// The interfaces' own latency as measured when audio started (frames, by UID).
    package var deviceLatencies: [String: DeviceLatency] = [:]
    /// The aggregate's input side (the captures' and inputs' way in), frames.
    package var inputLatency: Int = 0
    /// Failed starts in a row (retried a few times while the interface is there).
    package var startRetries: Int = 0
    /// Settings → Audio: the combination as being edited (applied in one go with "Apply" or when
    /// the settings close – audio isn't set up anew at every step).
    package var editedInterfaceCombination: InterfaceCombination?
}

/// The effect chains, plugins and their states. Held by `RouterModel` (`effectState`), which hands each property on.
@MainActor
@Observable
package final class EffectState {
    package var eqProfiles: [EQProfile] = []
    package var chainBypassed: [Bool] = []
    package var chainAutoGain: [Bool] = []
    package var pairEffects: [[EffectSlot]] = []
    /// Live effect instances by slot ID, reused across changes so filters keep their state.
    package var effectNodes: [UUID: EffectNode] = [:]
    /// Load errors of JSFX slots (slot ID → message). Such slots pass the audio through.
    package var jsfxErrors: [UUID: String] = [:]
    /// Whether input/output gain knobs and meters are shown for each effect.
    package var showGainStaging: Bool = Stored.bool(Keys.showGainStaging) {
        didSet { Stored.defaults.set(showGainStaging, forKey: Keys.showGainStaging) }
    }

    package var jsfxFolders: [String] = []
    /// Browser filter: hide plugins that don't process audio (MIDI tools, synths, generators).
    /// Browser filter: hide plugins that can only be operated through their graphics.
    package var hideGraphicsOnlyJSFX: Bool = Stored.bool(Keys.hideGraphicsOnlyJSFX, false) {
        didSet { Stored.defaults.set(hideGraphicsOnlyJSFX, forKey: Keys.hideGraphicsOnlyJSFX) }
    }

    package var hideNonAudioJSFX: Bool = Stored.bool(Keys.hideNonAudioJSFX, true) {
        didSet { Stored.defaults.set(hideNonAudioJSFX, forKey: Keys.hideNonAudioJSFX) }
    }

    /// Plugins found in `jsfxFolders`.
    package var jsfxCatalog: [JSFXPluginEntry] = []
    package var isScanningJSFX: Bool = false
    package var scanGeneration: Int = 0
    /// Whether saved chains include the open plugin windows (position, size, placement)…
    package var saveWindowsWithChains: Bool = Stored.bool(Keys.saveWindowsWithChains, true) {
        didSet { Stored.defaults.set(saveWindowsWithChains, forKey: Keys.saveWindowsWithChains) }
    }

    /// … and whether loading a chain reopens them.
    package var restoreWindowsWithChains: Bool = Stored.bool(Keys.restoreWindowsWithChains, true) {
        didSet { Stored.defaults.set(restoreWindowsWithChains, forKey: Keys.restoreWindowsWithChains) }
    }

    /// Whether saved chains include the chain's rack window (position, size, placement) and the
    /// effects' sizes in the rack, and whether loading a chain restores them. Separate from the
    /// FX window options.
    package var rackWindowsWithChains: Bool = Stored.bool(Keys.rackWindowsWithChains, true) {
        didSet { Stored.defaults.set(rackWindowsWithChains, forKey: Keys.rackWindowsWithChains) }
    }

    /// Chains saved in REAPER's FX chains folder, where REAPER lists them (and MasterChain lists
    /// REAPER's chains too).

    /// More folders saved chains (REAPER FX chains) are read from, besides MasterChain's and
    /// REAPER's (Settings → Chains & presets).
    /// Where chains are saved and read from, in order (see `FolderOrder`).
    package var chainFolderOrder: [String] = FolderOrder.chains.entries {
        didSet { FolderOrder.chains.entries = chainFolderOrder }
    }

    /// Where presets are saved and read from, in order (see `FolderOrder`).
    package var presetFolderOrder: [String] = FolderOrder.presets.entries {
        didSet { FolderOrder.presets.entries = presetFolderOrder }
    }

    package var loadedChains: [String: RouterModel.LoadedChain] = [:]
    /// The preset last loaded or saved per effect (slot ID, or EQ profile ID): the name a save offers.
    package var lastPresetNames: [UUID: String] = [:]
    /// Saved chain (file name) each pair loads at launch, per device UID and pair. Saved.
    package var startupChains: [String: String] = [:] {
        didSet { Stored.defaults.set(startupChains, forKey: Keys.startupChains) }
    }

    /// Last failed load per slot, so a broken file isn't recompiled on every change.
    package var failedJSFX: [UUID: (path: String, sampleRate: Double)] = [:]
    #if AUDIO_UNITS
        /// Audio Units: units instantiated (asynchronously) and waiting for their node, loads in
        /// progress (slot → sample rate), and failed loads (not retried on every change).
        package var loadedAUs: [UUID: (unit: AVAudioUnit, component: AUComponent, sampleRate: Double, state: Data?)] = [:]
    #endif
    #if AUDIO_UNITS
        package var loadingAUs: [UUID: Double] = [:]
    #endif
    #if AUDIO_UNITS
        package var failedAUs: [UUID: (component: AUComponent, sampleRate: Double)] = [:]
    #endif
    #if AUDIO_UNITS
        /// Why an Audio Unit slot isn't running, by slot.
        package var auErrors: [UUID: String] = [:]
    #endif
    #if AUDIO_UNITS
        package var auStateTimer: Timer?
    #endif
    #if AUDIO_UNITS
        /// Which place shows a slot's interface ("window", "effects", "rack", "menu").
        package var auInterfaceOwners: [UUID: String] = [:]
    #endif
    #if AUDIO_UNITS
        /// Slots whose unit is loaded anew because it gave no new interface (a fresh instance gives
        /// one), and those whose plugin window opens again with it.
        package var auReloads: Set<UUID> = []
    #endif
    #if AUDIO_UNITS
        package var auReopenWindows: Set<UUID> = []
    #endif
    /// Audio Unit windows to reopen once their units are loaded (see `reopenPluginWindows`).
    package var pendingAUWindows: [UUID: ChainPreset.WindowState] = [:]
    /// How each Audio Unit's interface is scaled (missing: automatically), by slot ID.
    package var auScalings: [String: String] = Stored.table(Keys.auInterfaceScaling, of: String.self) {
        didSet { Stored.defaults.set(auScalings, forKey: Keys.auInterfaceScaling) }
    }

    /// Audio Units whose interface comes from a process of their own (seen when it was shown).
    package var remoteAudioUnits: Set<UUID> = []
    /// A/B: per effect the setting it doesn't play now, and the effects playing B.
    package var abOther: [UUID: EffectABSetting] = [:]
    package var abShowsB: Set<UUID> = []
    #if AUDIO_UNITS
        package var auFolders: [String] = Stored.strings(Keys.auFolders)
    #endif
    /// Per slot: what was taken over when its plugin changed format (shown in the effects window).
    package var formatNotes: [UUID: String] = [:]
    /// Per slot: parameters (by name) to carry over once its plugin in the other format is loaded.
    package var pendingFormatParams: [UUID: [PluginFormats.Parameter]] = [:]
    #if CLAP
        /// More folders with CLAP effects, besides the usual ones.
        package var clapFolders: [String] = Stored.strings(Keys.clapFolders) {
            didSet { Stored.defaults.set(clapFolders, forKey: Keys.clapFolders) }
        }

        /// Slots whose CLAP effect couldn't be loaded (with this ID and rate): not tried again on
        /// every change.
        package var failedCLAP: [UUID: (id: String, sampleRate: Double)] = [:]
        /// The parameter values last handed to each CLAP effect from its slot (only changes of the
        /// slot's values – a loaded chain, a scene, a slider – go to the plugin, never stale ones).
        package var appliedCLAPParams: [UUID: [Int: Double]] = [:]
        /// Which place shows each CLAP effect's interface ("window", "effects", "rack", a mixer
        /// strip's): a plugin has one interface, shown in one place at a time.
        package var clapGUIOwners: [UUID: String] = [:]
    #endif
    #if CLAP && AUDIO_UNITS
        /// The installed Audio Units, kept a minute (asking macOS takes a moment; menus ask often).
        package var cachedAudioUnits: (time: Date, units: [AUComponent])?
    #endif
    #if AUDIO_UNITS
        /// The Audio Units found in `auFolders`.
        package var extraAudioUnits: [AUComponent] = []
    #endif
    #if AUDIO_UNITS
        /// The interface of a slot's Audio Unit for the effects window: the kept one, or a new one
        /// requested from the unit (`nil` if it has none).
        /// `place` tells apart the places showing it at the same time (effects window, rack): a
        /// view can only be in one place, so each gets an interface of its own.
        /// Changes when an interface moved from one place to another (the places then refresh).
        package var auInterfaceRevision: Int = 0
    #endif
    #if AUDIO_UNITS
        /// Natural size of each Audio Unit's interface (for the rack's zoom and width).
        package var auInterfaceSizes: [UUID: CGSize] = [:]
    #endif
}

/// The input mixes, their sources and the mixer window. Held by `RouterModel` (`mixerState`), which hands each property on.
@MainActor
@Observable
package final class MixerState {
    package var inputMixes: [InputMix] = []
    /// Strips marked in the mixer (`RouterModel.clickStrip`), and the last one clicked.
    package var selectedStrips: Set<StripRef> = []
    package var selectionAnchor: StripRef?
    /// Doing a control's action on the other marked strips (they don't spread it again).
    package var spreading = false
    package var sourceInputGains: [String: Double] = [:]
    package var invertedSources: Set<String> = Set(Stored.strings(Keys.invertedSources))
    package var sourceChains: [SourceChain] = []
    /// The mixes applications that start playing (without a rule of their own) arrive in – one
    /// strip in each.
    package var newAppMixIDs: [UUID] = MixerState.storedNewAppMixes() {
        didSet { Stored.defaults.set(newAppMixIDs.map(\.uuidString), forKey: Keys.newAppMixIDs) }
    }

    /// The mix docked on the mixer's left (the others scroll beside it); nil: none.
    package var dockedMixID: UUID? = MixerState.storedDockedMix() {
        didSet { Stored.defaults.set(dockedMixID?.uuidString ?? "", forKey: Keys.dockedMixID) }
    }

    private static func storedNewAppMixes() -> [UUID] {
        Stored.strings(Keys.newAppMixIDs).compactMap(UUID.init)
    }

    private static func storedDockedMix() -> UUID? {
        Stored.defaults.string(forKey: Keys.dockedMixID).flatMap(UUID.init)
    }

    /// The VCA and mute groups of mixes (see `RouterModel.mixerGroups`).
    package var mixerGroups: [MixerGroup] = RouterModel.storedMixerGroups()
    /// See `RouterModel.outputOrderChanged` and `linksSuspended`.
    package var outputOrderChanged = 0
    package var linksSuspended: Set<UUID> = []

    /// The input matrix marks the sources in no mix (for a while, after "Show unassigned sources").
    package var highlightsUnassigned = false

    /// Counts changes of the outputs' default chains from elsewhere (a scene), so the Rules redraw.
    package var outputDefaultChainsVersion = 0

    /// Counts Recall Safe changes (so the strips that show it redraw).
    package var recallSafeVersion = 0

    /// The sources' meters with their RMS level and loudness (Settings → Mixer).
    package var sourceMeterDetail: Bool = Stored.bool(Keys.sourceMeterDetail, false) {
        didSet { Stored.defaults.set(sourceMeterDetail, forKey: Keys.sourceMeterDetail) }
    }

    /// The loudness (LUFS, EBU R 128) of mixes and outputs in the mixer, below their faders.
    package var mixerShowsLoudness: Bool = Stored.bool(Keys.mixerShowsLoudness, true) {
        didSet { Stored.defaults.set(mixerShowsLoudness, forKey: Keys.mixerShowsLoudness) }
    }

    /// The mix for new applications docked on the mixer's left (else among the other mixes).
    /// Whether the mixes are loaded (everything else is placed from then on).
    package var mixesLoaded: Bool = false
    package var ensuringEverythingElse: Bool = false
    /// Output strips in the mixer (each output pair: its chain, volume, mute, meters).
    package var mixerShowsOutputs: Bool = Stored.bool(Keys.mixerShowsOutputs) {
        didSet { Stored.defaults.set(mixerShowsOutputs, forKey: Keys.mixerShowsOutputs) }
    }

    /// Widths of the mixer's strips the user changed (by key: "source-<id>", "mix-<id>",
    /// "stereo"), kept across launches.
    package var mixerStripWidths: [String: Double] = Stored.table(Keys.mixerStripWidths, of: Double.self) {
        didSet { Stored.defaults.set(mixerStripWidths, forKey: Keys.mixerStripWidths) }
    }

    /// Heights of JSFX plugins' embedded views in the strips the user changed (by the effect's
    /// slot ID), kept across launches; missing: the height the plugin asks for
    /// (`RouterModel.jsfxRequestedHeight`).
    package var mixerJSFXHeights: [String: Double] = Stored.table(Keys.mixerJSFXHeights, of: Double.self) {
        didSet { Stored.defaults.set(mixerJSFXHeights, forKey: Keys.mixerJSFXHeights) }
    }

    /// JSFX plugins whose embedded view in the strips is scaled freely (by slot ID; "Free
    /// scaling"): a plugin drawn as a mixer strip takes the strip's width, not its own; a flat
    /// one may be as high as any other.
    package var mixerJSFXFreeScaling: Set<String> = Set(Stored.strings(Keys.mixerJSFXFreeScaling)) {
        didSet { Stored.defaults.set(mixerJSFXFreeScaling.sorted(), forKey: Keys.mixerJSFXFreeScaling) }
    }

    /// The faders' share of the mixer panel's height (with pan, mute/solo and the value), the
    /// same for all strips; changed with the handle above the faders.
    package var mixerFaderShare: Double = Stored.double(Keys.mixerFaderShare, RouterModel.defaultMixerFaderShare) {
        didSet { Stored.defaults.set(mixerFaderShare, forKey: Keys.mixerFaderShare) }
    }

    /// While the handle is dragged (saved when it ends).
    package var mixerFaderDragShare: Double?
    /// Plugin views hidden in the mixer, per effect and strip ("<source or mix id>/<slot id>").
    /// Plugin views opened in mixer strips ("strip/slot"); the others stay closed.
    package var mixerShownViews: Set<String> = Set(Stored.strings(Keys.mixerShownViews)) {
        didSet { Stored.defaults.set(mixerShownViews.sorted(), forKey: Keys.mixerShownViews) }
    }
    /// Mixes folded in the mixer: only their own strip shows, not their sources' (mix ids).
    package var mixerCollapsedMixes: Set<String> = Set(Stored.strings(Keys.mixerCollapsedMixes)) {
        didSet { Stored.defaults.set(mixerCollapsedMixes.sorted(), forKey: Keys.mixerCollapsedMixes) }
    }

    /// Raised when the mixer window is opened or shows another tab: it then grows (once) to
    /// show what the tab holds.
    package var mixerFitRequest = 0
    /// The chain the mixer window's effects tab shows (its own, apart from the effects window's).
    @ObservationIgnored package let effectsSelection = EffectsSelection()
    /// The chain of the mix touched last in the mixer: the effects tab shows it.
    package var lastTouchedChain: Int?
    /// What the mixer window shows (mixer, matrix, effects, graph, rules, audio).
    package var mixerTab: MixerTab = .init(rawValue: Stored.string(Keys.mixerTab)) ?? .mixer {
        didSet { Stored.defaults.set(mixerTab.rawValue, forKey: Keys.mixerTab) }
    }

    package var appRules: [AppRule] = RouterModel.loadAppRules()
}

/// How things are shown: windows, overview, racks, display settings. Held by `RouterModel` (`viewState`), which hands each property on.
@MainActor
@Observable
package final class ViewState {
    /// Open graphics windows of JSFX plugins, by slot ID.
    /// Effects' own windows (plugin graphics or EQ), by slot ID.
    package var jsfxGraphicsWindows: [UUID: any EffectWindow] = [:]
    /// Whether the menu shows the plugins' graphics under each pair.
    /// How the menu shows each pair's effects: compact summary, list of all effects, or one effect.
    package var menuEffectsMode: MenuEffectsMode = .list {
        didSet { Stored.defaults.set(menuEffectsMode.rawValue, forKey: Keys.menuEffectsMode) }
    }
    /// Per chain (index as a string): its own view in the menu, where chosen there.
    package var menuEffectsModes: [String: String] = Stored.defaults.dictionary(forKey: Keys.menuEffectsModes) as? [String: String] ?? [:] {
        didSet { Stored.defaults.set(menuEffectsModes, forKey: Keys.menuEffectsModes) }
    }

    /// The view of a chain's effects in the menu: its own, else the one for all.
    package func menuEffectsMode(for chain: Int) -> MenuEffectsMode {
        menuEffectsModes[String(chain)].flatMap(MenuEffectsMode.init(rawValue:)) ?? menuEffectsMode
    }

    /// Translucent ("glass") backgrounds for MasterChain's windows. Stored under
    /// `Keys.glassWindows`; open windows follow at once (they re-tint on model changes).
    package var glassWindows: Bool = Stored.bool(Keys.glassWindows) {
        didSet { Stored.defaults.set(glassWindows, forKey: Keys.glassWindows) }
    }

    /// See `GraphicsLoad`.
    /// How often meters refresh (per second) – Settings → Windows.
    package var meterFrameRate: Int = GraphicsLoad.meterRate {
        didSet { Stored.defaults.set(meterFrameRate, forKey: GraphicsLoad.meterRateKey) }
    }

    /// At most this many frames per second for plugin graphics.
    package var graphicsFrameRate: Int = GraphicsLoad.graphicsRate {
        didSet { Stored.defaults.set(graphicsFrameRate, forKey: GraphicsLoad.graphicsRateKey) }
    }

    package var reduceGraphics: Bool = Stored.bool(Keys.reduceGraphics) {
        didSet { Stored.defaults.set(reduceGraphics, forKey: Keys.reduceGraphics) }
    }

    package var pluginMinimalTitleBars: [UUID: Bool] = Dictionary(uniqueKeysWithValues:
        Stored.table(Keys.pluginMinimalTitleBars, of: Bool.self)
            .compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    package var minimalTitleBars: Bool = Stored.bool(Keys.minimalTitleBars)
    /// Plugin windows that are open (or were open when the app quit), by slot. Saved.
    package var openWindowStates: [UUID: ChainPreset.WindowState] = [:]
    /// The effect shown per pair in the menu's "one plugin" view.
    /// Saved per audio interface and pair, so it is still there after a restart.
    package var menuSelectedSlots: [String: String] = [:] {
        didSet { Stored.defaults.set(menuSelectedSlots, forKey: Keys.menuSelectedSlots) }
    }

    /// Where the rack window sits (normal, always on top, on the desktop).
    /// Placement per rack window ("all" or "pair-N"), saved.
    package var rackPlacements: [String: RackPlacement] = [:] {
        didSet { Stored.defaults.set(rackPlacements.mapValues(\.rawValue), forKey: Keys.rackPlacement) }
    }

    #if !MINIMAL
        package var rackWindows: [String: any RackWindow] = [:]
    #endif
    package var singleViews: [String: OverviewColumn] = (Stored.defaults.data(forKey: Keys.singleViews)
        .flatMap { try? JSONDecoder().decode([String: OverviewColumn].self, from: $0) }) ?? [:]
    package var pluginWindowPlacements: [UUID: RackPlacement] = [:]
    /// Plugin windows (by slot) whose plugin follows the window size (instead of being zoomed), saved.
    package var pluginWindowReflow: Set<UUID> = [] {
        didSet { Stored.defaults.set(pluginWindowReflow.map(\.uuidString), forKey: Keys.pluginWindowReflow) }
    }

    /// Plugin windows (by slot) that show gain staging strips next to the plugin, saved.
    package var pluginWindowGainStaging: Set<UUID> = [] {
        didSet { Stored.defaults.set(pluginWindowGainStaging.map(\.uuidString), forKey: Keys.pluginWindowGainStaging) }
    }

    package var showPlacementInPluginWindows: Bool = true
    package var overviewColumns: [OverviewColumn] = RouterModel.loadOverviewColumns()
    package var overviewShortcut: KeyShortcut = .load(key: Keys.overviewShortcut) ?? .overviewDefault
    package var overviewHotKeyEnabled: Bool = Stored.bool(Keys.overviewHotKey, true)
    /// Whether scenes include the window layout (open FX, EQ and rack windows with positions)
    /// and the display settings – when saving and when loading.
    package var sceneIncludesWindows: Bool = Stored.bool(Keys.sceneIncludesWindows, true) {
        didSet { Stored.defaults.set(sceneIncludesWindows, forKey: Keys.sceneIncludesWindows) }
    }

    package var sceneIncludesDisplay: Bool = Stored.bool(Keys.sceneIncludesDisplay, true) {
        didSet { Stored.defaults.set(sceneIncludesDisplay, forKey: Keys.sceneIncludesDisplay) }
    }

    /// Bumped when files or saved settings that views list change (scenes, presets): what reads
    /// them reads this too, so it follows.
    package var fileRevision: Int = 0
    /// The OSC address the next MIDI control moved is learned onto (MIDI learn on a control, or
    /// in Settings → Remote control); nil when not learning.
    package var midiLearning: String?
    /// The meters that reached 0 dBFS since their lamp was last clicked ("mix-<n>", "out-<pair>"):
    /// their clip lamps, and a mark at the menu bar icon.
    package var clips: Set<String> = []
    /// Whether an output's meter clipped: only there it distorts (inside, the engine runs in
    /// floating point) – the mark at the menu bar icon.
    package var outputClipped: Bool {
        clips.contains { $0.hasPrefix("out-") }
    }
    /// Per place and effect ("place|slot ID"): its interface, its controls or both (one below the
    /// other), as chosen in the rack's zoom menu; missing: the interface when it is here (or first
    /// comes here), else the controls.
    package var rackInterfaceModes: [String: String] = Stored.table(Keys.rackInterfaceModes, of: String.self) {
        didSet { Stored.defaults.set(rackInterfaceModes, forKey: Keys.rackInterfaceModes) }
    }
}

// MARK: Where the state classes' settings are in settings.cson (see `SettingField`)

extension AudioState {
    package static let settingFields: [SettingField] = [
        .at(Keys.appleLanguages, "general.language", .language),
        .at(Keys.volumeKeys, "general.volume_keys"),
        .at(Keys.volumeKeysChangeIdleOutputs, "general.volume_keys_change_idle_outputs"),
        .at(Keys.deviceButtonsTarget, "general.device_buttons_target"),
        .at(Keys.deviceButtonMixes, "general.device_button_mixes"),
        .at(Keys.deviceButtonPairs, "general.device_button_outputs"),
        .at(Keys.menuMixes, "general.menu_mixes"),
        .at(Keys.volumeKeyMixes, "general.volume_key_mixes"),
        .at(Keys.dockQuitBehavior, "general.dock_quit"),
        .at(Keys.device, "audio.interface"),
        .at(Keys.fallbackDevice, "audio.fallback_interface"),
        .at(Keys.devicesByPort, "audio.devices_by_usb_port"),
        .at(Keys.newAppChain, "mixer.other_applications_chain"),
        .at(Keys.outputDefaultChains, "mixer.output_default_chains"),
        .at(Keys.virtualOutputVolume, "audio.virtual_output_volume"),
        .at(Keys.silenceWhileStarting, "audio.silence_while_starting"),
        .at(Keys.limiterAfterPost, "audio.limiter_after_post_fader"),
        .at(Keys.combinationAddsChannels, "audio.combined_interfaces_add_channels"),
        .at(Keys.recallSafe, "scenes.recall_safe"),
        .at("outputDelays", "audio.delay_compensation"),
        .at("outputDelaysAligned", "audio.delay_compensation_aligned"),
        .at(Keys.outputDelaysNotAligned, "audio.delay_compensation_not_aligned"),
        .at(Keys.delayPerOutput, "audio.delay_per_output"),
        .at(Keys.ownOutputStreams, "audio.own_output_streams"),
        .at(Keys.systemOutputOnMasterChain, "audio.system_output_on_masterchain"),
        .at(Keys.masterChainBaseDevice, "audio.masterchain_devices_interface"),
        .at(Keys.ownStreamsLowLatency, "audio.own_streams_low_latency"),
        .at(Keys.capture, "audio.capture", in: .current),
        .at(Keys.realtimeMode, "audio.realtime_mode"),
        .at(Keys.realtimeBufferFrames, "audio.buffer_frames"),
        .at(Keys.masterChainDevicesByDefault, "audio.master_chain_devices.create_by_default"),
        .at(Keys.masterChainDeviceCount, "audio.master_chain_devices.count"),
        .at(Keys.safetyMute, "audio.safety_mute"),
        .at(Keys.safetyLimitDB, "audio.safety_limit_db"),
        .at(Keys.sampleRateRestarts, "audio.sample_rate_restarts"),
        .at("interfaceCombination", "audio.combined_interfaces", .json),
        .at("channelNames", "audio.channel_names"),
        .at(Keys.channelNamesToDevice, "audio.write_channel_names"),
        .at(Keys.routingShowsAllOutputs, "routing.show_all_outputs"),
        .at(Keys.routingMatrixSinglePoints, "routing.single_points"),
        .at(Keys.colorCodePairs, "colors.color_coding", in: .current),
        .at(Keys.distinctColors, "colors.distinct"),
        .at(Keys.colorBlindColors, "colors.color_blind"),
        .at(Keys.pairColors, "colors.chosen", in: .current),
        .at(Keys.routes, "outputs.routing", in: .current),
        .at(Keys.volumes, "outputs.volumes", in: .current),
        .at(Keys.currentStates, "app.current_scene", in: .state),
        .at(Keys.startupStates, "launch.scene"),
        .at(Keys.sceneFingerprints, "app.scene_fingerprint", in: .state),
        .at(Keys.running, "app.was_running", in: .state),
        .at(Keys.channelNamesWritten, "app.channel_names_written", in: .state),
        .at("masterChainAddedDevices", "app.masterchain_devices", in: .state),
        .at("masterChainDeviceNames", "app.masterchain_device_names", in: .state),
    ]
}

extension EffectState {
    package static let settingFields: [SettingField] = [
        .at(Keys.eqProfiles, "effects.eq_settings", .json, in: .current),
        .at(Keys.showGainStaging, "effects.show_gain_staging"),
        .at(Keys.hideNonAudioJSFX, "effects.hide_non_audio_jsfx"),
        .at(Keys.hideGraphicsOnlyJSFX, "effects.hide_graphics_only_jsfx"),
        .at(Keys.hideAppleAudioUnits, "effects.hide_apple_audio_units"),
        .at(Keys.effectsWindowCurveHeight, "effects.eq_curve_height"),
        .at(Keys.jsfxFolders, "effects.jsfx_folders"),
        .at(Keys.auFolders, "effects.audio_unit_folders"),
        .at(Keys.clapFolders, "effects.clap_folders"),
        .at(Keys.pluginFavorites, "effects.favorites"),
        .at(Keys.effectsDetailMode, "effects.detail_mode"),
        .at(Keys.effectsControlsCollapsed, "effects.controls_collapsed"),
        .at(Keys.auInterfaceScaling, "effects.audio_unit_scaling"),
        .at(Keys.auMoveInterfaces, "effects.audio_unit_move_interfaces"),
        .at(Keys.saveWindowsWithChains, "chains.save_windows"),
        .at(Keys.restoreWindowsWithChains, "chains.restore_windows"),
        .at(Keys.rackWindowsWithChains, "chains.save_single_view"),
        .at(Keys.chainFolderOrder, "chains.folders"),
        .at(Keys.presetFolderOrder, "chains.preset_folders"),
        .at(Keys.loadedChains, "chains.loaded", .json, in: .state),
        .at(Keys.effects, "chains.output_chains", in: .current),
        .at(Keys.chainBypass, "chains.bypass", in: .current),
        .at(Keys.chainAutoGain, "chains.auto_gain", in: .current),
        .at(Keys.startupChains, "launch.chains"),
        .at(Keys.auCrashedAtQuit, "app.audio_unit_crashed_at_quit", in: .state),
        .at(Keys.auReadingStateAtQuit, "app.audio_unit_reading_at_quit", in: .state),
        .at(Keys.menuSelectedSlots, "app.menu_selected_effects", in: .state),
        .at(Keys.menuEffectsModes, "app.menu_effects_views", in: .state),
    ]
}

extension MixerState {
    package static let settingFields: [SettingField] = [
        .at(Keys.inputMixes, "mixer.mixes", in: .current),
        .at(Keys.minimalMix, "mixer.minimal_mix", in: .current),
        .at(Keys.sourceInputGains, "mixer.input_gains_db", in: .current),
        .at(Keys.invertedSources, "mixer.inverted_sources", in: .current),
        .at(Keys.newAppMixIDs, "mixer.new_applications_to", in: .current),
        .at(Keys.dockedMixID, "mixer.docked_mix", in: .current),
        .at(Keys.mixerFaderShare, "mixer.fader_share"),
        .at(Keys.mixerShowsIdleDevices, "mixer.show_idle_devices"),
        .at(Keys.multichannelNarrowAfter, "mixer.multichannel_narrow_after_s"),
        .at(Keys.multichannelSilentAfter, "mixer.multichannel_silent_after_s"),
        .at(Keys.upmixCrossover, "mixer.upmix_crossover_hz"),
        .at(Keys.upmixCenterDB, "mixer.upmix_center_db"),
        .at(Keys.upmixLFEDB, "mixer.upmix_lfe_db"),
        .at(Keys.upmixFullRange, "mixer.upmix_full_range"),
        .at(Keys.mixerShowsIdleSources, "mixer.show_idle_sources"),
        .at(Keys.mixerGroups, "mixer.groups", .json, in: .current),
        .at(Keys.mixerShowsLoudness, "mixer.show_loudness"),
        .at(Keys.mixerShowsGroupBar, "mixer.show_group_bar"),
        .at(Keys.sourceMeterDetail, "mixer.source_meter_detail"),
        .at(Keys.mixerShowsOutputs, "mixer.show_outputs"),
        .at(Keys.mixerStripWidths, "mixer.strip_widths", in: .state),
        .at(Keys.mixerJSFXHeights, "mixer.jsfx_heights", in: .state),
        .at(Keys.mixerJSFXFreeScaling, "mixer.jsfx_free_scaling", in: .state),
        .at(Keys.mixerShownViews, "mixer.shown_views", in: .state),
        .at(Keys.mixerCollapsedMixes, "mixer.collapsed_mixes", in: .state),
        .at(Keys.mixerTab, "mixer.tab", in: .state),
        .at(Keys.appRules, "rules", .json),
    ]
}

extension ViewState {
    package static let settingFields: [SettingField] = [
        .at(Keys.menuEffectsMode, "display.menu_effects"),
        .at(Keys.menuHiddenEffectPairs, "display.menu_hidden_effect_outputs"),
        .at(Keys.glassWindows, "display.glass_windows"),
        .at(Keys.minimalTitleBars, "display.minimal_title_bars"),
        .at(Keys.reduceGraphics, "display.reduce_graphics"),
        .at(GraphicsLoad.meterRateKey, "display.meter_fps"),
        .at(GraphicsLoad.graphicsRateKey, "display.plugin_graphics_fps"),
        .at(Keys.showPlacementInPluginWindows, "windows.placement_controls"),
        .at(Keys.pluginMinimalTitleBars, "windows.plugin_minimal_title_bars", in: .current),
        .at(Keys.pluginWindowGainStaging, "windows.plugin_gain_staging", in: .current),
        .at(Keys.pluginWindowPlacement, "windows.plugin_placements", in: .current),
        .at(Keys.pluginWindowReflow, "windows.plugin_reflow", in: .current),
        .at(Keys.rackInterfaceModes, "windows.interface_modes", in: .current),
        .at(Keys.rackPlacement, "windows.single_view_placements", in: .current),
        .at(Keys.rackOpen, "windows.open_single_views", in: .current),
        .at(Keys.singleViews, "windows.single_views", .json, in: .current),
        .at(Keys.openPluginWindows, "windows.open_plugin_windows", .json, in: .current),
        .at(Keys.overviewColumns, "overview.columns", .json, in: .current),
        .at(Keys.overviewViews, "overview.views", .json, in: .current),
        .at(Keys.overviewLayout, "overview.layout", .json, in: .current),
        .at(Keys.overviewHotKey, "general.overview_shortcut_enabled"),
        .at(Keys.overviewShortcut, "general.overview_shortcut", .json),
        .at(Keys.sceneIncludesWindows, "scenes.include_windows"),
        .at(Keys.sceneIncludesDisplay, "scenes.include_display"),
        .at(Keys.sceneSaveParts, "scenes.save_parts"),
        .at(Keys.sceneLoadParts, "scenes.load_parts"),
        .at(Keys.sceneLoadWithoutRestart, "scenes.load_without_restart"),
        .at(Keys.sceneCrossfade, "scenes.crossfade"),
    ]
}

/// Where audio is.
package enum AudioPhase: String {
    /// Not running, nothing being set up.
    case stopped
    /// Not running; set up as soon as Core Audio has settled after a stop.
    case waiting
    /// Being set up, not running yet (launch, start).
    case starting
    /// Running.
    case running
    /// Running and being set up anew.
    case restarting

    /// Setting audio up (anew, if it runs).
    package var settingUp: AudioPhase {
        self == .running || self == .restarting ? .restarting : .starting
    }

    /// About to set audio up (Core Audio settles first): running ones count as restarting.
    package var waitingToSetUp: AudioPhase {
        self == .running || self == .restarting ? .restarting : .waiting
    }

    /// Done setting up without a result: running as before, or stopped.
    package func setupEnded(running: Bool) -> AudioPhase {
        running ? .running : .stopped
    }
}

/// What a device's own volume buttons change besides the outputs on that device.
package enum DeviceButtonsTarget: String, CaseIterable, Identifiable {
    /// Only the outputs on the device.
    case own
    /// Also what the volume keys change (outputs and mixes following them).
    case keys
    /// Also chosen outputs and mixes.
    case mixes

    package var id: String { rawValue }
}
