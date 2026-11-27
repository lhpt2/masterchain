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
final class RouterModel {
    // The observed state, by subject (the properties below hand it on): kept out of this class,
    // so looking up its members doesn't expand the observation macros of all of them.
    /// The interface, routing, volumes, colors and audio settings.
    let audioState = AudioState()
    /// The effect chains, plugins and their states.
    let effectState = EffectState()
    /// The input mixes, their sources and the mixer window.
    let mixerState = MixerState()
    /// How things are shown: windows, overview, racks, display settings.
    let viewState = ViewState()

    var devices: [OutputDevice] {
        get { audioState.devices }
        set { audioState.devices = newValue }
    }
    var isRunning: Bool {
        get { audioState.isRunning }
        set { audioState.isRunning = newValue }
    }
    var errorMessage: String? {
        get { audioState.errorMessage }
        set { audioState.errorMessage = newValue }
    }

    var selectedUID: String {
        get { audioState.selectedUID }
        set {
            saveEffectsNow()
            audioState.selectedUID = newValue
            defaults.set(audioState.selectedUID, forKey: Keys.device)
            loadRoutes()
            loadVolumes()
            loadEffects()
            if isRunning { start() }
        }
    }

    /// Whose output MasterChain captures as the stereo mix: empty for the system output (it
    /// follows System Settings → Sound), or a device's UID – e.g. BlackHole, so only the apps
    /// playing there go through MasterChain. A device that isn't there: the system output.
    var captureUID: String {
        get { audioState.captureUID }
        set {
            let oldValue = audioState.captureUID
            audioState.captureUID = newValue
            guard audioState.captureUID != oldValue else { return }
            defaults.set(audioState.captureUID, forKey: Keys.capture)
            if isRunning { start() }
        }
    }

    /// What the running audio captures (`nil`: the system output), to notice when a chosen
    /// device comes or goes.
    var capturing: String? {
        get { audioState.capturing }
        set { audioState.capturing = newValue }
    }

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
    var routes: [ChannelSource] {
        get { audioState.routes }
        set {
            audioState.routes = newValue
            router.setRoutes(audioState.routes)
            // Only save while the device is present – otherwise an empty routing would
            // overwrite the saved one (e.g. interface not yet connected at launch).
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.routes) as? [String: [Int]] ?? [:]
            all[selectedUID] = RoutingStorage.encode(audioState.routes)
            defaults.set(all, forKey: Keys.routes)
        }
    }


    /// Volume per output pair of the selected device (index 0 = 1/2). Saved per device.
    var pairVolumes: [PairVolume] {
        get { audioState.pairVolumes }
        set {
            audioState.pairVolumes = newValue
            router.setChannelGains(Volume.channelGains(audioState.pairVolumes, channelCount: channelCount))
            guard !selectedUID.isEmpty, selectedDevice != nil, let data = Volume.encode(audioState.pairVolumes) else { return }
            var all = defaults.dictionary(forKey: Keys.volumes) as? [String: Data] ?? [:]
            all[selectedUID] = data
            defaults.set(all, forKey: Keys.volumes)
        }
    }

    /// The settings of every EQ in all chains (of all devices), each stored under its slot's ID.
    /// (Called profiles for historical reasons: EQs used to share named profiles.)
    var eqProfiles: [EQProfile] {
        get { effectState.eqProfiles }
        set {
            effectState.eqProfiles = newValue
            scheduleEQSave()
            effectsChanged()
        }
    }

    /// Whole chain bypassed per output pair (the effects keep their own on/off state). Saved per device.
    var chainBypassed: [Bool] {
        get { effectState.chainBypassed }
        set {
            effectState.chainBypassed = newValue
            pushEffects()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainBypass) as? [String: [Bool]] ?? [:]
            all[selectedUID] = effectState.chainBypassed
            defaults.set(all, forKey: Keys.chainBypass)
        }
    }

    /// Automatic gain compensation for the whole chain, per output pair. Saved per device.
    var chainAutoGain: [Bool] {
        get { effectState.chainAutoGain }
        set {
            effectState.chainAutoGain = newValue
            pushAutoGain()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainAutoGain) as? [String: [Bool]] ?? [:]
            all[selectedUID] = effectState.chainAutoGain
            defaults.set(all, forKey: Keys.chainAutoGain)
        }
    }

    /// Effect chain per output pair of the selected device (index 0 = 1/2). Saved per device.
    var pairEffects: [[EffectSlot]] {
        get { effectState.pairEffects }
        set {
            effectState.pairEffects = newValue
            // Only a captured Audio Unit state (nothing that changes the sound): no new chains.
            if !capturingStates { effectsChanged() }
            scheduleEffectsSave()
        }
    }

    /// The input mixes (Mixer window): applications and inputs, on output pairs or as a
    /// routing source. Saved for all interfaces.
    var inputMixes: [InputMix] {
        get { mixerState.inputMixes }
        set {
            mixerState.inputMixes = newValue
            mixesChanged()
        }
    }

    /// The mixes as the engine runs them.
    var engineMixes: [InputMix] { inputMixes }

    /// The sources whose chains run, as last handed to the engine.
    var pushedSources: [InputMixStorage.Source] = []

    /// While the mixes and the stereo mix change together (a source moving between them): one
    /// update afterwards, not one per step – a step in between (the source in neither) would
    /// set audio up anew, which other apps playing to a MasterChain device (browser tabs) don't
    /// survive.
    var changingMixes = false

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
    var sourceInputGains: [String: Double] {
        get { mixerState.sourceInputGains }
        set {
            mixerState.sourceInputGains = newValue
            router.setSourceInputGains(mixerState.sourceInputGains.mapValues { Float(pow(10, $0 / 20)) })
            defaults.set(mixerState.sourceInputGains, forKey: "sourceInputGains")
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
    var pushedMixIDs: [UUID] = []

    /// Per mix source (application, input): its effect chain, the same in every mix it is in
    /// (it runs once). Kept for sources no mix takes right now, too.
    var sourceChains: [SourceChain] {
        get { mixerState.sourceChains }
        set {
            mixerState.sourceChains = newValue
            pushAutoGain()
            if !capturingStates { effectsChanged() }
            scheduleMixesSave()
        }
    }

    /// The sources of all mixes with their chains, each chain once (the engine's order; their
    /// chains are `sourceChain(index)`).
    var mixSources: [InputMixStorage.Source] { InputMixStorage.sources(engineMixes) }

    var pendingMixesSave: DispatchWorkItem?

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
    var capturingStates = false
    var pendingEffectsSave: DispatchWorkItem?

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
    var volumeKeysEnabled: Bool {
        get { audioState.volumeKeysEnabled }
        set {
            audioState.volumeKeysEnabled = newValue
            defaults.set(audioState.volumeKeysEnabled, forKey: Keys.volumeKeys)
            updateMediaKeyTap(prompt: audioState.volumeKeysEnabled)
        }
    }

    /// `true` while the volume keys are enabled but the Accessibility permission is missing.
    var needsAccessibilityPermission: Bool {
        get { audioState.needsAccessibilityPermission }
        set { audioState.needsAccessibilityPermission = newValue }
    }

    var launchAtLogin: Bool {
        get { audioState.launchAtLogin }
        set {
            audioState.launchAtLogin = newValue
            guard audioState.launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if audioState.launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
            }
        }
    }

    let router = StereoRouter()
    let hud = VolumeHUD()
    var mediaKeyTap: MediaKeyTap?
    var permissionTimer: Timer?
    lazy var effectsWindow = EffectsWindowController(model: self)
    /// Live effect instances by slot ID, reused across changes so filters keep their state.
    var effectNodes: [UUID: EffectNode] {
        get { effectState.effectNodes }
        set { effectState.effectNodes = newValue }
    }
    /// Load errors of JSFX slots (slot ID → message). Such slots pass the audio through.
    var jsfxErrors: [UUID: String] {
        get { effectState.jsfxErrors }
        set { effectState.jsfxErrors = newValue }
    }
    /// Whether input/output gain knobs and meters are shown for each effect.
    var showGainStaging: Bool {
        get { effectState.showGainStaging }
        set {
            effectState.showGainStaging = newValue
            defaults.set(effectState.showGainStaging, forKey: Keys.showGainStaging)
        }
    }

    /// Folders searched for JSFX plugins (default: REAPER's Effects folder).
    var jsfxFolders: [String] {
        get { effectState.jsfxFolders }
        set {
            effectState.jsfxFolders = newValue
            defaults.set(effectState.jsfxFolders, forKey: Keys.jsfxFolders)
            rescanJSFX()
        }
    }
    /// Browser filter: hide plugins that don't process audio (MIDI tools, synths, generators).
    /// Without graphics support: hide plugins that can only be operated through their graphics.
    var hideGraphicsOnlyJSFX: Bool {
        get { effectState.hideGraphicsOnlyJSFX }
        set {
            effectState.hideGraphicsOnlyJSFX = newValue
            defaults.set(effectState.hideGraphicsOnlyJSFX, forKey: Keys.hideGraphicsOnlyJSFX)
        }
    }
    var hideNonAudioJSFX: Bool {
        get { effectState.hideNonAudioJSFX }
        set {
            effectState.hideNonAudioJSFX = newValue
            defaults.set(effectState.hideNonAudioJSFX, forKey: Keys.hideNonAudioJSFX)
        }
    }
    /// Plugins found in `jsfxFolders`.
    var jsfxCatalog: [JSFXPluginEntry] {
        get { effectState.jsfxCatalog }
        set { effectState.jsfxCatalog = newValue }
    }
    var isScanningJSFX: Bool {
        get { effectState.isScanningJSFX }
        set { effectState.isScanningJSFX = newValue }
    }
    var scanGeneration: Int {
        get { effectState.scanGeneration }
        set { effectState.scanGeneration = newValue }
    }

    /// Open graphics windows of JSFX plugins, by slot ID.
    /// Effects' own windows (plugin graphics or EQ), by slot ID.
    var jsfxGraphicsWindows: [UUID: any EffectWindow] {
        get { viewState.jsfxGraphicsWindows }
        set { viewState.jsfxGraphicsWindows = newValue }
    }
    /// Whether the menu shows the plugins' graphics under each pair.
    /// How the menu shows each pair's effects: compact summary, list of all effects, or one effect.
    var menuEffectsMode: MenuEffectsMode {
        get { viewState.menuEffectsMode }
        set {
            viewState.menuEffectsMode = newValue
            defaults.set(viewState.menuEffectsMode.rawValue, forKey: Keys.menuEffectsMode)
        }
    }
    /// Whether saved chains include the open plugin windows (position, size, placement)…
    var saveWindowsWithChains: Bool {
        get { effectState.saveWindowsWithChains }
        set {
            effectState.saveWindowsWithChains = newValue
            defaults.set(effectState.saveWindowsWithChains, forKey: Keys.saveWindowsWithChains)
        }
    }
    /// … and whether loading a chain reopens them.
    var restoreWindowsWithChains: Bool {
        get { effectState.restoreWindowsWithChains }
        set {
            effectState.restoreWindowsWithChains = newValue
            defaults.set(effectState.restoreWindowsWithChains, forKey: Keys.restoreWindowsWithChains)
        }
    }
    /// Whether saved chains include the chain's rack window (position, size, placement) and the
    /// effects' sizes in the rack, and whether loading a chain restores them. Separate from the
    /// FX window options.
    var rackWindowsWithChains: Bool {
        get { effectState.rackWindowsWithChains }
        set {
            effectState.rackWindowsWithChains = newValue
            defaults.set(effectState.rackWindowsWithChains, forKey: Keys.rackWindowsWithChains)
        }
    }
    /// Name of the saved chain each pair was last loaded from or saved as, with the effects it
    /// had then (to show "modified"). Per device UID and pair. Saved.
    var loadedChains: [String: [String: LoadedChain]] {
        get { effectState.loadedChains }
        set {
            effectState.loadedChains = newValue
            if let data = try? JSONEncoder().encode(effectState.loadedChains) { defaults.set(data, forKey: Keys.loadedChains) }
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
    var glassWindows: Bool {
        get { viewState.glassWindows }
        set {
            viewState.glassWindows = newValue
            defaults.set(viewState.glassWindows, forKey: WindowGlass.defaultsKey)
        }
    }
    /// See `GraphicsLoad`.
    /// How often meters refresh (per second) – Settings → Windows.
    var meterFrameRate: Int {
        get { viewState.meterFrameRate }
        set {
            viewState.meterFrameRate = newValue
            defaults.set(viewState.meterFrameRate, forKey: GraphicsLoad.meterRateKey)
        }
    }

    /// At most this many frames per second for plugin graphics.
    var graphicsFrameRate: Int {
        get { viewState.graphicsFrameRate }
        set {
            viewState.graphicsFrameRate = newValue
            defaults.set(viewState.graphicsFrameRate, forKey: GraphicsLoad.graphicsRateKey)
        }
    }

    var reduceGraphics: Bool {
        get { viewState.reduceGraphics }
        set {
            viewState.reduceGraphics = newValue
            defaults.set(viewState.reduceGraphics, forKey: GraphicsLoad.defaultsKey)
        }
    }
    /// Plugins whose window has its own "minimal title bar" choice (slot → on or off).
    var pluginMinimalTitleBars: [UUID: Bool] {
        get { viewState.pluginMinimalTitleBars }
        set {
            viewState.pluginMinimalTitleBars = newValue
            defaults.set(Dictionary(uniqueKeysWithValues: viewState.pluginMinimalTitleBars.map { ($0.key.uuidString, $0.value) }),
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
    var minimalTitleBars: Bool {
        get { viewState.minimalTitleBars }
        set {
            let oldValue = viewState.minimalTitleBars
            viewState.minimalTitleBars = newValue
            defaults.set(viewState.minimalTitleBars, forKey: PairWindowTint.minimalTitleBarsKey)
            // Switched for all: every plugin window follows (their own choices go).
            if viewState.minimalTitleBars != oldValue, !pluginMinimalTitleBars.isEmpty { pluginMinimalTitleBars = [:] }
        }
    }
    /// Whether effects are marked with the color of their output pair.
    var colorCodePairs: Bool {
        get { audioState.colorCodePairs }
        set {
            audioState.colorCodePairs = newValue
            defaults.set(audioState.colorCodePairs, forKey: Keys.colorCodePairs)
        }
    }
    /// Chosen color per routing entity (an output pair: its index; a mix or the stereo mix:
    /// "mix:<ID>" → color); the others use their standard or automatic color.
    var pairColors: [String: String] {
        get { audioState.pairColors }
        set {
            audioState.pairColors = newValue
            defaults.set(audioState.pairColors, forKey: Keys.pairColors)
        }
    }

    /// Colors not chosen are given automatically, as distinct as possible: hues spread evenly
    /// over all output pairs, mixes and the stereo mix (instead of the eight standard colors).
    var distinctColors: Bool {
        get { audioState.distinctColors }
        set {
            audioState.distinctColors = newValue
            defaults.set(audioState.distinctColors, forKey: "distinctColors")
        }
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
    var startupChains: [String: [String: String]] {
        get { effectState.startupChains }
        set {
            effectState.startupChains = newValue
            defaults.set(effectState.startupChains, forKey: Keys.startupChains)
        }
    }

    /// Plugin windows that are open (or were open when the app quit), by slot. Saved.
    var openWindowStates: [UUID: ChainPreset.WindowState] {
        get { viewState.openWindowStates }
        set { viewState.openWindowStates = newValue }
    }
    /// Set while the app quits, so closing windows then isn't remembered as "closed".
    var isTerminating = false
    /// Receives `masterchain://` commands (command-line tool, Shortcuts, …).
    var urlCommands: URLCommandHandler?
    /// Undo and redo (⌘Z, ⇧⌘Z).
    var undoHistory: UndoHistory?
    var terminationObserver: NSObjectProtocol?

    /// The effect shown per pair in the menu's "one plugin" view.
    /// Saved per audio interface and pair, so it is still there after a restart.
    var menuSelectedSlots: [String: [String: String]] {
        get { viewState.menuSelectedSlots }
        set {
            viewState.menuSelectedSlots = newValue
            defaults.set(viewState.menuSelectedSlots, forKey: Keys.menuSelectedSlots)
        }
    }
    /// Where the rack window sits (normal, always on top, on the desktop).
    /// Placement per rack window ("all" or "pair-N"), saved.
    var rackPlacements: [String: RackPlacement] {
        get { viewState.rackPlacements }
        set {
            viewState.rackPlacements = newValue
            defaults.set(viewState.rackPlacements.mapValues(\.rawValue), forKey: Keys.rackPlacement)
        }
    }
    /// Open rack windows by key.
    #if !MINIMAL
    var rackWindows: [String: RackWindowController] {
        get { viewState.rackWindows }
        set { viewState.rackWindows = newValue }
    }

    /// The chains' single views (windows of their own, a column or a row each), by chain key.
    var singleViews: [String: OverviewColumn] {
        get { viewState.singleViews }
        set {
            viewState.singleViews = newValue
            if let data = try? JSONEncoder().encode(viewState.singleViews) { defaults.set(data, forKey: "singleViews") }
        }
    }
    #endif

    /// Placement per JSFX plugin window (by slot), saved.
    var pluginWindowPlacements: [UUID: RackPlacement] {
        get { viewState.pluginWindowPlacements }
        set {
            viewState.pluginWindowPlacements = newValue
            let raw = Dictionary(uniqueKeysWithValues: viewState.pluginWindowPlacements.map { ($0.key.uuidString, $0.value.rawValue) })
            defaults.set(raw, forKey: Keys.pluginWindowPlacement)
        }
    }
    /// Plugin windows (by slot) whose plugin follows the window size (instead of being zoomed), saved.
    var pluginWindowReflow: Set<UUID> {
        get { viewState.pluginWindowReflow }
        set {
            viewState.pluginWindowReflow = newValue
            defaults.set(viewState.pluginWindowReflow.map(\.uuidString), forKey: Keys.pluginWindowReflow)
        }
    }
    /// Plugin windows (by slot) that show gain staging strips next to the plugin, saved.
    var pluginWindowGainStaging: Set<UUID> {
        get { viewState.pluginWindowGainStaging }
        set {
            viewState.pluginWindowGainStaging = newValue
            defaults.set(viewState.pluginWindowGainStaging.map(\.uuidString), forKey: Keys.pluginWindowGainStaging)
        }
    }
    /// Whether plugin windows show the placement buttons in their title bar.
    var showPlacementInPluginWindows: Bool {
        get { viewState.showPlacementInPluginWindows }
        set {
            viewState.showPlacementInPluginWindows = newValue
            defaults.set(viewState.showPlacementInPluginWindows, forKey: Keys.showPlacementInPluginWindows)
            for window in jsfxGraphicsWindows.values { window.setPlacementControlsVisible(viewState.showPlacementInPluginWindows) }
        }
    }

    #if JSFX_GRAPHICS
    /// One graphics renderer per JSFX slot, shared by all places showing its graphics.
    var jsfxRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    /// Renderers of the embedded views in the mixer's slots (own canvas size, `gfx_ext_flags` 1).
    var jsfxEmbeddedRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    #endif

    /// Last failed load per slot, so a broken file isn't recompiled on every change.
    var failedJSFX: [UUID: (path: String, sampleRate: Double)] {
        get { effectState.failedJSFX }
        set { effectState.failedJSFX = newValue }
    }

    #if AUDIO_UNITS
    /// Audio Units: units instantiated (asynchronously) and waiting for their node, loads in
    /// progress (slot → sample rate), and failed loads (not retried on every change).
    var loadedAUs: [UUID: (unit: AVAudioUnit, component: AUComponent, sampleRate: Double, state: Data?)] {
        get { effectState.loadedAUs }
        set { effectState.loadedAUs = newValue }
    }
    var loadingAUs: [UUID: Double] {
        get { effectState.loadingAUs }
        set { effectState.loadingAUs = newValue }
    }
    var failedAUs: [UUID: (component: AUComponent, sampleRate: Double)] {
        get { effectState.failedAUs }
        set { effectState.failedAUs = newValue }
    }
    /// Why an Audio Unit slot isn't running, by slot.
    var auErrors: [UUID: String] {
        get { effectState.auErrors }
        set { effectState.auErrors = newValue }
    }
    var auStateTimer: Timer? {
        get { effectState.auStateTimer }
        set { effectState.auStateTimer = newValue }
    }
    /// Each Audio Unit's interface, per slot (with the unit it belongs to): asked for once and
    /// then moved between the places that show it. Many plugins have only one interface – asking
    /// again moves it away from where it is shown, leaves that place empty, or even crashes them.
    var auControllers: [UUID: (unit: ObjectIdentifier, controller: NSViewController)] = [:]
    /// Slots whose kept interface was handed to a place already (it is never handed out twice).
    var auHandedOut = Set<UUID>()
    /// Which place shows a slot's interface ("window", "effects", "rack", "menu").
    var auInterfaceOwners: [UUID: String] {
        get { effectState.auInterfaceOwners }
        set { effectState.auInterfaceOwners = newValue }
    }
    /// Places waiting while a unit is asked for its interface (it's asked only once).
    var auInterfaceRequests: [UUID: [(place: String, completion: (NSViewController?) -> Void)]] = [:]
    /// Units that gave no interface when asked.
    var auWithoutInterface: Set<ObjectIdentifier> = []
    /// Units that gave an interface once: when one gives none on a later request (it may hand
    /// out only one, until the old one is gone), it is asked again a moment later.
    var auHadInterface: Set<ObjectIdentifier> = []
    /// The interface last closed per slot (never shown again: iPlug2 plugins crash then). A unit
    /// that hands it out again counts as giving none.
    var auClosedControllers: [UUID: WeakController] = [:]
    /// Slots whose unit is loaded anew because it gave no new interface (a fresh instance gives
    /// one), and those whose plugin window opens again with it.
    var auReloads: Set<UUID> {
        get { effectState.auReloads }
        set { effectState.auReloads = newValue }
    }
    var auReopenWindows: Set<UUID> {
        get { effectState.auReopenWindows }
        set { effectState.auReopenWindows = newValue }
    }
    /// Units loaded anew for an interface that haven't given it yet: not loaded anew again.
    var auFreshUnits: Set<ObjectIdentifier> = []
    /// The last picture of each interface, for the previews (taken at most once a second: drawing
    /// a plugin's interface off-screen can be slow).
    var auSnapshots: [UUID: (time: Date, image: NSImage)] = [:]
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
        effectState.eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))
        effectState.jsfxFolders = defaults.stringArray(forKey: Keys.jsfxFolders) ?? [JSFXScanner.reaperEffectsFolder()]
        // The last chosen view; the list by default.
        viewState.menuEffectsMode = MenuEffectsMode(rawValue: defaults.string(forKey: Keys.menuEffectsMode) ?? "") ?? .list
        viewState.showPlacementInPluginWindows = true // always shown (the option was removed)
        viewState.openWindowStates = Self.loadOpenWindowStates(defaults)
        effectState.startupChains = defaults.dictionary(forKey: Keys.startupChains) as? [String: [String: String]] ?? [:]
        if let data = defaults.data(forKey: Keys.loadedChains),
           let saved = try? JSONDecoder().decode([String: [String: LoadedChain]].self, from: data) {
            effectState.loadedChains = saved
        }
        audioState.pairColors = defaults.dictionary(forKey: Keys.pairColors) as? [String: String] ?? [:]
        viewState.menuSelectedSlots = defaults.dictionary(forKey: Keys.menuSelectedSlots) as? [String: [String: String]] ?? [:]
        viewState.pluginWindowGainStaging = Set((defaults.stringArray(forKey: Keys.pluginWindowGainStaging) ?? []).compactMap(UUID.init(uuidString:)))
        viewState.pluginWindowReflow = Set((defaults.stringArray(forKey: Keys.pluginWindowReflow) ?? []).compactMap(UUID.init(uuidString:)))
        if let saved = defaults.dictionary(forKey: Keys.rackPlacement) as? [String: String] {
            viewState.rackPlacements = saved.compactMapValues(RackPlacement.init(rawValue:))
        }
        if let saved = defaults.dictionary(forKey: Keys.pluginWindowPlacement) as? [String: String] {
            viewState.pluginWindowPlacements = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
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
        effectState.auStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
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
    var defaultMixID: UUID? {
        get { mixerState.defaultMixID }
        set {
            mixerState.defaultMixID = newValue
            defaults.set(mixerState.defaultMixID?.uuidString, forKey: "defaultMixID")
            // What plays in no mix of its own goes along.
            ensureMainMix()
        }
    }

    /// The loudness (LUFS, EBU R 128) of mixes and outputs in the mixer, below their faders.
    var mixerShowsLoudness: Bool {
        get { mixerState.mixerShowsLoudness }
        set {
            mixerState.mixerShowsLoudness = newValue
            defaults.set(mixerState.mixerShowsLoudness, forKey: "mixerShowsLoudness")
        }
    }

    /// The mix for new applications docked on the mixer's left (else among the other mixes).
    var mixerDocksDefaultMix: Bool {
        get { mixerState.mixerDocksDefaultMix }
        set {
            mixerState.mixerDocksDefaultMix = newValue
            defaults.set(mixerState.mixerDocksDefaultMix, forKey: "mixerDocksDefaultMix")
        }
    }

    // MARK: The main mix

    /// Whether the mixes are loaded (the main mix is set up from then on).
    var mixesLoaded: Bool {
        get { mixerState.mixesLoaded }
        set { mixerState.mixesLoaded = newValue }
    }
    var ensuringMainMix: Bool {
        get { mixerState.ensuringMainMix }
        set { mixerState.ensuringMainMix = newValue }
    }

    /// When a MasterChain device's capture last had a level (see `isIdleDevice`).
    var deviceLastHeard: [String: Date] = [:]

    /// The processes that play, read at most once a second (for all strips together).
    var processesRead: (time: Date, processes: [CA.AudioProcessInfo]) = (.distantPast, [])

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
    var mixMeterLevels: [String: (left: Float, right: Float, time: Date)] = [:]

    /// Mix sources' last peaks (shared by the meters of all mixes they are in).
    var sourcePeaks: [String: (left: Float, right: Float, time: Date)] = [:]

    /// Peaks as meters show them: falling by 20 dB/s. (Each meter is read by one view.)
    /// The output channels' peaks, taken once for all strips (the engine resets them when read).
    var channelPeaks: (peaks: [Float], time: Date) = ([], .distantPast)

    /// Output strips in the mixer (each output pair: its chain, volume, mute, meters).
    var mixerShowsOutputs: Bool {
        get { mixerState.mixerShowsOutputs }
        set {
            mixerState.mixerShowsOutputs = newValue
            defaults.set(mixerState.mixerShowsOutputs, forKey: "mixerShowsOutputs")
        }
    }

    static let mixDragPrefix = "masterchain-mix:"

    static let diagnosisMix = UUID()

    /// Widths of the mixer's strips the user changed (by key: "source-<id>", "mix-<id>",
    /// "stereo"), kept across launches.
    var mixerStripWidths: [String: Double] {
        get { mixerState.mixerStripWidths }
        set {
            mixerState.mixerStripWidths = newValue
            defaults.set(mixerState.mixerStripWidths, forKey: "mixerStripWidths")
        }
    }

    static let stripWidthRange: ClosedRange<CGFloat> = 80...420

    /// The faders' share of the mixer panel's height (with pan, mute/solo and the value), the
    /// same for all strips; changed with the handle above the faders.
    var mixerFaderShare: Double {
        get { mixerState.mixerFaderShare }
        set {
            mixerState.mixerFaderShare = newValue
            defaults.set(mixerState.mixerFaderShare, forKey: "mixerFaderShare")
        }
    }
    /// While the handle is dragged (saved when it ends).
    var mixerFaderDragShare: Double? {
        get { mixerState.mixerFaderDragShare }
        set { mixerState.mixerFaderDragShare = newValue }
    }

    static let defaultMixerFaderShare = 0.6
    static let mixerFaderShareRange: ClosedRange<Double> = 0.25...0.85
    /// The height handle, pan, mute/solo and the value above and below the fader itself.
    static let faderControlsHeight: CGFloat = 68

    /// Plugin views hidden in the mixer, per effect and strip ("<source or mix id>/<slot id>").
    var mixerHiddenViews: Set<String> {
        get { mixerState.mixerHiddenViews }
        set {
            mixerState.mixerHiddenViews = newValue
            defaults.set(mixerState.mixerHiddenViews.sorted(), forKey: "mixerHiddenViews")
        }
    }

    /// The latency (frames) each effect's dry signal was last given.
    var appliedLatencies: [UUID: Int] {
        get { audioState.appliedLatencies }
        set { audioState.appliedLatencies = newValue }
    }
    var latencyTimer: Timer?

    let mixerWindow = InputMixerWindow()
    /// What the mixer window shows (mixer, matrix, graph, rules).
    var mixerTab: MixerTab {
        get { mixerState.mixerTab }
        set {
            mixerState.mixerTab = newValue
            defaults.set(mixerState.mixerTab.rawValue, forKey: "mixerTab")
        }
    }

    // MARK: Rules for applications (see AppRules.swift)

    /// What MasterChain does with applications on its own (leave out, into a mix with a chain).
    var appRules: [AppRule] {
        get { mixerState.appRules }
        set {
            mixerState.appRules = newValue
            appRulesChanged()
        }
    }
    /// Launches (bundle ID # process ID) a rule already acted on.
    var appliedRuleLaunches: Set<String> = []
    var appRulesTimer: Timer?

    /// The overview's columns of docked plugins (see OverviewWindow.swift).
    var overviewColumns: [OverviewColumn] {
        get { viewState.overviewColumns }
        set {
            viewState.overviewColumns = newValue
            saveOverviewColumns()
        }
    }

    let overviewWindow = OverviewWindow()
    var overviewHotKey: GlobalHotKey?
    /// MasterChain opened again while it runs: the overview.
    var reopenObserver: NSObjectProtocol?

    /// The shortcut that shows and hides the overview overlay, in every application (⇧⌘M unless
    /// chosen in Settings → General).
    var overviewShortcut: KeyShortcut {
        get { viewState.overviewShortcut }
        set {
            viewState.overviewShortcut = newValue
            viewState.overviewShortcut.save(key: "overviewShortcut")
            updateOverviewHotKey()
        }
    }

    var overviewHotKeyEnabled: Bool {
        get { viewState.overviewHotKeyEnabled }
        set {
            viewState.overviewHotKeyEnabled = newValue
            defaults.set(viewState.overviewHotKeyEnabled, forKey: "overviewHotKey")
            updateOverviewHotKey()
        }
    }

    let settingsWindow = SettingsWindow()



    /// Whether scenes include the window layout (open FX, EQ and rack windows with positions)
    /// and the display settings – when saving and when loading.
    var sceneIncludesWindows: Bool {
        get { viewState.sceneIncludesWindows }
        set {
            viewState.sceneIncludesWindows = newValue
            defaults.set(viewState.sceneIncludesWindows, forKey: "sceneIncludesWindows")
        }
    }
    var sceneIncludesDisplay: Bool {
        get { viewState.sceneIncludesDisplay }
        set {
            viewState.sceneIncludesDisplay = newValue
            defaults.set(viewState.sceneIncludesDisplay, forKey: "sceneIncludesDisplay")
        }
    }

    /// Bumped when files or saved settings that views list change (scenes, presets): what reads
    /// them reads this too, so it follows.
    var fileRevision: Int {
        get { viewState.fileRevision }
        set { viewState.fileRevision = newValue }
    }

    /// Audio Unit windows to reopen once their units are loaded (see `reopenPluginWindows`).
    var pendingAUWindows: [UUID: ChainPreset.WindowState] {
        get { effectState.pendingAUWindows }
        set { effectState.pendingAUWindows = newValue }
    }

    #if JSFX

    #endif

    /// The graphics renderer of a JSFX slot (shared by its window, editor, menu and rack),
    /// or `nil` if the slot has no loaded plugin with graphics.
    #if JSFX_GRAPHICS
    #endif

    /// Per place and effect ("place|slot ID"): its interface, its controls or both (one below the
    /// other), as chosen in the rack's zoom menu; missing: the interface when it is here (or first
    /// comes here), else the controls.
    var rackInterfaceModes: [String: String] {
        get { viewState.rackInterfaceModes }
        set {
            viewState.rackInterfaceModes = newValue
            defaults.set(viewState.rackInterfaceModes, forKey: "rackInterfaceModes")
        }
    }

    /// How each Audio Unit's interface is scaled (missing: automatically), by slot ID.
    var auScalings: [String: String] {
        get { effectState.auScalings }
        set {
            effectState.auScalings = newValue
            defaults.set(effectState.auScalings, forKey: "auInterfaceScaling")
        }
    }

    /// Audio Units whose interface comes from a process of their own (seen when it was shown).
    var remoteAudioUnits: Set<UUID> {
        get { effectState.remoteAudioUnits }
        set { effectState.remoteAudioUnits = newValue }
    }

    /// The note for such a plugin, where its interface is shown.
    static let remoteAudioUnitNote = String(localized: "This plugin runs in a process of its own (macOS does that for some plugins, e.g. Intel ones under Rosetta). It checks where the mouse is itself, so it is shown at its own size – scaled, its buttons would miss.")

    var jsfxStateTimer: Timer?

    /// Returns a running node for a JSFX slot: the existing one if file and sample rate still
    /// match, otherwise a freshly loaded one. Records load errors.
    #if JSFX
    #endif

    #if AUDIO_UNITS
    // MARK: Audio Units

    /// ~/Library/Audio/Plug-Ins/Components, where AUv2 plugins are installed for this user.
    /// More folders with Audio Units (AUv2 `.component` bundles), besides the ones macOS knows:
    /// registered for MasterChain while it runs (see `AUFolders`).
    var auFolders: [String] {
        get { effectState.auFolders }
        set {
            effectState.auFolders = newValue
            defaults.set(effectState.auFolders, forKey: "auFolders")
            extraAudioUnits = AUFolders.register(effectState.auFolders)
        }
    }
    /// The Audio Units found in `auFolders`.
    var extraAudioUnits: [AUComponent] {
        get { effectState.extraAudioUnits }
        set { effectState.extraAudioUnits = newValue }
    }

    /// The interface of a slot's Audio Unit for the effects window: the kept one, or a new one
    /// requested from the unit (`nil` if it has none).
    /// `place` tells apart the places showing it at the same time (effects window, rack): a
    /// view can only be in one place, so each gets an interface of its own.
    /// Changes when an interface moved from one place to another (the places then refresh).
    var auInterfaceRevision: Int {
        get { effectState.auInterfaceRevision }
        set { effectState.auInterfaceRevision = newValue }
    }
    /// Natural size of each Audio Unit's interface (for the rack's zoom and width).
    var auInterfaceSizes: [UUID: CGSize] {
        get { effectState.auInterfaceSizes }
        set { effectState.auInterfaceSizes = newValue }
    }
    #endif

    /// Builds the live effect nodes for every pair and hands them to the audio thread.
    /// The chains' structure as last handed to the engine (which effects, in which order, on or
    /// off): while it stays, a change only of values goes to the running effects directly.
    var pushedStructure: [String] = []

    var eqSaveWork: DispatchWorkItem?

    /// A sample rate change sets audio up anew (default, the safer way) instead of being followed
    /// live.
    /// Real-time mode: a small audio buffer (low latency) and fewer screen updates (meters, plugin
    /// graphics) – audio first.
    var realtimeMode: Bool {
        get { audioState.realtimeMode }
        set {
            audioState.realtimeMode = newValue
            defaults.set(audioState.realtimeMode, forKey: GraphicsLoad.realtimeKey)
            if isRunning { scheduleRestart(reason: "real-time mode") }
        }
    }

    /// The real-time mode's buffer (frames).
    var realtimeBufferFrames: Int {
        get { audioState.realtimeBufferFrames }
        set {
            audioState.realtimeBufferFrames = newValue
            defaults.set(audioState.realtimeBufferFrames, forKey: "realtimeBufferFrames")
            if isRunning, realtimeMode { scheduleRestart(reason: "real-time buffer") }
        }
    }

    var sampleRateRestarts: Bool {
        get { audioState.sampleRateRestarts }
        set {
            audioState.sampleRateRestarts = newValue
            defaults.set(audioState.sampleRateRestarts, forKey: "sampleRateRestarts")
        }
    }

    /// Whether the volume keys also change outputs nothing is routed to (default: no).
    var volumeKeysChangeIdleOutputs: Bool {
        get { audioState.volumeKeysChangeIdleOutputs }
        set {
            audioState.volumeKeysChangeIdleOutputs = newValue
            defaults.set(audioState.volumeKeysChangeIdleOutputs, forKey: "volumeKeysChangeIdleOutputs")
        }
    }

    /// A restart asked for by the router or at login, a moment later (changes often come in a
    /// row), and only while running.
    var pendingRestart: DispatchWorkItem?
    /// Restarts because of overloads, to give up when they don't help (a Mac that's simply busy).
    var overloadRestarts: [Date] = []

    /// The system output is an aggregate device (e.g. interface + BlackHole): the tap then
    /// gets only silence while the apps are muted, so the menu shows a warning.
    /// (MasterChain's own output may be an aggregate device.)
    var systemOutputIsAggregate: Bool {
        get { audioState.systemOutputIsAggregate }
        set { audioState.systemOutputIsAggregate = newValue }
    }
    /// The device to use as system output instead: the aggregate's first sub-device that isn't
    /// a virtual one like BlackHole (usually the audio interface), with its name.
    var suggestedSystemOutput: (uid: String, name: String)? {
        get { audioState.suggestedSystemOutput }
        set { audioState.suggestedSystemOutput = newValue }
    }

    /// The combination's interfaces there when audio was set up last.
    var combinationPresentAtStart: [String] {
        get { audioState.combinationPresentAtStart }
        set { audioState.combinationPresentAtStart = newValue }
    }

    /// Settings → Audio: the combination as being edited (applied in one go with "Apply" or when
    /// the settings close – audio isn't set up anew at every step).
    var editedInterfaceCombination: InterfaceCombination? {
        get { audioState.editedInterfaceCombination }
        set { audioState.editedInterfaceCombination = newValue }
    }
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

/// Views follow the model: its properties read the observed state objects.
extension RouterModel: Observable {}
