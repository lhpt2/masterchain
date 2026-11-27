import AppKit
import Carbon.HIToolbox
#if AUDIO_UNITS
@preconcurrency import AudioToolbox
import AVFoundation
#endif
import CoreAudio
import CryptoKit
import Foundation
import Observation
import MasterChainCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// How the menu shows each pair's effects.
enum MenuEffectsMode: String, CaseIterable, Identifiable {
    /// One line per pair with a summary of its chain.
    case compact
    /// Every effect of the chain, with bypass and buttons to open it.
    case list
    /// One effect at a time (with its graphics), switchable with ‹ ›.
    case single

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .compact: "Compact"
        case .list: "List"
        case .single: "One plugin"
        }
    }
    var symbol: String {
        switch self {
        case .compact: "text.justify.left"
        case .list: "list.bullet"
        case .single: "rectangle.on.rectangle"
        }
    }
}

@MainActor
@Observable
final class RouterModel {
    var devices: [OutputDevice] = []
    var isRunning = false
    var errorMessage: String? = nil

    var selectedUID: String = Stored.string(Keys.device) {
        willSet { saveEffectsNow() } // the old device's chains, before the new device's load
        didSet {
            defaults.set(selectedUID, forKey: Keys.device)
            loadRoutes()
            loadVolumes()
            loadEffects()
            if isRunning { start() }
        }
    }

    /// Whose output MasterChain captures as the stereo mix: empty for the system output (it
    /// follows System Settings → Sound), or a device's UID – e.g. BlackHole, so only the apps
    /// playing there go through MasterChain. A device that isn't there: the system output.
    var captureUID: String = Stored.string(Keys.capture) {
        didSet {
            guard captureUID != oldValue else { return }
            defaults.set(captureUID, forKey: Keys.capture)
            if isRunning { start() }
        }
    }

    /// What the running audio captures (`nil`: the system output), to notice when a chosen
    /// device comes or goes.
    var capturing: String?

    /// `captureUID` for "all applications on every interface": a tap of everything that plays,
    /// whatever device it plays to.
    static let captureAllDevices = "*all*"

    var capturesAllDevices: Bool { captureUID == Self.captureAllDevices }

    /// The device being captured, if one is chosen and present.
    var captureDevice: OutputDevice? {
        captureUID.isEmpty || capturesAllDevices ? nil : devices.first { $0.uid == captureUID }
    }

    /// What is captured now, to compare (`capturing`).
    var captureKey: String? { capturesAllDevices ? Self.captureAllDevices : captureDevice?.uid }

    /// Name of the system output (System Settings → Sound), for menus.
    var systemOutputName: String? {
        CA.defaultOutputDeviceUID().flatMap { uid in devices.first { $0.uid == uid }?.name }
    }

    /// Source per output channel of the selected device (index 0 = output 1).
    /// Saved per device, so every audio interface keeps its own routing.
    var routes: [ChannelSource] = [] {
        didSet {
            router.setRoutes(routes)
            // Only save while the device is present – otherwise an empty routing would
            // overwrite the saved one (e.g. interface not yet connected at launch).
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.routes) as? [String: [Int]] ?? [:]
            all[selectedUID] = RoutingStorage.encode(routes)
            defaults.set(all, forKey: Keys.routes)
        }
    }


    /// Volume per output pair of the selected device (index 0 = 1/2). Saved per device.
    var pairVolumes: [PairVolume] = [] {
        didSet {
            router.setChannelGains(Volume.channelGains(pairVolumes, channelCount: channelCount))
            guard !selectedUID.isEmpty, selectedDevice != nil, let data = Volume.encode(pairVolumes) else { return }
            var all = defaults.dictionary(forKey: Keys.volumes) as? [String: Data] ?? [:]
            all[selectedUID] = data
            defaults.set(all, forKey: Keys.volumes)
        }
    }

    /// The settings of every EQ in all chains (of all devices), each stored under its slot's ID.
    /// (Called profiles for historical reasons: EQs used to share named profiles.)
    var eqProfiles: [EQProfile] {
        didSet {
            scheduleEQSave()
            effectsChanged()
        }
    }

    /// Whole chain bypassed per output pair (the effects keep their own on/off state). Saved per device.
    var chainBypassed: [Bool] = [] {
        didSet {
            pushEffects()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainBypass) as? [String: [Bool]] ?? [:]
            all[selectedUID] = chainBypassed
            defaults.set(all, forKey: Keys.chainBypass)
        }
    }

    /// Automatic gain compensation for the whole chain, per output pair. Saved per device.
    var chainAutoGain: [Bool] = [] {
        didSet {
            pushAutoGain()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainAutoGain) as? [String: [Bool]] ?? [:]
            all[selectedUID] = chainAutoGain
            defaults.set(all, forKey: Keys.chainAutoGain)
        }
    }

    /// Effect chain per output pair of the selected device (index 0 = 1/2). Saved per device.
    var pairEffects: [[EffectSlot]] = [] {
        didSet {
            // Only a captured Audio Unit state (nothing that changes the sound): no new chains.
            if !capturingStates { effectsChanged() }
            scheduleEffectsSave()
        }
    }

    /// The input mixes (Mixer window): applications and inputs, on output pairs or as a
    /// routing source. Saved for all interfaces.
    var inputMixes: [InputMix] = [] {
        didSet { mixesChanged() }
    }

    /// The mixes as the engine runs them.
    var engineMixes: [InputMix] { inputMixes }

    /// The sources whose chains run, as last handed to the engine.
    @ObservationIgnored var pushedSources: [InputMixStorage.Source] = []

    /// While the mixes and the stereo mix change together (a source moving between them): one
    /// update afterwards, not one per step – a step in between (the source in neither) would
    /// set audio up anew, which other apps playing to a MasterChain device (browser tabs) don't
    /// survive.
    @ObservationIgnored var changingMixes = false

    func changeMixes(_ change: () -> Void) {
        changingMixes = true
        change()
        changingMixes = false
        mixesChanged()
    }

    func mixesChanged() {
        guard !changingMixes else { return }
        // A main mix that plays what plays in no mix of its own, whatever changed (a mix removed).
        ensureMainMix()
        if router.setCapturedApps(InputMixStorage.captures(engineMixes)) {
            scheduleRestart(reason: "applications of the input mixes")
        }
        router.setMixes(inputMixes)
        // Only a change of the sources (whose chains run) rebuilds the chains, not every
        // volume step.
        let sources = mixSources
        // The mixes' chains are addressed by the mixes' order.
        let mixIDs = inputMixes.map(\.id)
        if sources != pushedSources || mixIDs != pushedMixIDs {
            pushedSources = sources
            pushedMixIDs = mixIDs
            pushAutoGain()
            if !capturingStates { pushEffects() }
        }
        scheduleMixesSave()
    }

    /// Per mix source (by chain key): its input gain in dB, before its effect chain.
    var sourceInputGains: [String: Double] = [:] {
        didSet {
            router.setSourceInputGains(sourceInputGains.mapValues { Float(pow(10, $0 / 20)) })
            defaults.set(sourceInputGains, forKey: "sourceInputGains")
        }
    }
    static let sourceInputGainRange: ClosedRange<Double> = -24...24

    func sourceInputGain(_ chainKey: String) -> Double { sourceInputGains[chainKey] ?? 0 }

    func setSourceInputGain(_ db: Double, for chainKey: String) {
        let db = min(max(db, Self.sourceInputGainRange.lowerBound), Self.sourceInputGainRange.upperBound)
        sourceInputGains[chainKey] = abs(db) < 0.05 ? nil : db
    }

    /// The saved input gains, to the engine (at launch).
    func loadSourceInputGains() {
        sourceInputGains = (defaults.dictionary(forKey: "sourceInputGains") as? [String: Double]) ?? [:]
    }

    /// The mixes' order (their chains' indices), as last handed to the engine.
    @ObservationIgnored var pushedMixIDs: [UUID] = []

    /// Per mix source (application, input): its effect chain, the same in every mix it is in
    /// (it runs once). Kept for sources no mix takes right now, too.
    var sourceChains: [SourceChain] = [] {
        didSet {
            pushAutoGain()
            if !capturingStates { effectsChanged() }
            scheduleMixesSave()
        }
    }

    /// The sources of all mixes with their chains, each chain once (the engine's order; their
    /// chains are `sourceChain(index)`).
    var mixSources: [InputMixStorage.Source] { InputMixStorage.sources(engineMixes) }

    @ObservationIgnored var pendingMixesSave: DispatchWorkItem?

    /// (A method: assigned in `init` itself, `didSet` wouldn't run.)
    func loadMixes() {
        let setup = InputMixStorage.decode(defaults.data(forKey: Keys.inputMixes))
        sourceChains = setup.chains
        loadSourceInputGains()
        // Names saved with spaces at their ends (before they were trimmed) without them.
        inputMixes = setup.mixes.map { mix in
            var mix = mix
            mix.name = mix.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return mix
        }
        mixesLoaded = true
        ensureMainMix()
    }

    func scheduleMixesSave() {
        pendingMixesSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveMixesNow() }
        }
        pendingMixesSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func saveMixesNow() {
        guard let pending = pendingMixesSave else { return }
        pending.cancel()
        pendingMixesSave = nil
        let setup = InputMixSetup(mixes: inputMixes, chains: sourceChains)
        if let data = InputMixStorage.encode(setup) {
            defaults.set(data, forKey: Keys.inputMixes)
        }
    }

    /// True while Audio Units' states are copied into their slots.
    @ObservationIgnored var capturingStates = false
    @ObservationIgnored var pendingEffectsSave: DispatchWorkItem?

    /// Saves the chains a moment later, once for a run of changes (a gain slider being dragged,
    /// several states captured): with Audio Units' states the data can be large.
    func scheduleEffectsSave() {
        pendingEffectsSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveEffectsNow() }
        }
        pendingEffectsSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes the chains now (before they are read back, the device changes, or the app quits).
    func saveEffectsNow() {
        guard let pending = pendingEffectsSave else { return }
        pending.cancel()
        pendingEffectsSave = nil
        guard !selectedUID.isEmpty, selectedDevice != nil, let data = EffectStorage.encode(pairEffects) else { return }
        var all = defaults.dictionary(forKey: Keys.effects) as? [String: Data] ?? [:]
        all[selectedUID] = data
        defaults.set(all, forKey: Keys.effects)
    }

    /// Whether the keyboard volume keys control MasterChain instead of the system volume.
    var volumeKeysEnabled: Bool = Stored.bool(Keys.volumeKeys) {
        didSet {
            defaults.set(volumeKeysEnabled, forKey: Keys.volumeKeys)
            updateMediaKeyTap(prompt: volumeKeysEnabled)
        }
    }

    /// `true` while the volume keys are enabled but the Accessibility permission is missing.
    var needsAccessibilityPermission = false

    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
            }
        }
    }

    let router = StereoRouter()
    let hud = VolumeHUD()
    @ObservationIgnored var mediaKeyTap: MediaKeyTap?
    @ObservationIgnored var permissionTimer: Timer?
    @ObservationIgnored lazy var effectsWindow = EffectsWindowController(model: self)
    /// Live effect instances by slot ID, reused across changes so filters keep their state.
    var effectNodes: [UUID: EffectNode] = [:]
    /// Load errors of JSFX slots (slot ID → message). Such slots pass the audio through.
    var jsfxErrors: [UUID: String] = [:]
    /// Whether input/output gain knobs and meters are shown for each effect.
    var showGainStaging: Bool = Stored.bool(Keys.showGainStaging) {
        didSet { defaults.set(showGainStaging, forKey: Keys.showGainStaging) }
    }

    /// Folders searched for JSFX plugins (default: REAPER's Effects folder).
    var jsfxFolders: [String] {
        didSet {
            defaults.set(jsfxFolders, forKey: Keys.jsfxFolders)
            rescanJSFX()
        }
    }
    /// Browser filter: hide plugins that don't process audio (MIDI tools, synths, generators).
    /// Without graphics support: hide plugins that can only be operated through their graphics.
    var hideGraphicsOnlyJSFX: Bool = Stored.bool(Keys.hideGraphicsOnlyJSFX, true) {
        didSet { defaults.set(hideGraphicsOnlyJSFX, forKey: Keys.hideGraphicsOnlyJSFX) }
    }
    var hideNonAudioJSFX: Bool = Stored.bool(Keys.hideNonAudioJSFX, true) {
        didSet { defaults.set(hideNonAudioJSFX, forKey: Keys.hideNonAudioJSFX) }
    }
    /// Plugins found in `jsfxFolders`.
    var jsfxCatalog: [JSFXPluginEntry] = []
    var isScanningJSFX = false
    var scanGeneration = 0

    /// Open graphics windows of JSFX plugins, by slot ID.
    /// Effects' own windows (plugin graphics or EQ), by slot ID.
    var jsfxGraphicsWindows: [UUID: any EffectWindow] = [:]
    /// Whether the menu shows the plugins' graphics under each pair.
    /// How the menu shows each pair's effects: compact summary, list of all effects, or one effect.
    var menuEffectsMode: MenuEffectsMode {
        didSet { defaults.set(menuEffectsMode.rawValue, forKey: Keys.menuEffectsMode) }
    }
    /// Whether saved chains include the open plugin windows (position, size, placement)…
    var saveWindowsWithChains: Bool = Stored.bool(Keys.saveWindowsWithChains, true) {
        didSet { defaults.set(saveWindowsWithChains, forKey: Keys.saveWindowsWithChains) }
    }
    /// … and whether loading a chain reopens them.
    var restoreWindowsWithChains: Bool = Stored.bool(Keys.restoreWindowsWithChains, true) {
        didSet { defaults.set(restoreWindowsWithChains, forKey: Keys.restoreWindowsWithChains) }
    }
    /// Whether saved chains include the chain's rack window (position, size, placement) and the
    /// effects' sizes in the rack, and whether loading a chain restores them. Separate from the
    /// FX window options.
    var rackWindowsWithChains: Bool = Stored.bool(Keys.rackWindowsWithChains, true) {
        didSet { defaults.set(rackWindowsWithChains, forKey: Keys.rackWindowsWithChains) }
    }
    /// Name of the saved chain each pair was last loaded from or saved as, with the effects it
    /// had then (to show "modified"). Per device UID and pair. Saved.
    var loadedChains: [String: [String: LoadedChain]] = [:] {
        didSet {
            if let data = try? JSONEncoder().encode(loadedChains) { defaults.set(data, forKey: Keys.loadedChains) }
        }
    }

    struct LoadedChain: Codable, Equatable {
        var name: String
        var slotIDs: [UUID]
    }

    func rememberLoadedChain(_ name: String, for pair: Int) {
        loadedChains[selectedUID, default: [:]][String(pair)] = LoadedChain(name: name, slotIDs: chain(for: pair).map(\.id))
    }

    /// What the menu shows for a pair: the name of its loaded chain (with ✱ once effects were
    /// added, removed or reordered), or a summary of its effects.
    func chainTitle(for pair: Int) -> String {
        let current = chain(for: pair)
        guard !current.isEmpty, let loaded = loadedChains[selectedUID]?[String(pair)] else { return chainSummary(for: pair) }
        return loaded.slotIDs == current.map(\.id) ? loaded.name : loaded.name + " ✱"
    }

    /// Translucent ("glass") backgrounds for MasterChain's windows. Stored under
    /// `WindowGlass.defaultsKey`; open windows follow at once (they re-tint on model changes).
    var glassWindows: Bool = Stored.bool(WindowGlass.defaultsKey) {
        didSet { defaults.set(glassWindows, forKey: WindowGlass.defaultsKey) }
    }
    /// See `GraphicsLoad`.
    /// How often meters refresh (per second) – Settings → Windows.
    var meterFrameRate: Int = GraphicsLoad.meterRate {
        didSet { defaults.set(meterFrameRate, forKey: GraphicsLoad.meterRateKey) }
    }

    /// At most this many frames per second for plugin graphics.
    var graphicsFrameRate: Int = GraphicsLoad.graphicsRate {
        didSet { defaults.set(graphicsFrameRate, forKey: GraphicsLoad.graphicsRateKey) }
    }

    var reduceGraphics: Bool = Stored.bool(GraphicsLoad.defaultsKey) {
        didSet { defaults.set(reduceGraphics, forKey: GraphicsLoad.defaultsKey) }
    }
    /// Plugins whose window has its own "minimal title bar" choice (slot → on or off).
    var pluginMinimalTitleBars: [UUID: Bool] = Dictionary(uniqueKeysWithValues:
        ((UserDefaults.standard.dictionary(forKey: "pluginMinimalTitleBars") as? [String: Bool]) ?? [:])
            .compactMap { key, value in UUID(uuidString: key).map { ($0, value) } }) {
        didSet {
            defaults.set(Dictionary(uniqueKeysWithValues: pluginMinimalTitleBars.map { ($0.key.uuidString, $0.value) }),
                         forKey: "pluginMinimalTitleBars")
        }
    }

    /// Whether a plugin's window has a minimal title bar: its own choice, else the setting.
    func pluginMinimalTitleBar(_ slotID: UUID) -> Bool {
        pluginMinimalTitleBars[slotID] ?? minimalTitleBars
    }

    func setPluginMinimalTitleBar(_ on: Bool, for slotID: UUID) {
        // The same as the setting for all: no choice of its own.
        pluginMinimalTitleBars[slotID] = on == minimalTitleBars ? nil : on
    }

    /// See `PairWindowTint.minimalTitleBarsKey`; open windows follow on model changes.
    var minimalTitleBars: Bool = Stored.bool(PairWindowTint.minimalTitleBarsKey) {
        didSet {
            defaults.set(minimalTitleBars, forKey: PairWindowTint.minimalTitleBarsKey)
            // Switched for all: every plugin window follows (their own choices go).
            if minimalTitleBars != oldValue, !pluginMinimalTitleBars.isEmpty { pluginMinimalTitleBars = [:] }
        }
    }
    /// Whether effects are marked with the color of their output pair.
    var colorCodePairs: Bool = Stored.bool(Keys.colorCodePairs) {
        didSet { defaults.set(colorCodePairs, forKey: Keys.colorCodePairs) }
    }
    /// Chosen color per routing entity (an output pair: its index; a mix or the stereo mix:
    /// "mix:<ID>" → color); the others use their standard or automatic color.
    var pairColors: [String: String] = [:] {
        didSet { defaults.set(pairColors, forKey: Keys.pairColors) }
    }

    /// Colors not chosen are given automatically, as distinct as possible: hues spread evenly
    /// over all output pairs, mixes and the stereo mix (instead of the eight standard colors).
    var distinctColors: Bool = Stored.bool("distinctColors") {
        didSet { defaults.set(distinctColors, forKey: "distinctColors") }
    }

    /// Whose color a chain index stands for: an output pair (its index) or a mix ("mix:<ID>",
    /// the stereo mix included). Mix sources' chains have none of their own.
    func colorKey(_ pair: Int) -> String {
        mix(ofChain: pair).map { "mix:" + $0.id.uuidString } ?? String(pair)
    }

    /// All routing entities with a color, in order (pairs, mixes, the stereo mix): by chain index.
    var colorEntities: [Int] { Array(0..<pairCount) + mixChainIndices }

    /// An entity's color when none was chosen: the standard colors in turn, or (`distinctColors`)
    /// evenly spread hues – a second, darker round after twelve, so neighbours differ too.
    func automaticColor(_ pair: Int) -> Color {
        let entities = colorEntities
        let index = entities.firstIndex(of: pair) ?? pair
        guard distinctColors else { return PairColor.standard(for: index).color }
        let count = max(entities.count, 1)
        // Every other one half a step further on, so that neighbours aren't next to each other on
        // the color wheel.
        let ordered = index % 2 == 0 ? index / 2 : (count + 1) / 2 + index / 2
        let hue = Double(ordered) / Double(count)
        let dark = count > 12 && index % 3 == 2
        return Color(hue: hue, saturation: dark ? 0.85 : 0.7, brightness: dark ? 0.65 : 0.9)
    }

    /// The preset color of a pair, or `nil` if it has a custom or an automatic distinct one.
    func pairColorChoice(_ pair: Int) -> PairColor? {
        guard let saved = pairColors[colorKey(pair)] else {
            if distinctColors { return nil }
            return .standard(for: colorEntities.firstIndex(of: pair) ?? pair)
        }
        return PairColor(rawValue: saved)
    }

    /// The entity's color (preset, custom or automatic), whether or not color coding is on.
    func pairColorValue(_ pair: Int) -> Color {
        if let saved = pairColors[colorKey(pair)] {
            if let custom = PairColor.color(hex: saved) { return custom }
            if let preset = PairColor(rawValue: saved) { return preset.color }
        }
        return automaticColor(pair)
    }

    /// The pair's color, or `nil` if color coding is off.
    func pairColor(_ pair: Int) -> Color? {
        colorCodePairs ? pairColorValue(pair) : nil
    }

    func setPairColor(_ color: PairColor, for pair: Int) {
        pairColors[colorKey(pair)] = color.rawValue
    }

    /// Any color, e.g. from the color panel (saved as "#RRGGBB").
    func setCustomPairColor(_ color: NSColor, for pair: Int) {
        pairColors[colorKey(pair)] = PairColor.hex(color)
    }

    /// Opens the macOS color panel to pick any color for a pair; changes apply live.
    func chooseCustomPairColor(for pair: Int) {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(pairColorValue(pair))
        colorPanelTarget.onChange = { [weak self] color in self?.setCustomPairColor(color, for: pair) }
        panel.setTarget(colorPanelTarget)
        panel.setAction(#selector(ColorPanelTarget.colorChanged(_:)))
        panel.title = mix(ofChain: pair) != nil ? String(localized: "Color of \(pairLabel(pair))")
            : String(localized: "Color of the outputs \(pairLabel(pair))")
        NSApp.activate()
        panel.orderFront(nil)
    }
    let colorPanelTarget = ColorPanelTarget()

    func resetPairColors() {
        pairColors = [:]
    }


    /// Saved chain (file name) each pair loads at launch, per device UID and pair. Saved.
    var startupChains: [String: [String: String]] = [:] {
        didSet { defaults.set(startupChains, forKey: Keys.startupChains) }
    }

    /// Plugin windows that are open (or were open when the app quit), by slot. Saved.
    var openWindowStates: [UUID: ChainPreset.WindowState] = [:]
    /// Set while the app quits, so closing windows then isn't remembered as "closed".
    @ObservationIgnored var isTerminating = false
    /// Receives `masterchain://` commands (command-line tool, Shortcuts, …).
    @ObservationIgnored var urlCommands: URLCommandHandler?
    /// Undo and redo (⌘Z, ⇧⌘Z).
    @ObservationIgnored var undoHistory: UndoHistory?
    @ObservationIgnored var terminationObserver: NSObjectProtocol?

    /// The effect shown per pair in the menu's "one plugin" view.
    /// Saved per audio interface and pair, so it is still there after a restart.
    var menuSelectedSlots: [String: [String: String]] = [:] {
        didSet { defaults.set(menuSelectedSlots, forKey: Keys.menuSelectedSlots) }
    }
    /// Where the rack window sits (normal, always on top, on the desktop).
    /// Placement per rack window ("all" or "pair-N"), saved.
    var rackPlacements: [String: RackPlacement] = [:] {
        didSet { defaults.set(rackPlacements.mapValues(\.rawValue), forKey: Keys.rackPlacement) }
    }
    /// Open rack windows by key.
    #if !MINIMAL
    var rackWindows: [String: RackWindowController] = [:]

    /// The chains' single views (windows of their own, a column or a row each), by chain key.
    var singleViews: [String: OverviewColumn] = (UserDefaults.standard.data(forKey: "singleViews")
        .flatMap { try? JSONDecoder().decode([String: OverviewColumn].self, from: $0) }) ?? [:] {
        didSet {
            if let data = try? JSONEncoder().encode(singleViews) { defaults.set(data, forKey: "singleViews") }
        }
    }
    #endif

    /// Placement per JSFX plugin window (by slot), saved.
    var pluginWindowPlacements: [UUID: RackPlacement] = [:] {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: pluginWindowPlacements.map { ($0.key.uuidString, $0.value.rawValue) })
            defaults.set(raw, forKey: Keys.pluginWindowPlacement)
        }
    }
    /// Plugin windows (by slot) whose plugin follows the window size (instead of being zoomed), saved.
    var pluginWindowReflow: Set<UUID> = [] {
        didSet { defaults.set(pluginWindowReflow.map(\.uuidString), forKey: Keys.pluginWindowReflow) }
    }
    /// Plugin windows (by slot) that show gain staging strips next to the plugin, saved.
    var pluginWindowGainStaging: Set<UUID> = [] {
        didSet { defaults.set(pluginWindowGainStaging.map(\.uuidString), forKey: Keys.pluginWindowGainStaging) }
    }
    /// Whether plugin windows show the placement buttons in their title bar.
    var showPlacementInPluginWindows: Bool {
        didSet {
            defaults.set(showPlacementInPluginWindows, forKey: Keys.showPlacementInPluginWindows)
            for window in jsfxGraphicsWindows.values { window.setPlacementControlsVisible(showPlacementInPluginWindows) }
        }
    }

    #if JSFX_GRAPHICS
    /// One graphics renderer per JSFX slot, shared by all places showing its graphics.
    @ObservationIgnored var jsfxRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    /// Renderers of the embedded views in the mixer's slots (own canvas size, `gfx_ext_flags` 1).
    @ObservationIgnored var jsfxEmbeddedRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    #endif

    /// Last failed load per slot, so a broken file isn't recompiled on every change.
    var failedJSFX: [UUID: (path: String, sampleRate: Double)] = [:]

    #if AUDIO_UNITS
    /// Audio Units: units instantiated (asynchronously) and waiting for their node, loads in
    /// progress (slot → sample rate), and failed loads (not retried on every change).
    var loadedAUs: [UUID: (unit: AVAudioUnit, component: AUComponent, sampleRate: Double, state: Data?)] = [:]
    var loadingAUs: [UUID: Double] = [:]
    var failedAUs: [UUID: (component: AUComponent, sampleRate: Double)] = [:]
    /// Why an Audio Unit slot isn't running, by slot.
    var auErrors: [UUID: String] = [:]
    var auStateTimer: Timer?
    /// Each Audio Unit's interface, per slot (with the unit it belongs to): asked for once and
    /// then moved between the places that show it. Many plugins have only one interface – asking
    /// again moves it away from where it is shown, leaves that place empty, or even crashes them.
    @ObservationIgnored var auControllers: [UUID: (unit: ObjectIdentifier, controller: NSViewController)] = [:]
    /// Slots whose kept interface was handed to a place already (it is never handed out twice).
    @ObservationIgnored var auHandedOut = Set<UUID>()
    /// Which place shows a slot's interface ("window", "effects", "rack", "menu").
    var auInterfaceOwners: [UUID: String] = [:]
    /// Places waiting while a unit is asked for its interface (it's asked only once).
    @ObservationIgnored var auInterfaceRequests: [UUID: [(place: String, completion: (NSViewController?) -> Void)]] = [:]
    /// Units that gave no interface when asked.
    @ObservationIgnored var auWithoutInterface: Set<ObjectIdentifier> = []
    /// Units that gave an interface once: when one gives none on a later request (it may hand
    /// out only one, until the old one is gone), it is asked again a moment later.
    @ObservationIgnored var auHadInterface: Set<ObjectIdentifier> = []
    /// The interface last closed per slot (never shown again: iPlug2 plugins crash then). A unit
    /// that hands it out again counts as giving none.
    @ObservationIgnored var auClosedControllers: [UUID: WeakController] = [:]
    /// Slots whose unit is loaded anew because it gave no new interface (a fresh instance gives
    /// one), and those whose plugin window opens again with it.
    var auReloads: Set<UUID> = []
    var auReopenWindows: Set<UUID> = []
    /// Units loaded anew for an interface that haven't given it yet: not loaded anew again.
    @ObservationIgnored var auFreshUnits: Set<ObjectIdentifier> = []
    /// The last picture of each interface, for the previews (taken at most once a second: drawing
    /// a plugin's interface off-screen can be slow).
    @ObservationIgnored var auSnapshots: [UUID: (time: Date, image: NSImage)] = [:]
    #endif
    let defaults = UserDefaults.standard

    enum Keys {
        static let inputMixes = "inputMixes"
        static let auReadingStateAtQuit = "auReadingStateAtQuit"
        static let auCrashedAtQuit = "auCrashedAtQuit"
        static let device = "outputDeviceUID"
        static let routes = "routesByDevice"
        static let volumes = "pairVolumesByDevice"
        static let volumeKeys = "volumeKeysEnabled"
        static let eqProfiles = "eqProfiles"
        static let effects = "effectChainsByDevice"
        static let chainBypass = "chainBypassByDevice"
        static let chainAutoGain = "chainAutoGainByDevice"
        static let running = "wasRunning"
        static let capture = "captureDevice"
        static let jsfxFolders = "jsfxFolders"
        static let menuEffectsMode = "menuEffectsMode"
        static let menuSelectedSlots = "menuSelectedSlots"
        static let saveWindowsWithChains = "saveWindowsWithChains"
        static let openPluginWindows = "openPluginWindows"
        static let startupChains = "startupChains"
        static let colorCodePairs = "colorCodePairs"
        static let loadedChains = "loadedChains"
        static let startupStates = "startupStatesByDevice"
        static let currentStates = "currentStatesByDevice"
        static let sceneFingerprints = "sceneFingerprintsByDevice"
        static let pairColors = "pairColors"
        static let restoreWindowsWithChains = "restoreWindowsWithChains"
        static let rackWindowsWithChains = "rackWindowsWithChains"
        static let rackPlacement = "rackPlacements"
        static let rackOpen = "openRacks"
        static let pluginWindowPlacement = "pluginWindowPlacements"
        static let showPlacementInPluginWindows = "showPlacementInPluginWindows"
        static let pluginWindowGainStaging = "pluginWindowGainStaging"
        static let pluginWindowReflow = "pluginWindowReflow"
        static let showGainStaging = "showGainStaging"
        static let hideNonAudioJSFX = "hideNonAudioJSFX"
        static let hideGraphicsOnlyJSFX = "hideGraphicsOnlyJSFX"
    }

    init() {
        MiddleButtonScrolling.start()
        let defaults = UserDefaults.standard
        eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))
        jsfxFolders = defaults.stringArray(forKey: Keys.jsfxFolders) ?? [JSFXScanner.reaperEffectsFolder()]
        // The last chosen view; the list by default.
        menuEffectsMode = MenuEffectsMode(rawValue: defaults.string(forKey: Keys.menuEffectsMode) ?? "") ?? .list
        showPlacementInPluginWindows = true // always shown (the option was removed)
        openWindowStates = Self.loadOpenWindowStates(defaults)
        startupChains = defaults.dictionary(forKey: Keys.startupChains) as? [String: [String: String]] ?? [:]
        if let data = defaults.data(forKey: Keys.loadedChains),
           let saved = try? JSONDecoder().decode([String: [String: LoadedChain]].self, from: data) {
            loadedChains = saved
        }
        pairColors = defaults.dictionary(forKey: Keys.pairColors) as? [String: String] ?? [:]
        menuSelectedSlots = defaults.dictionary(forKey: Keys.menuSelectedSlots) as? [String: [String: String]] ?? [:]
        pluginWindowGainStaging = Set((defaults.stringArray(forKey: Keys.pluginWindowGainStaging) ?? []).compactMap(UUID.init(uuidString:)))
        pluginWindowReflow = Set((defaults.stringArray(forKey: Keys.pluginWindowReflow) ?? []).compactMap(UUID.init(uuidString:)))
        if let saved = defaults.dictionary(forKey: Keys.rackPlacement) as? [String: String] {
            rackPlacements = saved.compactMapValues(RackPlacement.init(rawValue:))
        }
        if let saved = defaults.dictionary(forKey: Keys.pluginWindowPlacement) as? [String: String] {
            pluginWindowPlacements = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
                guard let id = UUID(uuidString: key), let placement = RackPlacement(rawValue: value) else { return nil }
                return (id, placement)
            })
        }

        refreshDevices()
        // MasterChain plays on outputs of its own (the combination's channels).
        setUpOwnOutputs()
        #if AUDIO_UNITS
        // Audio Units of the extra folders, before the chains load them.
        registerExtraAudioUnits()
        #endif
        loadRoutes()
        loadVolumes()
        loadEffects()
        loadMixes()
        startAppRules()
        router.onSampleRateChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.pushEffects() }
        }
        router.onRestartNeeded = { [weak self] reason in
            MainActor.assumeIsolated { self?.scheduleRestart(reason: reason) }
        }
        observeDeviceList()
        // Plugins whose latency changes later (a lookahead setting): the dry signal follows.
        latencyTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followLatencies() }
        }
        updateMediaKeyTap(prompt: false)
        rescanJSFX()

        if self.defaults.bool(forKey: Keys.running) {
            start()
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
        auStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureAudioUnitStates(onlyChanged: true) }
        }
        #endif
        urlCommands = URLCommandHandler(model: self)
        updateOverviewHotKey()
        // JSFX plugins' own data (ReEQ's bands …) copied into their slots now and then.
        jsfxStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureJSFXStates() }
        }
        reopenObserver = NotificationCenter.default.addObserver(forName: AppDelegate.reopened, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showOverview() }
        }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isTerminating = true
                // Plugins aren't processing audio while their state is read.
                self?.router.stop()
                self?.captureJSFXStates()
                // What plays to the MasterChain devices goes on where the stereo mix took it from.
                if let self {
                    let captured = self.capturesAllDevices ? CA.defaultOutputDeviceUID() : (self.captureDevice?.uid ?? CA.defaultOutputDeviceUID())
                    if let captured { MasterChainDevices.handOver(to: captured) }
                }
                self?.captureAudioUnitStates(quitting: true)
                self?.saveEffectsNow()
                self?.saveMixesNow()
                self?.eqSaveWork?.perform()
            }
        }
        // FX windows that were open when the app quit, at their places – after the chains are
        // loaded and audio has started (plugins are then running at the device's sample rate).
        // Pairs set to start with a saved chain get it now (with its FX windows); the others
        // keep their last state and reopen their FX windows.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                // A state set for launch sets up everything; otherwise the pairs' launch chains.
                if self?.applyStartupScene() != true { self?.applyStartupChains() }
                self?.reopenPluginWindows()
            }
        }
        let openRacks = self.defaults.stringArray(forKey: Keys.rackOpen) ?? []
        if !openRacks.isEmpty {
            // After the device and chains are set up, so the racks show the plugins' graphics.
            // Without taking focus from the app you're using.
            DispatchQueue.main.async { [weak self] in
                for key in openRacks { self?.showRack(key: key, activate: false) }
            }
        }
        // Undo from the setup as it is once launched (the launch's own changes are no steps).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.undoHistory = UndoHistory(model: self)
            }
        }
    }

    var selectedDevice: OutputDevice? { devices.first { $0.uid == selectedUID } }

    func source(for channel: Int) -> ChannelSource {
        channel < routes.count ? routes[channel] : .off
    }

    func setSource(_ source: ChannelSource, for channel: Int) {
        ensureRoutes()
        guard channel < routes.count else { return }
        routes[channel] = source
        if source.inputIndex != nil { checkInputAccess() }
    }

    /// Names of the selected device's input channels (routes can play one of them, mono).
    var inputNames: [String] { selectedDevice?.inputNames ?? [] }

    /// Routes and input mixes that take an input need the microphone permission: asks for it
    /// (then sets up the audio again, so the inputs come through), or says how to allow it.
    func checkInputAccess() {
        let mixesUseInputs = mixSources.contains { source in
            switch source.kind {
            case .input, .inputPair: return true
            case .app, .device, .others: return false
            }
        }
        guard routes.contains(where: { $0.inputIndex != nil }) || mixesUseInputs, !InputAccess.isGranted else { return }
        if InputAccess.isDenied {
            errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
            return
        }
        InputAccess.request { [weak self] granted in
            guard let self else { return }
            if granted {
                if self.isRunning { self.start() }
            } else {
                self.errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
            }
        }
    }

    /// Makes sure there is a routing and a volume entry for every output of the device.
    func ensureRoutes() {
        if routes.count != channelCount { loadRoutes() }
        if pairVolumes.count != pairCount { loadVolumes() }
        if pairEffects.count != pairCount { loadEffects() }
    }

    // MARK: Input mixes

    /// The mix sources' chains are addressed like pairs, from here on (the engine's index).
    static let sourceChainBase = EffectEngine.sourceChainBase

    // MARK: Mixes' chains

    /// The input mixes' chains are addressed like pairs, from here on (index = the mix's place
    /// in `inputMixes`).
    static let mixChainBase = EffectEngine.mixChainBase

    /// The mix new applications go to (without a rule of their own); nil: the stereo mix, which
    /// takes whatever plays in no mix. Another mix gets each application that starts playing
    /// (as the stereo mix would take it) as a source of its own.
    var defaultMixID: UUID? = UserDefaults.standard.string(forKey: "defaultMixID").flatMap(UUID.init) {
        didSet {
            defaults.set(defaultMixID?.uuidString, forKey: "defaultMixID")
            // What plays in no mix of its own goes along.
            ensureMainMix()
        }
    }

    /// The loudness (LUFS, EBU R 128) of mixes and outputs in the mixer, below their faders.
    var mixerShowsLoudness: Bool = Stored.bool("mixerShowsLoudness", true) {
        didSet { defaults.set(mixerShowsLoudness, forKey: "mixerShowsLoudness") }
    }

    /// The mix for new applications docked on the mixer's left (else among the other mixes).
    var mixerDocksDefaultMix: Bool = Stored.bool("mixerDocksDefaultMix", true) {
        didSet { defaults.set(mixerDocksDefaultMix, forKey: "mixerDocksDefaultMix") }
    }

    // MARK: The main mix

    /// Whether the mixes are loaded (the main mix is set up from then on).
    var mixesLoaded = false
    var ensuringMainMix = false

    /// When a MasterChain device's capture last had a level (see `isIdleDevice`).
    @ObservationIgnored var deviceLastHeard: [String: Date] = [:]

    /// The processes that play, read at most once a second (for all strips together).
    @ObservationIgnored var processesRead: (time: Date, processes: [CA.AudioProcessInfo]) = (.distantPast, [])

    /// What is dragged in the mixer: a mix's source, or an application.
    enum MixerDrag {
        case source(mix: UUID, source: UUID)
        case app(bundleID: String, name: String)

        var text: String {
            switch self {
            case .source(let mix, let source): return "masterchain-source:\(mix.uuidString):\(source.uuidString)"
            case .app(let bundleID, let name): return "masterchain-app:\(bundleID):\(name)"
            }
        }

        init?(_ text: String) {
            let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            switch parts[0] {
            case "masterchain-source":
                guard let mix = UUID(uuidString: parts[1]), let source = UUID(uuidString: parts[2]) else { return nil }
                self = .source(mix: mix, source: source)
            case "masterchain-app":
                self = .app(bundleID: parts[1], name: parts[2])
            default:
                return nil
            }
        }
    }

    /// Meter levels of the input mixes as shown: peaks falling by 20 dB/s.
    @ObservationIgnored var mixMeterLevels: [String: (left: Float, right: Float, time: Date)] = [:]

    /// Mix sources' last peaks (shared by the meters of all mixes they are in).
    @ObservationIgnored var sourcePeaks: [String: (left: Float, right: Float, time: Date)] = [:]

    /// Peaks as meters show them: falling by 20 dB/s. (Each meter is read by one view.)
    /// The output channels' peaks, taken once for all strips (the engine resets them when read).
    @ObservationIgnored var channelPeaks: (peaks: [Float], time: Date) = ([], .distantPast)

    /// Output strips in the mixer (each output pair: its chain, volume, mute, meters).
    var mixerShowsOutputs: Bool = Stored.bool("mixerShowsOutputs") {
        didSet { defaults.set(mixerShowsOutputs, forKey: "mixerShowsOutputs") }
    }

    static let mixDragPrefix = "masterchain-mix:"

    static let diagnosisMix = UUID()

    /// Widths of the mixer's strips the user changed (by key: "source-<id>", "mix-<id>",
    /// "stereo"), kept across launches.
    var mixerStripWidths: [String: Double] =
        UserDefaults.standard.dictionary(forKey: "mixerStripWidths") as? [String: Double] ?? [:] {
        didSet { defaults.set(mixerStripWidths, forKey: "mixerStripWidths") }
    }

    static let stripWidthRange: ClosedRange<CGFloat> = 80...420

    /// The faders' share of the mixer panel's height (with pan, mute/solo and the value), the
    /// same for all strips; changed with the handle above the faders.
    var mixerFaderShare: Double = UserDefaults.standard.object(forKey: "mixerFaderShare") as? Double
        ?? RouterModel.defaultMixerFaderShare {
        didSet { defaults.set(mixerFaderShare, forKey: "mixerFaderShare") }
    }
    /// While the handle is dragged (saved when it ends).
    var mixerFaderDragShare: Double? = nil

    static let defaultMixerFaderShare = 0.6
    static let mixerFaderShareRange: ClosedRange<Double> = 0.25...0.85
    /// The height handle, pan, mute/solo and the value above and below the fader itself.
    static let faderControlsHeight: CGFloat = 68

    /// Plugin views hidden in the mixer, per effect and strip ("<source or mix id>/<slot id>").
    var mixerHiddenViews: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "mixerHiddenViews") ?? []) {
        didSet { defaults.set(mixerHiddenViews.sorted(), forKey: "mixerHiddenViews") }
    }

    /// The latency (frames) each effect's dry signal was last given.
    var appliedLatencies: [UUID: Int] = [:]
    @ObservationIgnored var latencyTimer: Timer?

    let mixerWindow = InputMixerWindow()
    /// What the mixer window shows (mixer, matrix, graph, rules).
    var mixerTab: MixerTab = MixerTab(rawValue: Stored.string("mixerTab")) ?? .mixer {
        didSet { defaults.set(mixerTab.rawValue, forKey: "mixerTab") }
    }

    // MARK: Rules for applications (see AppRules.swift)

    /// What MasterChain does with applications on its own (leave out, into a mix with a chain).
    var appRules: [AppRule] = RouterModel.loadAppRules() {
        didSet { appRulesChanged() }
    }
    /// Launches (bundle ID # process ID) a rule already acted on.
    @ObservationIgnored var appliedRuleLaunches: Set<String> = []
    @ObservationIgnored var appRulesTimer: Timer?

    /// The overview's columns of docked plugins (see OverviewWindow.swift).
    var overviewColumns: [OverviewColumn] = RouterModel.loadOverviewColumns() {
        didSet { saveOverviewColumns() }
    }

    let overviewWindow = OverviewWindow()
    @ObservationIgnored var overviewHotKey: GlobalHotKey?
    /// MasterChain opened again while it runs: the overview.
    @ObservationIgnored var reopenObserver: NSObjectProtocol?

    /// The shortcut that shows and hides the overview overlay, in every application (⇧⌘M unless
    /// chosen in Settings → General).
    var overviewShortcut: KeyShortcut = KeyShortcut.load(key: "overviewShortcut") ?? .overviewDefault {
        didSet {
            overviewShortcut.save(key: "overviewShortcut")
            updateOverviewHotKey()
        }
    }

    var overviewHotKeyEnabled: Bool = Stored.bool("overviewHotKey", true) {
        didSet {
            defaults.set(overviewHotKeyEnabled, forKey: "overviewHotKey")
            updateOverviewHotKey()
        }
    }

    let settingsWindow = SettingsWindow()



    /// Whether scenes include the window layout (open FX, EQ and rack windows with positions)
    /// and the display settings – when saving and when loading.
    var sceneIncludesWindows: Bool = Stored.bool("sceneIncludesWindows", true) {
        didSet { defaults.set(sceneIncludesWindows, forKey: "sceneIncludesWindows") }
    }
    var sceneIncludesDisplay: Bool = Stored.bool("sceneIncludesDisplay", true) {
        didSet { defaults.set(sceneIncludesDisplay, forKey: "sceneIncludesDisplay") }
    }

    /// Bumped when files or saved settings that views list change (scenes, presets): what reads
    /// them reads this too, so it follows.
    var fileRevision = 0

    /// Audio Unit windows to reopen once their units are loaded (see `reopenPluginWindows`).
    var pendingAUWindows: [UUID: ChainPreset.WindowState] = [:]

    #if JSFX

    #endif

    /// The graphics renderer of a JSFX slot (shared by its window, editor, menu and rack),
    /// or `nil` if the slot has no loaded plugin with graphics.
    #if JSFX_GRAPHICS
    #endif

    /// Per place and effect ("place|slot ID"): its interface, its controls or both (one below the
    /// other), as chosen in the rack's zoom menu; missing: the interface when it is here (or first
    /// comes here), else the controls.
    var rackInterfaceModes: [String: String] =
        (UserDefaults.standard.dictionary(forKey: "rackInterfaceModes") as? [String: String]) ?? [:] {
        didSet { defaults.set(rackInterfaceModes, forKey: "rackInterfaceModes") }
    }

    /// How each Audio Unit's interface is scaled (missing: automatically), by slot ID.
    var auScalings: [String: String] = (UserDefaults.standard.dictionary(forKey: "auInterfaceScaling") as? [String: String]) ?? [:] {
        didSet { defaults.set(auScalings, forKey: "auInterfaceScaling") }
    }

    /// Audio Units whose interface comes from a process of their own (seen when it was shown).
    var remoteAudioUnits: Set<UUID> = []

    /// The note for such a plugin, where its interface is shown.
    static let remoteAudioUnitNote = String(localized: "This plugin runs in a process of its own (macOS does that for some plugins, e.g. Intel ones under Rosetta). It checks where the mouse is itself, so it is shown at its own size – scaled, its buttons would miss.")

    @ObservationIgnored var jsfxStateTimer: Timer?

    /// Returns a running node for a JSFX slot: the existing one if file and sample rate still
    /// match, otherwise a freshly loaded one. Records load errors.
    #if JSFX
    #endif

    #if AUDIO_UNITS
    // MARK: Audio Units

    /// ~/Library/Audio/Plug-Ins/Components, where AUv2 plugins are installed for this user.
    /// More folders with Audio Units (AUv2 `.component` bundles), besides the ones macOS knows:
    /// registered for MasterChain while it runs (see `AUFolders`).
    var auFolders: [String] = UserDefaults.standard.stringArray(forKey: "auFolders") ?? [] {
        didSet {
            defaults.set(auFolders, forKey: "auFolders")
            extraAudioUnits = AUFolders.register(auFolders)
        }
    }
    /// The Audio Units found in `auFolders`.
    var extraAudioUnits: [AUComponent] = []

    /// The interface of a slot's Audio Unit for the effects window: the kept one, or a new one
    /// requested from the unit (`nil` if it has none).
    /// `place` tells apart the places showing it at the same time (effects window, rack): a
    /// view can only be in one place, so each gets an interface of its own.
    /// Changes when an interface moved from one place to another (the places then refresh).
    var auInterfaceRevision = 0
    /// Natural size of each Audio Unit's interface (for the rack's zoom and width).
    var auInterfaceSizes: [UUID: CGSize] = [:]
    #endif

    /// Builds the live effect nodes for every pair and hands them to the audio thread.
    /// The chains' structure as last handed to the engine (which effects, in which order, on or
    /// off): while it stays, a change only of values goes to the running effects directly.
    @ObservationIgnored var pushedStructure: [String] = []

    @ObservationIgnored var eqSaveWork: DispatchWorkItem?

    /// A sample rate change sets audio up anew (default, the safer way) instead of being followed
    /// live.
    /// Real-time mode: a small audio buffer (low latency) and fewer screen updates (meters, plugin
    /// graphics) – audio first.
    var realtimeMode: Bool = Stored.bool(GraphicsLoad.realtimeKey) {
        didSet {
            defaults.set(realtimeMode, forKey: GraphicsLoad.realtimeKey)
            if isRunning { scheduleRestart(reason: "real-time mode") }
        }
    }

    /// The real-time mode's buffer (frames).
    var realtimeBufferFrames: Int = {
        let saved = UserDefaults.standard.integer(forKey: "realtimeBufferFrames")
        return saved > 0 ? saved : 128
    }() {
        didSet {
            defaults.set(realtimeBufferFrames, forKey: "realtimeBufferFrames")
            if isRunning, realtimeMode { scheduleRestart(reason: "real-time buffer") }
        }
    }

    var sampleRateRestarts: Bool = Stored.bool("sampleRateRestarts", true) {
        didSet { defaults.set(sampleRateRestarts, forKey: "sampleRateRestarts") }
    }

    /// Whether the volume keys also change outputs nothing is routed to (default: no).
    var volumeKeysChangeIdleOutputs: Bool = Stored.bool("volumeKeysChangeIdleOutputs") {
        didSet { defaults.set(volumeKeysChangeIdleOutputs, forKey: "volumeKeysChangeIdleOutputs") }
    }

    /// A restart asked for by the router or at login, a moment later (changes often come in a
    /// row), and only while running.
    @ObservationIgnored var pendingRestart: DispatchWorkItem?
    /// Restarts because of overloads, to give up when they don't help (a Mac that's simply busy).
    @ObservationIgnored var overloadRestarts: [Date] = []

    /// The system output is an aggregate device (e.g. interface + BlackHole): the tap then
    /// gets only silence while the apps are muted, so the menu shows a warning.
    /// (MasterChain's own output may be an aggregate device.)
    var systemOutputIsAggregate = false
    /// The device to use as system output instead: the aggregate's first sub-device that isn't
    /// a virtual one like BlackHole (usually the audio interface), with its name.
    var suggestedSystemOutput: (uid: String, name: String)? = nil

    /// The combination's interfaces there when audio was set up last.
    var combinationPresentAtStart: [String] = []

    /// Settings → Audio: the combination as being edited (applied in one go with "Apply" or when
    /// the settings close – audio isn't set up anew at every step).
    var editedInterfaceCombination: InterfaceCombination? = nil
}

#if AUDIO_UNITS
/// A weak reference to an interface (to recognize it, without keeping it alive).
final class WeakController {
    weak var value: NSViewController?
    init(_ value: NSViewController) { self.value = value }
}
#endif

/// What a rack shows of an effect with an interface of its own.
enum RackInterfaceMode: String, CaseIterable {
    case interface, controls, both

    var title: String {
        switch self {
        case .interface: return String(localized: "Interface")
        case .controls: return String(localized: "Controls")
        case .both: return String(localized: "Interface and controls")
        }
    }

    var showsInterface: Bool { self != .controls }
}

/// How a plugin's interface is scaled to its place.
enum AUScaling: String, CaseIterable, Identifiable {
    /// The standard way; a plugin in a process of its own at its own size.
    case automatic
    /// AppKit scales the view (drawing and mouse) – works for most plugins.
    case standard
    /// The picture is scaled, the mouse handed on in the plugin's own coordinates – for plugins
    /// that draw at their own size whatever AppKit says (JUCE's, e.g. Luftikus).
    case layer
    /// Not scaled: its own size, cut at the edges.
    case ownSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .standard: return String(localized: "Standard")
        case .layer: return String(localized: "As a picture (JUCE plugins)")
        case .ownSize: return String(localized: "Own size (not scaled)")
        }
    }
}

/// Settings kept in the user defaults: their saved value, else the default.
enum Stored {
    static func bool(_ key: String, _ fallback: Bool = false) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }

    static func string(_ key: String, _ fallback: String = "") -> String {
        UserDefaults.standard.string(forKey: key) ?? fallback
    }
}
