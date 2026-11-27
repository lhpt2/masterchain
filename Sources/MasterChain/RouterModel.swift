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
    private(set) var devices: [OutputDevice] = []
    private(set) var isRunning = false
    var errorMessage: String? = nil

    var selectedUID: String {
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
    var captureUID: String = "" {
        didSet {
            guard captureUID != oldValue else { return }
            defaults.set(captureUID, forKey: Keys.capture)
            if isRunning { start() }
        }
    }

    /// What the running audio captures (`nil`: the system output), to notice when a chosen
    /// device comes or goes.
    private var capturing: String?

    /// `captureUID` for "all applications on every interface": a tap of everything that plays,
    /// whatever device it plays to.
    static let captureAllDevices = "*all*"

    var capturesAllDevices: Bool { captureUID == Self.captureAllDevices }

    /// The device being captured, if one is chosen and present.
    var captureDevice: OutputDevice? {
        captureUID.isEmpty || capturesAllDevices ? nil : devices.first { $0.uid == captureUID }
    }

    /// What is captured now, to compare (`capturing`).
    private var captureKey: String? { capturesAllDevices ? Self.captureAllDevices : captureDevice?.uid }

    /// Name of the system output (System Settings → Sound), for menus.
    var systemOutputName: String? {
        CA.defaultOutputDeviceUID().flatMap { uid in devices.first { $0.uid == uid }?.name }
    }

    /// Source per output channel of the selected device (index 0 = output 1).
    /// Saved per device, so every audio interface keeps its own routing.
    var routes: [ChannelSource] = [] {
        didSet {
            router.setRoutes(routes)
            // Channels that play the main tap themselves (from a scene of before): the main mix
            // plays there instead.
            if routes.contains(where: { [ChannelSource.left, .right, .mono].contains($0) }) { ensureMainMix() }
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

    /// The stereo mix's applications with settings of their own (level, pan, chain), captured
    /// on their own like a mix's; the others play in it as captured.
    var stereoMix = InputMix(name: "Stereo mix") {
        didSet { mixesChanged() }
    }

    /// The stereo mix's own sources as the engine runs them: applications in no input mix.
    var effectiveStereoMix: InputMix {
        var mix = stereoMix
        // What an input mix takes plays there, not here – unless it stays here too.
        let inMixes = Set(inputMixes.flatMap(\.sources).map(\.kind.key))
        mix.sources.removeAll { inMixes.contains($0.kind.key) && !$0.staysInMainMix }
        return mix
    }

    /// The input mixes and (last) the stereo mix's own sources.
    var engineMixes: [InputMix] { inputMixes + [effectiveStereoMix] }

    /// The sources whose chains run, as last handed to the engine.
    @ObservationIgnored private var pushedSources: [InputMixStorage.Source] = []

    /// While the mixes and the stereo mix change together (a source moving between them): one
    /// update afterwards, not one per step – a step in between (the source in neither) would
    /// set audio up anew, which other apps playing to a MasterChain device (browser tabs) don't
    /// survive.
    @ObservationIgnored private var changingMixes = false

    private func changeMixes(_ change: () -> Void) {
        changingMixes = true
        change()
        changingMixes = false
        mixesChanged()
    }

    /// Applications in the stereo mix without settings of their own, only listened to (not
    /// muted, nothing changes for them) for their meters – while the mixer is open.
    private var listenedApps: [String] = []
    @ObservationIgnored private var listenTimer: Timer?

    /// The mixer opened or closed: while it's open, the stereo mix's applications get meters.
    func setMixerVisible(_ visible: Bool) {
        listenTimer?.invalidate()
        listenTimer = nil
        if visible {
            updateListenedApps()
            listenTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateListenedApps() }
            }
        } else if !listenedApps.isEmpty {
            listenedApps = []
            mixesChanged()
        }
    }

    private func updateListenedApps() {
        let own = Set(stereoMix.sources.compactMap(\.bundleID))
        let apps = appsInNoMix().compactMap(\.bundleID).filter { !own.contains($0) }.sorted()
        guard apps != listenedApps else { return }
        listenedApps = apps
        mixesChanged()
    }

    private func mixesChanged() {
        guard !changingMixes else { return }
        // A main mix that plays what plays in no mix of its own, whatever changed (a mix removed).
        ensureMainMix()
        let listening = listenedApps.filter { app in !InputMixStorage.capturedApps(engineMixes).contains(app) }.map { "listen:\($0)" }
        if router.setCapturedApps(InputMixStorage.captures(engineMixes) + listening) {
            scheduleRestart(reason: "applications of the input mixes")
        }
        router.setMixes(inputMixes, main: effectiveStereoMix)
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
    private(set) var sourceInputGains: [String: Double] = [:] {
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
    private func loadSourceInputGains() {
        sourceInputGains = (defaults.dictionary(forKey: "sourceInputGains") as? [String: Double]) ?? [:]
    }

    /// The mixes' order (their chains' indices), as last handed to the engine.
    @ObservationIgnored private var pushedMixIDs: [UUID] = []

    /// Per mix source (application, input): its effect chain, the same in every mix it is in
    /// (it runs once). Kept for sources no mix takes right now, too.
    var sourceChains: [SourceChain] = [] {
        didSet {
            pushAutoGain()
            if !capturingStates { effectsChanged() }
            scheduleMixesSave()
        }
    }

    /// The Mac's mix (the stereo sum: all applications in no input mix) in the mixer: its
    /// volume and mute, before the routing.
    var mainMixVolumeDB: Double = 0 {
        didSet { pushMainGain() }
    }
    var mainMixMuted = false {
        didSet { pushMainGain() }
    }
    var mainMixPan = 0.0 {
        didSet {
            router.setMainPan(mainMixPan)
            scheduleMixesSave()
        }
    }

    private func pushMainGain() {
        router.setMainGain(InputMixSetup.gain(volumeDB: mainMixVolumeDB, muted: mainMixMuted))
        scheduleMixesSave()
    }

    /// The Mac's mix's meter levels (left, right; linear).
    func mainMixMeters() -> (left: Float, right: Float) {
        falling(router.takeMainMeters(), key: "main")
    }

    /// The sources of all mixes with their chains, each chain once (the engine's order; their
    /// chains are `sourceChain(index)`).
    var mixSources: [InputMixStorage.Source] { InputMixStorage.sources(engineMixes) }

    @ObservationIgnored private var pendingMixesSave: DispatchWorkItem?

    /// (A method: assigned in `init` itself, `didSet` wouldn't run.)
    private func loadMixes() {
        let setup = InputMixStorage.decode(defaults.data(forKey: Keys.inputMixes))
        sourceChains = setup.chains
        loadSourceInputGains()
        // Names saved with spaces at their ends (before they were trimmed) without them.
        inputMixes = setup.mixes.map { mix in
            var mix = mix
            mix.name = mix.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return mix
        }
        stereoMix = setup.main
        mainMixVolumeDB = setup.mainVolumeDB
        mainMixMuted = setup.mainMuted
        mainMixPan = setup.mainPan
        mixesLoaded = true
        ensureMainMix()
    }

    private func scheduleMixesSave() {
        pendingMixesSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveMixesNow() }
        }
        pendingMixesSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func saveMixesNow() {
        guard let pending = pendingMixesSave else { return }
        pending.cancel()
        pendingMixesSave = nil
        let setup = InputMixSetup(mixes: inputMixes, chains: sourceChains, mainVolumeDB: mainMixVolumeDB, mainMuted: mainMixMuted,
                                  mainPan: mainMixPan, main: stereoMix)
        if let data = InputMixStorage.encode(setup) {
            defaults.set(data, forKey: Keys.inputMixes)
        }
    }

    /// True while Audio Units' states are copied into their slots.
    @ObservationIgnored private var capturingStates = false
    @ObservationIgnored private var pendingEffectsSave: DispatchWorkItem?

    /// Saves the chains a moment later, once for a run of changes (a gain slider being dragged,
    /// several states captured): with Audio Units' states the data can be large.
    private func scheduleEffectsSave() {
        pendingEffectsSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveEffectsNow() }
        }
        pendingEffectsSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes the chains now (before they are read back, the device changes, or the app quits).
    private func saveEffectsNow() {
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
        didSet {
            defaults.set(volumeKeysEnabled, forKey: Keys.volumeKeys)
            updateMediaKeyTap(prompt: volumeKeysEnabled)
        }
    }

    /// `true` while the volume keys are enabled but the Accessibility permission is missing.
    private(set) var needsAccessibilityPermission = false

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
    private let hud = VolumeHUD()
    @ObservationIgnored private var mediaKeyTap: MediaKeyTap?
    @ObservationIgnored private var permissionTimer: Timer?
    @ObservationIgnored private lazy var effectsWindow = EffectsWindowController(model: self)
    /// Live effect instances by slot ID, reused across changes so filters keep their state.
    private var effectNodes: [UUID: EffectNode] = [:]
    /// Load errors of JSFX slots (slot ID → message). Such slots pass the audio through.
    private(set) var jsfxErrors: [UUID: String] = [:]
    /// Per slot: what was taken over when its plugin changed format (shown in the effects window).
    var formatNotes: [UUID: String] = [:]
    /// Per slot: parameters (by name) to carry over once its plugin in the other format is loaded.
    private var pendingFormatParams: [UUID: [PluginFormats.Parameter]] = [:]
    /// Whether input/output gain knobs and meters are shown for each effect.
    var showGainStaging: Bool {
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
    var hideGraphicsOnlyJSFX: Bool {
        didSet { defaults.set(hideGraphicsOnlyJSFX, forKey: Keys.hideGraphicsOnlyJSFX) }
    }
    var hideNonAudioJSFX: Bool {
        didSet { defaults.set(hideNonAudioJSFX, forKey: Keys.hideNonAudioJSFX) }
    }
    /// Plugins found in `jsfxFolders`.
    private(set) var jsfxCatalog: [JSFXPluginEntry] = []
    private(set) var isScanningJSFX = false
    private var scanGeneration = 0

    /// Open graphics windows of JSFX plugins, by slot ID.
    /// Effects' own windows (plugin graphics or EQ), by slot ID.
    private var jsfxGraphicsWindows: [UUID: any EffectWindow] = [:]
    /// Whether the menu shows the plugins' graphics under each pair.
    /// How the menu shows each pair's effects: compact summary, list of all effects, or one effect.
    var menuEffectsMode: MenuEffectsMode {
        didSet { defaults.set(menuEffectsMode.rawValue, forKey: Keys.menuEffectsMode) }
    }
    /// Whether saved chains include the open plugin windows (position, size, placement)…
    var saveWindowsWithChains: Bool {
        didSet { defaults.set(saveWindowsWithChains, forKey: Keys.saveWindowsWithChains) }
    }
    /// … and whether loading a chain reopens them.
    var restoreWindowsWithChains: Bool {
        didSet { defaults.set(restoreWindowsWithChains, forKey: Keys.restoreWindowsWithChains) }
    }
    /// Whether saved chains include the chain's rack window (position, size, placement) and the
    /// effects' sizes in the rack, and whether loading a chain restores them. Separate from the
    /// FX window options.
    var rackWindowsWithChains: Bool {
        didSet { defaults.set(rackWindowsWithChains, forKey: Keys.rackWindowsWithChains) }
    }
    /// Name of the saved chain each pair was last loaded from or saved as, with the effects it
    /// had then (to show "modified"). Per device UID and pair. Saved.
    private var loadedChains: [String: [String: LoadedChain]] = [:] {
        didSet {
            if let data = try? JSONEncoder().encode(loadedChains) { defaults.set(data, forKey: Keys.loadedChains) }
        }
    }

    struct LoadedChain: Codable, Equatable {
        var name: String
        var slotIDs: [UUID]
    }

    private func rememberLoadedChain(_ name: String, for pair: Int) {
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

    var reduceGraphics: Bool {
        didSet { defaults.set(reduceGraphics, forKey: GraphicsLoad.defaultsKey) }
    }
    /// Plugins whose window has its own "minimal title bar" choice (slot → on or off).
    private(set) var pluginMinimalTitleBars: [UUID: Bool] = Dictionary(uniqueKeysWithValues:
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
    var minimalTitleBars: Bool {
        didSet {
            defaults.set(minimalTitleBars, forKey: PairWindowTint.minimalTitleBarsKey)
            // Switched for all: every plugin window follows (their own choices go).
            if minimalTitleBars != oldValue, !pluginMinimalTitleBars.isEmpty { pluginMinimalTitleBars = [:] }
        }
    }
    /// Whether effects are marked with the color of their output pair.
    var colorCodePairs: Bool {
        didSet { defaults.set(colorCodePairs, forKey: Keys.colorCodePairs) }
    }
    /// Chosen color per routing entity (an output pair: its index; a mix or the stereo mix:
    /// "mix:<ID>" → color); the others use their standard or automatic color.
    private(set) var pairColors: [String: String] = [:] {
        didSet { defaults.set(pairColors, forKey: Keys.pairColors) }
    }

    /// Colors not chosen are given automatically, as distinct as possible: hues spread evenly
    /// over all output pairs, mixes and the stereo mix (instead of the eight standard colors).
    var distinctColors: Bool = UserDefaults.standard.bool(forKey: "distinctColors") {
        didSet { defaults.set(distinctColors, forKey: "distinctColors") }
    }

    /// Whose color a chain index stands for: an output pair (its index) or a mix ("mix:<ID>",
    /// the stereo mix included). Mix sources' chains have none of their own.
    private func colorKey(_ pair: Int) -> String {
        mix(ofChain: pair).map { "mix:" + $0.id.uuidString } ?? String(pair)
    }

    /// All routing entities with a color, in order (pairs, mixes, the stereo mix): by chain index.
    private var colorEntities: [Int] { Array(0..<pairCount) + mixChainIndices }

    /// An entity's color when none was chosen: the standard colors in turn, or (`distinctColors`)
    /// evenly spread hues – a second, darker round after twelve, so neighbours differ too.
    private func automaticColor(_ pair: Int) -> Color {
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
    private let colorPanelTarget = ColorPanelTarget()

    func resetPairColors() {
        pairColors = [:]
    }

    /// Racks show only the plugins' graphics and EQ curves (default), or all controls.
    var rackCompact: Bool {
        didSet { defaults.set(rackCompact, forKey: Keys.rackCompact) }
    }

    /// Saved chain (file name) each pair loads at launch, per device UID and pair. Saved.
    private(set) var startupChains: [String: [String: String]] = [:] {
        didSet { defaults.set(startupChains, forKey: Keys.startupChains) }
    }

    /// Plugin windows that are open (or were open when the app quit), by slot. Saved.
    private var openWindowStates: [UUID: ChainPreset.WindowState] = [:]
    /// Set while the app quits, so closing windows then isn't remembered as "closed".
    @ObservationIgnored private var isTerminating = false
    /// Receives `masterchain://` commands (command-line tool, Shortcuts, …).
    @ObservationIgnored private var urlCommands: URLCommandHandler?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    /// The effect shown per pair in the menu's "one plugin" view.
    /// Saved per audio interface and pair, so it is still there after a restart.
    private var menuSelectedSlots: [String: [String: String]] = [:] {
        didSet { defaults.set(menuSelectedSlots, forKey: Keys.menuSelectedSlots) }
    }
    /// Where the rack window sits (normal, always on top, on the desktop).
    /// Placement per rack window ("all" or "pair-N"), saved.
    private(set) var rackPlacements: [String: RackPlacement] = [:] {
        didSet { defaults.set(rackPlacements.mapValues(\.rawValue), forKey: Keys.rackPlacement) }
    }
    /// Open rack windows by key.
    #if !MINIMAL
    private var rackWindows: [String: RackWindowController] = [:]

    /// The chains' single views (windows of their own, a column or a row each), by chain key.
    var singleViews: [String: OverviewColumn] = (UserDefaults.standard.data(forKey: "singleViews")
        .flatMap { try? JSONDecoder().decode([String: OverviewColumn].self, from: $0) }) ?? [:] {
        didSet {
            if let data = try? JSONEncoder().encode(singleViews) { defaults.set(data, forKey: "singleViews") }
        }
    }
    #endif

    /// Placement per JSFX plugin window (by slot), saved.
    private(set) var pluginWindowPlacements: [UUID: RackPlacement] = [:] {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: pluginWindowPlacements.map { ($0.key.uuidString, $0.value.rawValue) })
            defaults.set(raw, forKey: Keys.pluginWindowPlacement)
        }
    }
    /// Plugin windows (by slot) whose plugin follows the window size (instead of being zoomed), saved.
    private(set) var pluginWindowReflow: Set<UUID> = [] {
        didSet { defaults.set(pluginWindowReflow.map(\.uuidString), forKey: Keys.pluginWindowReflow) }
    }
    /// Plugin windows (by slot) that show gain staging strips next to the plugin, saved.
    private(set) var pluginWindowGainStaging: Set<UUID> = [] {
        didSet { defaults.set(pluginWindowGainStaging.map(\.uuidString), forKey: Keys.pluginWindowGainStaging) }
    }
    /// Whether plugin windows show the placement buttons in their title bar.
    var showPlacementInPluginWindows: Bool {
        didSet {
            defaults.set(showPlacementInPluginWindows, forKey: Keys.showPlacementInPluginWindows)
            for window in jsfxGraphicsWindows.values { window.setPlacementControlsVisible(showPlacementInPluginWindows) }
        }
    }
    /// Zoom of each plugin's graphics in the rack, by slot (missing = fit to the rack).
    private(set) var rackZoom: [UUID: Double] = [:] {
        didSet { defaults.set(Dictionary(uniqueKeysWithValues: rackZoom.map { ($0.key.uuidString, $0.value) }), forKey: Keys.rackZoom) }
    }

    #if JSFX_GRAPHICS
    /// One graphics renderer per JSFX slot, shared by all places showing its graphics.
    @ObservationIgnored private var jsfxRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    /// Renderers of the embedded views in the mixer's slots (own canvas size, `gfx_ext_flags` 1).
    @ObservationIgnored private var jsfxEmbeddedRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    #endif

    /// Last failed load per slot, so a broken file isn't recompiled on every change.
    private var failedJSFX: [UUID: (path: String, sampleRate: Double)] = [:]

    #if AUDIO_UNITS
    /// Audio Units: units instantiated (asynchronously) and waiting for their node, loads in
    /// progress (slot → sample rate), and failed loads (not retried on every change).
    private var loadedAUs: [UUID: (unit: AVAudioUnit, component: AUComponent, sampleRate: Double, state: Data?)] = [:]
    private var loadingAUs: [UUID: Double] = [:]
    private var failedAUs: [UUID: (component: AUComponent, sampleRate: Double)] = [:]
    /// Why an Audio Unit slot isn't running, by slot.
    private(set) var auErrors: [UUID: String] = [:]
    private var auStateTimer: Timer?
    /// Each Audio Unit's interface, per slot (with the unit it belongs to): asked for once and
    /// then moved between the places that show it. Many plugins have only one interface – asking
    /// again moves it away from where it is shown, leaves that place empty, or even crashes them.
    @ObservationIgnored private var auControllers: [UUID: (unit: ObjectIdentifier, controller: NSViewController)] = [:]
    /// Slots whose kept interface was handed to a place already (it is never handed out twice).
    @ObservationIgnored private var auHandedOut = Set<UUID>()
    /// Which place shows a slot's interface ("window", "effects", "rack", "menu").
    private var auInterfaceOwners: [UUID: String] = [:]
    /// Places waiting while a unit is asked for its interface (it's asked only once).
    @ObservationIgnored private var auInterfaceRequests: [UUID: [(place: String, completion: (NSViewController?) -> Void)]] = [:]
    /// Units that gave no interface when asked.
    @ObservationIgnored private var auWithoutInterface: Set<ObjectIdentifier> = []
    /// Units that gave an interface once: when one gives none on a later request (it may hand
    /// out only one, until the old one is gone), it is asked again a moment later.
    @ObservationIgnored private var auHadInterface: Set<ObjectIdentifier> = []
    /// The interface last closed per slot (never shown again: iPlug2 plugins crash then). A unit
    /// that hands it out again counts as giving none.
    @ObservationIgnored private var auClosedControllers: [UUID: WeakController] = [:]
    /// Slots whose unit is loaded anew because it gave no new interface (a fresh instance gives
    /// one), and those whose plugin window opens again with it.
    private var auReloads: Set<UUID> = []
    private var auReopenWindows: Set<UUID> = []
    /// Units loaded anew for an interface that haven't given it yet: not loaded anew again.
    @ObservationIgnored private var auFreshUnits: Set<ObjectIdentifier> = []
    /// The last picture of each interface, for the previews (taken at most once a second: drawing
    /// a plugin's interface off-screen can be slow).
    @ObservationIgnored private var auSnapshots: [UUID: (time: Date, image: NSImage)] = [:]
    #endif
    let defaults = UserDefaults.standard

    private enum Keys {
        static let inputMixes = "inputMixes"
        static let auReadingStateAtQuit = "auReadingStateAtQuit"
        static let auCrashedAtQuit = "auCrashedAtQuit"
        static let device = "outputDeviceUID"
        static let routes = "routesByDevice"
        static let volumes = "pairVolumesByDevice"
        static let volumeKeys = "volumeKeysEnabled"
        static let eqProfiles = "eqProfiles"
        /// Older setting (one EQ per pair), migrated into `effects`.
        static let eqAssignments = "eqAssignmentsByDevice"
        static let effects = "effectChainsByDevice"
        static let chainBypass = "chainBypassByDevice"
        static let chainAutoGain = "chainAutoGainByDevice"
        static let running = "wasRunning"
        static let capture = "captureDevice"
        static let jsfxFolders = "jsfxFolders"
        /// Older setting (graphics on/off), migrated into `menuEffectsMode`.
        static let showGraphicsInMenu = "showGraphicsInMenu"
        static let menuEffectsMode = "menuEffectsMode"
        static let menuSelectedSlots = "menuSelectedSlots"
        static let saveWindowsWithChains = "saveWindowsWithChains"
        static let openPluginWindows = "openPluginWindows"
        static let startupChains = "startupChains"
        static let colorCodePairs = "colorCodePairs"
        static let rackCompact = "rackCompact"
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
        static let rackZoom = "rackZoom"
        static let showGainStaging = "showGainStaging"
        static let hideNonAudioJSFX = "hideNonAudioJSFX"
        static let hideGraphicsOnlyJSFX = "hideGraphicsOnlyJSFX"
    }

    init() {
        LegacyMigration.runOnce()
        MiddleButtonScrolling.start()
        let defaults = UserDefaults.standard
        selectedUID = defaults.string(forKey: Keys.device) ?? ""
        captureUID = defaults.string(forKey: Keys.capture) ?? ""
        volumeKeysEnabled = defaults.bool(forKey: Keys.volumeKeys)
        eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))
        jsfxFolders = defaults.stringArray(forKey: Keys.jsfxFolders) ?? [JSFXScanner.reaperEffectsFolder()]
        // The last chosen view; the list by default (or "one plugin" if the older "Graphics"
        // checkbox was on).
        menuEffectsMode = MenuEffectsMode(rawValue: defaults.string(forKey: Keys.menuEffectsMode) ?? "")
            ?? (defaults.bool(forKey: Keys.showGraphicsInMenu) ? .single : .list)
        showPlacementInPluginWindows = true // always shown (the option was removed)
        saveWindowsWithChains = defaults.object(forKey: Keys.saveWindowsWithChains) as? Bool ?? true
        restoreWindowsWithChains = defaults.object(forKey: Keys.restoreWindowsWithChains) as? Bool ?? true
        rackWindowsWithChains = defaults.object(forKey: Keys.rackWindowsWithChains) as? Bool ?? true
        openWindowStates = Self.loadOpenWindowStates(defaults)
        startupChains = defaults.dictionary(forKey: Keys.startupChains) as? [String: [String: String]] ?? [:]
        colorCodePairs = defaults.bool(forKey: Keys.colorCodePairs)
        glassWindows = defaults.bool(forKey: WindowGlass.defaultsKey)
        minimalTitleBars = defaults.bool(forKey: PairWindowTint.minimalTitleBarsKey)
        reduceGraphics = defaults.bool(forKey: GraphicsLoad.defaultsKey)
        rackCompact = defaults.object(forKey: Keys.rackCompact) as? Bool ?? true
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
        if let saved = defaults.dictionary(forKey: Keys.rackZoom) as? [String: Double] {
            rackZoom = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
        showGainStaging = defaults.bool(forKey: Keys.showGainStaging)
        hideNonAudioJSFX = defaults.object(forKey: Keys.hideNonAudioJSFX) as? Bool ?? true
        hideGraphicsOnlyJSFX = defaults.object(forKey: Keys.hideGraphicsOnlyJSFX) as? Bool ?? true

        refreshDevices()
        if selectedUID.isEmpty, let firstMulti = devices.first(where: { $0.outputChannels >= 4 }) ?? devices.first {
            selectedUID = firstMulti.uid
        }
        // MasterChain plays on outputs of its own (the combination's channels): the interface
        // chosen until now becomes their first interface, its settings theirs (once).
        moveToOwnOutputs()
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
        moveInputRoutesIntoMixes()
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
                    let stereoMixDevice = self.capturesAllDevices ? CA.defaultOutputDeviceUID() : (self.captureDevice?.uid ?? CA.defaultOutputDeviceUID())
                    if let stereoMixDevice { MasterChainDevices.handOver(to: stereoMixDevice) }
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
    private func checkInputAccess() {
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

    // MARK: Effects

    func chain(for pair: Int) -> [EffectSlot] {
        if let key = chainKey(ofChain: pair) { return sourceChainEntry(key).effects }
        return pair < pairEffects.count ? pairEffects[pair] : []
    }

    func updateChain(for pair: Int, _ change: (inout [EffectSlot]) -> Void) {
        let before: [EffectSlot]
        let after: [EffectSlot]
        if let key = chainKey(ofChain: pair) {
            before = sourceChainEntry(key).effects
            var chain = before
            change(&chain)
            after = Array(chain.prefix(EffectChain.maxSlotsPerPair))
            updateSourceChain(key) { $0.effects = after }
        } else {
            ensureRoutes()
            guard pair < pairEffects.count else { return }
            var chain = pairEffects[pair]
            before = pairEffects[pair]
            change(&chain)
            pairEffects[pair] = Array(chain.prefix(EffectChain.maxSlotsPerPair))
            after = pairEffects[pair]
        }
        // A removed EQ takes its settings with it.
        let kept = Set(after.map(\.id))
        let removed = Set(before.filter { !kept.contains($0.id) && $0.eqProfileID == $0.id }.map(\.id))
        if !removed.isEmpty { eqProfiles.removeAll { removed.contains($0.id) } }
    }

    /// Appends a flat built-in EQ to the pair's chain and returns the slot ID.
    @discardableResult
    func addEQ(to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let id = UUID()
        eqProfiles.append(EQProfile(id: id, name: String(localized: "10-band EQ")))
        updateChain(for: pair) { $0.append(EffectSlot(id: id, kind: .eq(profileID: id))) }
        return id
    }

    func removeSlot(_ id: UUID, from pair: Int) {
        updateChain(for: pair) { $0.removeAll { $0.id == id } }
    }

    func moveSlot(_ id: UUID, in pair: Int, by offset: Int) {
        updateChain(for: pair) { chain in
            guard let index = chain.firstIndex(where: { $0.id == id }) else { return }
            chain = EffectChain.move(chain, index: index, by: offset)
        }
    }

    /// Moves an effect (dragged) to a chain, before `before` (nil: at the end) – or, `copy`,
    /// puts a duplicate there (with the plugin's current settings). A moved effect keeps its
    /// running plugin (same slot).
    func transferSlot(_ id: UUID, from source: Int, to target: Int, before: UUID?, copy: Bool) {
        guard var slot = chain(for: source).first(where: { $0.id == id }), before != id || copy else { return }
        func insert(_ slot: EffectSlot, into chain: inout [EffectSlot]) {
            let index = before.flatMap { b in chain.firstIndex { $0.id == b } } ?? chain.count
            chain.insert(slot, at: index)
        }
        if !copy, source == target {
            updateChain(for: target) { chain in
                guard let from = chain.firstIndex(where: { $0.id == id }) else { return }
                insert(chain.remove(at: from), into: &chain)
            }
            return
        }
        guard chain(for: target).count < EffectChain.maxSlotsPerPair else { return }
        if copy {
            let newID = UUID()
            #if AUDIO_UNITS
            if case .audioUnit(let component, let state) = slot.kind {
                slot.kind = .audioUnit(component, state: (effectNodes[id] as? AUNode)?.stateData ?? state)
            }
            #endif
            if case .eq(let profileID) = slot.kind, var profile = eqProfile(profileID) {
                profile.id = newID
                eqProfiles.append(profile)
                slot.kind = .eq(profileID: newID)
            }
            slot.id = newID
            updateChain(for: target) { insert(slot, into: &$0) }
            return
        }
        // Its EQ settings go along (taking it out of its chain would drop them).
        let profile = slot.eqProfileID.flatMap { eqProfile($0) }
        updateChain(for: target) { insert(slot, into: &$0) }
        updateChain(for: source) { $0.removeAll { $0.id == id } }
        if let profile, eqProfile(profile.id) == nil { eqProfiles.append(profile) }
    }

    /// Opens the effects window on a chain with the plugin browser, to add an effect.
    func addEffectWithBrowser(to pair: Int) {
        effectsWindow.showBrowser(pair: pair)
    }

    /// Opens the effects window with the plugin browser, to replace an effect.
    func replaceEffectWithBrowser(_ slotID: UUID, in pair: Int) {
        effectsWindow.showBrowser(pair: pair, replacing: slotID)
    }

    func updateSlot(_ id: UUID, in pair: Int, _ change: (inout EffectSlot) -> Void) {
        updateChain(for: pair) { chain in
            guard let index = chain.firstIndex(where: { $0.id == id }) else { return }
            change(&chain[index])
        }
    }

    /// Dry/wet of a slot (0 … 1).
    func setWet(_ wet: Double, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { $0.wet = min(max(wet, 0), 1) }
    }

    /// Gain staging of a slot, in dB.
    func setGain(input: Double? = nil, output: Double? = nil, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            if let input { slot.inputGain = min(max(input, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound) }
            if let output { slot.outputGain = min(max(output, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound) }
        }
    }

    /// Opens an effect: plugins with graphics in their own window, everything else in the
    /// effects editor with the effect selected.
    func openEffect(_ slotID: UUID, in pair: Int) {
        if jsfxInfo(slotID)?.hasGraphics == true || isRunningAudioUnit(slotID) || clapHasWindow(slotID) {
            openJSFXGraphics(slotID)
        } else {
            showEffectsEditor(pair: pair, slot: slotID)
        }
    }

    /// The effect the menu's "one plugin" view shows for a pair (the first, if none was chosen).
    func menuSlot(for pair: Int) -> EffectSlot? {
        let chain = chain(for: pair)
        let selected = menuSelectedSlots[selectedUID]?[String(pair)].flatMap(UUID.init(uuidString:))
        return chain.first { $0.id == selected } ?? chain.first
    }

    /// Shows the previous (`-1`) or next (`+1`) effect of the pair in the menu, wrapping around.
    func stepMenuSlot(for pair: Int, by step: Int) {
        let chain = chain(for: pair)
        guard !chain.isEmpty else { return }
        let index = chain.firstIndex { $0.id == menuSlot(for: pair)?.id } ?? 0
        menuSelectedSlots[selectedUID, default: [:]][String(pair)] = chain[(index + step + chain.count) % chain.count].id.uuidString
    }

    /// Title of a plugin window: plugin name, the outputs it is on, and its place in the chain.
    func pluginWindowTitle(_ slotID: UUID) -> String {
        let name = jsfxInfo(slotID)?.name ?? locateSlot(slotID).map { slotName($0.slot) } ?? "JSFX"
        guard let found = locateSlot(slotID),
              let index = chain(for: found.pair).firstIndex(where: { $0.id == slotID }) else { return name }
        let count = chain(for: found.pair).count
        return String(localized: "\(name) — Outputs \(pairLabel(found.pair)) · Plugin \(index + 1) of \(count)")
    }

    /// The pair (or a mix source's chain, see `sourceChain`) and the slot with this ID on the
    /// selected device.
    func locateSlot(_ slotID: UUID) -> (pair: Int, slot: EffectSlot)? {
        for pair in pairEffects.indices {
            if let slot = pairEffects[pair].first(where: { $0.id == slotID }) { return (pair, slot) }
        }
        for (index, source) in mixSources.enumerated() {
            if let slot = sourceChainEntry(source.chainKey).effects.first(where: { $0.id == slotID }) { return (sourceChain(index), slot) }
        }
        for index in mixChainIndices {
            if let slot = chain(for: index).first(where: { $0.id == slotID }) { return (index, slot) }
        }
        return nil
    }

    // MARK: Input mixes

    /// The mix sources' chains are addressed like pairs, from here on (the engine's index).
    static let sourceChainBase = EffectEngine.sourceChainBase

    /// The chain index ("pair") of mix source `index` (in `mixSources`).
    func sourceChain(_ index: Int) -> Int { Self.sourceChainBase + index }

    /// The chain index of a mix's source.
    func sourceChain(of source: MixSource) -> Int? {
        mixSources.firstIndex { $0.chainKey == source.chainKey }.map { sourceChain($0) }
    }

    /// The chains a source in a mix can run through: its shared one, the other chains of the
    /// same source (by the mixes that use them), and a new one of its own.
    func chainChoices(for source: MixSource) -> [(key: String?, title: String)] {
        let own = Set(engineMixes.flatMap(\.sources).filter { $0.kind.key == source.kind.key && $0.chain != nil }.compactMap(\.chain))
        let others = own.sorted().map { key -> (key: String?, title: String) in
            (key, String(localized: "Chain of \(mixNames(using: key))"))
        }
        return [(nil, String(localized: "Shared chain"))] + others
    }

    /// The mixes whose sources run through a chain, by name.
    func mixNames(using chainKey: String) -> String {
        let names = inputMixes.enumerated().filter { $0.element.sources.contains { $0.chainKey == chainKey } }
            .map { mixName($0.offset) }
        return names.joined(separator: ", ")
    }

    /// Lets a source in a mix run through another chain (`nil`: the shared one; `newOwn`: a
    /// new, empty one for this mix).
    func setChain(_ key: String?, newOwn: Bool = false, for source: UUID, in mix: UUID) {
        updateSource(source, in: mix) { source in
            source.chain = newOwn ? MixSource.newChainKey(for: source.kind) : key
        }
    }

    /// The mix source whose chain this is, if it is one.
    func sourceIndex(ofChain pair: Int) -> Int? {
        let index = pair - Self.sourceChainBase
        return index >= 0 && index < mixSources.count ? index : nil
    }

    // MARK: Mixes' chains

    /// The input mixes' chains are addressed like pairs, from here on (index = the mix's place
    /// in `inputMixes`); the stereo mix's is `stereoMixChain`.
    static let mixChainBase = EffectEngine.mixChainBase
    static let stereoMixChain = mixChainBase + EffectEngine.mainMix

    /// The key of a mix's chain among `sourceChains` (where it is kept, like a source's).
    static func mixChainKey(_ mixID: UUID) -> String { "mix:" + mixID.uuidString }

    /// The chain index of a mix (the stereo mix included).
    func mixChain(of mixID: UUID) -> Int? {
        if mixID == stereoMix.id { return Self.stereoMixChain }
        return inputMixes.firstIndex { $0.id == mixID }.map { Self.mixChainBase + $0 }
    }

    /// The mix whose chain this is, if it is one.
    func mix(ofChain index: Int) -> InputMix? {
        if index == Self.stereoMixChain { return stereoMix }
        let m = index - Self.mixChainBase
        return m >= 0 && m < inputMixes.count && m < EffectEngine.maxMixes ? inputMixes[m] : nil
    }

    /// The chain indices of all mixes (the input mixes', then the stereo mix's).
    var mixChainIndices: [Int] {
        (0..<min(inputMixes.count, EffectEngine.maxMixes)).map { Self.mixChainBase + $0 } + [Self.stereoMixChain]
    }

    /// The key a chain is kept under in `sourceChains`: a mix source's, or a mix's.
    func chainKey(ofChain index: Int) -> String? {
        if let source = sourceIndex(ofChain: index) { return mixSources[source].chainKey }
        return mix(ofChain: index).map { Self.mixChainKey($0.id) }
    }

    func sourceChainEntry(_ key: String) -> SourceChain {
        sourceChains.first { $0.key == key } ?? SourceChain(key: key)
    }

    private func updateSourceChain(_ key: String, _ change: (inout SourceChain) -> Void) {
        if let index = sourceChains.firstIndex(where: { $0.key == key }) {
            change(&sourceChains[index])
        } else {
            var chain = SourceChain(key: key)
            change(&chain)
            sourceChains.append(chain)
        }
    }

    /// The chains the effects window offers: the pairs', then the mix sources'.
    var editorPairs: [Int] {
        chainPairs + mixSources.indices.map { sourceChain($0) } + mixChainIndices
    }

    /// A mix source's name: the application's, or the input's.
    func sourceName(_ kind: MixSource.Kind) -> String {
        let names = inputNames
        func input(_ channel: Int) -> String {
            channel < names.count ? names[channel] : String(localized: "Input \(channel + 1)")
        }
        switch kind {
        case .app(_, let name): return name
        case .input(let channel): return input(channel)
        case .inputPair(let first): return "\(input(first)) + \(input(first + 1))"
        case .device(_, let name): return name
        case .others: return String(localized: "Everything else")
        }
    }

    // MARK: Routing of the mixes (menu bar and mixer show the same)

    /// The input mixes (indices) that play on a pair.
    func mixes(onPair pair: Int) -> [Int] {
        inputMixes.indices.filter { inputMixes[$0].outputPairs.contains(pair) }
    }

    /// Lets an input mix play on a pair (through the pair's chain, with what it plays) or not.
    func setMix(_ index: Int, onPair pair: Int, _ on: Bool) {
        guard index < inputMixes.count else { return }
        updateMix(inputMixes[index].id) { mix in
            if on {
                if !mix.outputPairs.contains(pair) { mix.outputPairs = (mix.outputPairs + [pair]).sorted() }
            } else {
                mix.outputPairs.removeAll { $0 == pair }
                mix.pairRoutes[String(pair)] = nil
            }
        }
    }

    /// An input mix's points on a pair (see `InputMix.RouteBit`; 0: off the pair).
    func setMixRoutes(_ index: Int, onPair pair: Int, _ bits: Int) {
        guard index < inputMixes.count else { return }
        updateMix(inputMixes[index].id) { $0.setRoutes(bits, onPair: pair) }
    }

    /// Whether a pair plays the Mac's mix (L, R or L+R on one of its channels).
    func playsMainMix(onPair pair: Int) -> Bool {
        [2 * pair, 2 * pair + 1].contains { channel in
            channel < channelCount && [ChannelSource.left, .right, .mono].contains(source(for: channel))
        }
    }

    /// The Mac's mix on a pair (L/R; L+R on a single last channel) or off it.
    func setMainMix(onPair pair: Int, _ on: Bool) {
        let left = 2 * pair
        let right = left + 1
        guard left < channelCount else { return }
        if right < channelCount {
            setSource(on ? .left : .off, for: left)
            setSource(on ? .right : .off, for: right)
        } else {
            setSource(on ? .mono : .off, for: left)
        }
    }

    /// A mix's name (as in the routing).
    func mixName(_ index: Int) -> String {
        guard index < inputMixes.count else { return String(localized: "Mix \(index + 1)") }
        return displayName(ofMix: inputMixes[index].id)
    }

    /// The mixes in the mixer's order.
    var mixerOrder: [UUID] { inputMixes.map(\.id) }

    /// A mix's name: its own, or "Mix n" by its place in the mixer.
    func displayName(ofMix id: UUID) -> String {
        let mix = id == stereoMix.id ? stereoMix : inputMixes.first { $0.id == id }
        let name = mix?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if Self.hasOwnName(name, stereo: id == stereoMix.id) { return name }
        return String(localized: "Mix \((mixerOrder.firstIndex(of: id) ?? 0) + 1)")
    }

    /// Whether a mix's name is its own: not empty, not "Mix n" (mixes were given that once; the
    /// number is their place now), not the stereo mix's name of old.
    static func hasOwnName(_ name: String, stereo: Bool) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || (stereo && name == "Stereo mix") { return false }
        return name.range(of: #"^Mix \d+$"#, options: .regularExpression) == nil
    }

    /// The main mix's name (the mix applications without a rule arrive in).
    var mainMixName: String { displayName(ofMix: defaultMix) }

    /// The mixes in a new order.
    private func setMixerOrder(_ ids: [UUID]) {
        let mixes = ids.compactMap { id in inputMixes.first { $0.id == id } }
        if mixes.map(\.id) != inputMixes.map(\.id) { inputMixes = mixes }
    }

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

    /// The mix for new applications docked on the mixer's left (else among the other mixes).
    var mixerDocksDefaultMix: Bool = UserDefaults.standard.object(forKey: "mixerDocksDefaultMix") as? Bool ?? true {
        didSet { defaults.set(mixerDocksDefaultMix, forKey: "mixerDocksDefaultMix") }
    }

    /// The mix new applications go to (the stereo mix when the one chosen is gone).
    var defaultMix: UUID {
        defaultMixID.flatMap { id in inputMixes.contains { $0.id == id } ? id : nil } ?? inputMixes.first?.id ?? stereoMix.id
    }

    // MARK: The main mix

    /// Whether the mixes are loaded (the main mix is set up from then on).
    private var mixesLoaded = false
    private var ensuringMainMix = false

    /// The main mix – a mix like the others, which applications without a rule arrive in and
    /// which plays everything else (what plays in no mix of its own: the "Everything else"
    /// source). It took the place of the stereo mix: what that had (its sources, chain, routing,
    /// volume) goes to the main mix once. There is always one mix at least.
    func ensureMainMix() {
        guard mixesLoaded, !ensuringMainMix else { return }
        ensuringMainMix = true
        defer { ensuringMainMix = false }
        if inputMixes.isEmpty { inputMixes = [InputMix(name: "")] }
        let main = defaultMix
        if !defaults.bool(forKey: "stereoMixMovedToMainMix") {
            defaults.set(true, forKey: "stereoMixMovedToMainMix")
            moveStereoMix(into: main)
        }
        // Sources the stereo mix still has (e.g. from a scene of before): to the main mix.
        if !stereoMix.sources.isEmpty {
            let moved = stereoMix.sources
            stereoMix.sources = []
            updateMix(main) { mix in
                for var source in moved where !mix.sources.contains(where: { $0.kind.key == source.kind.key }) {
                    source.staysInMainMix = false
                    mix.sources.append(source)
                }
            }
        }
        moveStereoRoutes(into: main)
        // What plays in no mix of its own plays in the main mix (as it is: no strip of its own,
        // unity gain), there only.
        let others: MixSource? = nil
        for mix in inputMixes where mix.id != main && mix.sources.contains(where: { $0.kind == .others }) {
            updateMix(mix.id) { $0.sources.removeAll { $0.kind == .others } }
        }
        if let index = inputMixes.firstIndex(where: { $0.id == main }) {
            let current = inputMixes[index].sources.first { $0.kind == .others }
            // As it is: no level, pan, mute or chain of its own.
            if current == nil || current?.gainDB != 0 || current?.pan != 0 || current?.muted == true || current?.solo == true || current?.chain != nil {
                updateMix(main) { mix in
                    mix.sources.removeAll { $0.kind == .others }
                    mix.sources.insert(others ?? MixSource(id: current?.id ?? UUID(), kind: .others), at: 0)
                }
            }
        }
    }

    /// The stereo mix's name, volume, pan, mute, sources and chain to the main mix (once).
    private func moveStereoMix(into main: UUID) {
        let chainOld = Self.mixChainKey(stereoMix.id)
        let chainNew = Self.mixChainKey(main)
        updateMix(main) { mix in
            if !Self.hasOwnName(mix.name, stereo: false), Self.hasOwnName(stereoMix.name, stereo: true) { mix.name = stereoMix.name }
            if mix.volumeDB == 0 { mix.volumeDB = mainMixVolumeDB }
            if mix.pan == 0 { mix.pan = mainMixPan }
            mix.muted = mix.muted || mainMixMuted
        }
        // Its chain, unless the main mix has one already.
        if sourceChains.contains(where: { $0.key == chainOld && !$0.effects.isEmpty }),
           !sourceChains.contains(where: { $0.key == chainNew && !$0.effects.isEmpty }) {
            var chains = sourceChains.filter { $0.key != chainNew }
            if let index = chains.firstIndex(where: { $0.key == chainOld }) { chains[index].key = chainNew }
            sourceChains = chains
        }
        mainMixVolumeDB = 0
        mainMixMuted = false
        mainMixPan = 0
    }

    /// Output channels that played the stereo mix (L, R, L+R): the main mix plays there now, the
    /// same sides; the channels themselves go off.
    private func moveStereoRoutes(into main: UUID) {
        let stereo: Set<ChannelSource> = [.left, .right, .mono]
        guard routes.contains(where: { stereo.contains($0) }) else { return }
        var changed = routes
        for pair in 0..<pairCount {
            let left = 2 * pair
            let right = left + 1
            var bits = 0
            func add(_ source: ChannelSource, toRight: Bool) {
                switch source {
                case .left: bits |= toRight ? InputMix.RouteBit.leftToRight : InputMix.RouteBit.leftToLeft
                case .right: bits |= toRight ? InputMix.RouteBit.rightToRight : InputMix.RouteBit.rightToLeft
                case .mono:
                    bits |= toRight ? InputMix.RouteBit.leftToRight | InputMix.RouteBit.rightToRight
                                    : InputMix.RouteBit.leftToLeft | InputMix.RouteBit.rightToLeft
                default: break
                }
            }
            if left < routes.count { add(routes[left], toRight: false) }
            if right < routes.count { add(routes[right], toRight: true) }
            guard bits != 0 else { continue }
            updateMix(main) { mix in mix.setRoutes(mix.routes(onPair: pair) | bits, onPair: pair) }
            for channel in [left, right] where channel < changed.count && stereo.contains(changed[channel]) { changed[channel] = .off }
        }
        if changed != routes { routes = changed }
    }

    private func launchKey(_ bundleID: String) -> String {
        let pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.processIdentifier ?? 0
        return "default:\(bundleID)#\(pid)"
    }


    /// Applications that started playing (in no mix, without a rule) go to the default mix –
    /// once per launch (taken out there, they stay in the stereo mix).
    func routeNewApps() {
        let target = defaultMix
        guard inputMixes.contains(where: { $0.id == target }) else { return }
        let ruled = Set(appRules.filter(\.enabled).map(\.bundleID))
        let configured = Set(stereoMix.sources.map(\.id))
        for source in appsInNoMix() where !configured.contains(source.id) {
            guard case .app(let bundleID, let name) = source.kind, !ruled.contains(bundleID) else { continue }
            let launch = launchKey(bundleID)
            guard !appliedRuleLaunches.contains(launch) else { continue }
            appliedRuleLaunches.insert(launch)
            addSource(.app(bundleID: bundleID, name: name), to: target)
        }
    }

    /// Every change of a mix goes through here (names without spaces at their ends).
    func updateMix(_ id: UUID, _ change: (inout InputMix) -> Void) {
        if id == stereoMix.id {
            var mix = stereoMix
            change(&mix)
            stereoMix = mix
            return
        }
        guard let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        var mix = inputMixes[index]
        change(&mix)
        mix.sources = Array(mix.sources.prefix(InputMix.maxSources))
        inputMixes[index] = mix
    }

    @discardableResult
    func addMix() -> UUID? {
        guard inputMixes.count < InputMix.maxMixes else { return nil }
        // No name of its own: "Mix n" by its place in the mixer.
        let mix = InputMix(name: "")
        inputMixes.append(mix)
        return mix.id
    }

    func removeMix(_ id: UUID) {
        // The last mix stays (there is always a main mix).
        guard inputMixes.count > 1, let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        // Routes that played this mix go off; later mixes move up one place.
        let shifted = routes.map { source -> ChannelSource in
            guard let side = source.mixSide else { return source }
            if side.index == index { return .off }
            return side.index > index ? .mix(side.index - 1, right: side.right) : source
        }
        if shifted != routes { routes = shifted }
        // The sources' chains stay (for when a source is added again).
        inputMixes.remove(at: index)
    }

    func addSource(_ kind: MixSource.Kind, to mix: UUID) {
        updateMix(mix) { mix in
            guard !mix.sources.contains(where: { $0.kind.key == kind.key }) else { return }
            mix.sources.append(MixSource(kind: kind))
        }
        if case .app = kind { return }
        checkInputAccess()
    }

    /// The mixes a source (by `MixSource.Kind.key`) is in.
    func mixes(containing key: String) -> [UUID] {
        inputMixes.filter { $0.sources.contains { $0.kind.key == key } }.map(\.id)
    }

    /// A source also in another mix: a strip of its own there (its level, pan, mute), the same
    /// effect chain (it runs once). It stays where it is.
    func copySource(_ source: MixSource, to target: UUID) {
        guard source.kind != .others else { return }
        var copy = source
        copy.id = UUID()
        copy.solo = false
        updateMix(target) { mix in
            guard !mix.sources.contains(where: { $0.kind.key == source.kind.key }) else { return }
            mix.sources.append(copy)
        }
    }

    /// Links a source's fader with the same source's linked faders in other mixes (or unlinks
    /// it). Linked, it takes their level.
    func setGainLinked(_ linked: Bool, source: UUID, in mix: UUID) {
        let key = (inputMixes + [stereoMix]).first { $0.id == mix }?.sources.first { $0.id == source }?.kind.key
        let level = key.flatMap { key in
            (inputMixes + [stereoMix]).flatMap(\.sources).first { $0.kind.key == key && $0.linkedGain && $0.id != source }?.gainDB
        }
        updateSource(source, in: mix) { source in
            source.linkedGain = linked
            if linked, let level { source.gainDB = level }
        }
    }

    func updateSource(_ source: UUID, in mix: UUID, _ change: (inout MixSource) -> Void) {
        // A stereo mix application without settings yet: it gets them now (and is captured on
        // its own from now on).
        if mix == stereoMix.id, !stereoMix.sources.contains(where: { $0.id == source }),
           let shown = appsInNoMix().first(where: { $0.id == source }) {
            stereoMix.sources.append(shown)
        }
        var changed: MixSource?
        var before: MixSource?
        updateMix(mix) { mix in
            guard let index = mix.sources.firstIndex(where: { $0.id == source }) else { return }
            before = mix.sources[index]
            change(&mix.sources[index])
            changed = mix.sources[index]
        }
        // A linked fader moves the same source's linked faders in the other mixes.
        if let changed, let before, changed.linkedGain, changed.gainDB != before.gainDB {
            for other in (inputMixes + [stereoMix]) where other.id != mix {
                guard other.sources.contains(where: { $0.kind.key == changed.kind.key && $0.linkedGain && $0.gainDB != changed.gainDB }) else { continue }
                updateMix(other.id) { other in
                    for index in other.sources.indices where other.sources[index].kind.key == changed.kind.key && other.sources[index].linkedGain {
                        other.sources[index].gainDB = changed.gainDB
                    }
                }
            }
        }
    }

    /// The applications playing now that are in no mix (they play in "Everything else" of the
    /// main mix), each with an ID that stays the same per application.
    func appsInNoMix() -> [MixSource] {
        // Playing to the output that is captured (not only to a MasterChain device, as a browser
        // whose tabs all play there). (Capturing every interface: wherever they play.)
        let captured: String? = capturesAllDevices ? nil : (captureDevice?.uid ?? CA.defaultOutputDeviceUID())
        let playing = CA.audioProcessInfos().filter { process in
            process.playing && (process.outputDevices.isEmpty || captured.map { process.outputDevices.contains($0) } ?? true)
        }.map(\.bundleID)
        let inMixes = Set(InputMixStorage.capturedApps(inputMixes))
        return runningApps().filter { app in
            !inMixes.contains(app.bundleID) && playing.contains { InputMixStorage.process($0, belongsTo: app.bundleID) }
        }
        .map { app in MixSource(id: Self.stableID(app.bundleID), kind: .app(bundleID: app.bundleID, name: app.name)) }
    }

    /// Whether a source is a MasterChain (or other) device nothing plays to now – no other
    /// application does output on it (the mixer hides its strip then).
    func isIdleDevice(_ kind: MixSource.Kind) -> Bool {
        guard case .device(let uid, _) = kind else { return false }
        let now = Date()
        if now.timeIntervalSince(processesRead.time) > 1 {
            processesRead = (now, CA.audioProcessInfos().filter(\.playing))
        }
        let own = getpid()
        if processesRead.processes.contains(where: { $0.pid != own && $0.outputDevices.contains(uid) }) { return false }
        // Core Audio doesn't always name the device a process plays to (an aggregate's sub-device
        // instead): what MasterChain hears on it counts too, for a few seconds.
        let peaks = router.takeCaptureMeters("device:\(uid)")
        if max(peaks.left, peaks.right) > 0.0001 { deviceLastHeard[uid] = now }
        return now.timeIntervalSince(deviceLastHeard[uid] ?? .distantPast) > 5
    }

    /// When a MasterChain device's capture last had a level (see `isIdleDevice`).
    @ObservationIgnored private var deviceLastHeard: [String: Date] = [:]

    /// The processes that play, read at most once a second (for all strips together).
    @ObservationIgnored private var processesRead: (time: Date, processes: [CA.AudioProcessInfo]) = (.distantPast, [])

    /// An ID derived from a text (the same every time).
    private static func stableID(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Opens the effect chain of a mix's source in the effects window (a stereo mix
    /// application gets its settings for that first).
    func openSourceChain(_ source: MixSource, in mix: UUID) {
        if mix == stereoMix.id, !stereoMix.sources.contains(where: { $0.id == source.id }) {
            stereoMix.sources.append(source)
        }
        if let chain = sourceChain(of: source) { showEffectsEditor(pair: chain) }
    }

    func removeSource(_ source: UUID, from mix: UUID) {
        updateMix(mix) { $0.sources.removeAll { $0.id == source } }
    }

    /// Moves a source from one mix to another (with its level, pan and chain); into the
    /// stereo mix (`stereoMix.id`): out of the mix – an application then plays in the stereo mix
    /// again (with these settings), an input no more. Into a mix that has it already: only taken
    /// out of the first.
    func moveSource(_ source: UUID, from mix: UUID, to target: UUID) {
        guard target != mix else { return }
        let fromStereo = mix == stereoMix.id
        let moved = fromStereo
            ? (stereoMix.sources.first { $0.id == source } ?? appsInNoMix().first { $0.id == source })
            : inputMixes.first { $0.id == mix }?.sources.first { $0.id == source }
        guard let moved else { return }
        var mixes = inputMixes
        var stereo = stereoMix
        if fromStereo {
            stereo.sources.removeAll { $0.id == source }
        } else if let from = mixes.firstIndex(where: { $0.id == mix }) {
            mixes[from].sources.removeAll { $0.id == source }
        }
        if target == stereo.id {
            // Into the stereo mix: an application with its settings, a device or input too
            // (it then plays in the stereo mix).
            stereo.sources.removeAll { $0.kind.key == moved.kind.key }
            stereo.sources.append(moved)
        } else if let to = mixes.firstIndex(where: { $0.id == target }),
                  !mixes[to].sources.contains(where: { $0.kind.key == moved.kind.key }), mixes[to].sources.count < InputMix.maxSources {
            mixes[to].sources.append(moved)
        }
        changeMixes {
            stereoMix = stereo
            inputMixes = mixes
        }
    }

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

    /// A drop in the mixer: on a mix (`target`), or on the stereo mix (nil). Returns whether it
    /// did something.
    @discardableResult
    func dropInMixer(_ items: [String], on target: UUID?) -> Bool {
        let target = target ?? defaultMix
        // A mix dragged by its strip's top: before the mix it is dropped on.
        if let item = items.first(where: { $0.hasPrefix(Self.mixDragPrefix) }),
           let moved = UUID(uuidString: String(item.dropFirst(Self.mixDragPrefix.count))) {
            moveMix(moved, before: target)
            return true
        }
        // ⌘ held while dropping: the source gets a strip there as well (it stays where it was).
        let duplicates = NSEvent.modifierFlags.contains(.command)
        var done = false
        for item in items {
            switch MixerDrag(item) {
            case .source(let mix, let source):
                guard mix != target else { continue }
                if duplicates, let found = inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == source }) {
                    copySource(found, to: target)
                } else {
                    moveSource(source, from: mix, to: target)
                }
                done = true
            case .app(let bundleID, let name):
                addSource(.app(bundleID: bundleID, name: name), to: target)
                done = true
            case nil:
                continue
            }
        }
        return done
    }

    /// Meter levels of the input mixes as shown: peaks falling by 20 dB/s.
    @ObservationIgnored private var mixMeterLevels: [String: (left: Float, right: Float, time: Date)] = [:]

    /// An input mix's meter levels (left, right; linear), for the meters (called per frame).
    func mixMeters(_ index: Int) -> (left: Float, right: Float) {
        falling(router.takeMixMeters(index), key: "mix-\(index)")
    }

    /// A mix's source's level after its chain (left, right; linear), for the meters. Sources
    /// sharing a chain share it: read by one meter per mix (`mix`), each falling on its own.
    func sourceMeters(_ source: MixSource, in mix: UUID) -> (left: Float, right: Float) {
        guard let index = mixSources.firstIndex(where: { $0.chainKey == source.chainKey }) else {
            // A stereo mix application without settings of its own: as listened to.
            guard let bundleID = source.bundleID else { return (0, 0) }
            return falling(router.takeCaptureMeters("listen:\(bundleID)"), key: "listen-\(bundleID)")
        }
        // The engine's peaks reset when read: meters of other mixes in the same frame reuse them.
        let key = source.chainKey
        let now = Date()
        let peaks: (left: Float, right: Float)
        if let cached = sourcePeaks[key], now.timeIntervalSince(cached.time) < 0.02 {
            peaks = (cached.left, cached.right)
        } else {
            peaks = router.takeSourceMeters(index)
            sourcePeaks[key] = (peaks.left, peaks.right, now)
        }
        return falling(peaks, key: "source-\(mix)-\(key)")
    }

    /// Mix sources' last peaks (shared by the meters of all mixes they are in).
    @ObservationIgnored private var sourcePeaks: [String: (left: Float, right: Float, time: Date)] = [:]

    /// Peaks as meters show them: falling by 20 dB/s. (Each meter is read by one view.)
    /// The output channels' peaks, taken once for all strips (the engine resets them when read).
    @ObservationIgnored private var channelPeaks: (peaks: [Float], time: Date) = ([], .distantPast)

    /// An output pair's meter levels (left, right; linear, after its volume), for the meters.
    func outputMeters(_ pair: Int) -> (left: Float, right: Float) {
        let now = Date()
        if now.timeIntervalSince(channelPeaks.time) > 0.015 {
            channelPeaks = (router.takeChannelMeters(), now)
        }
        let peaks = channelPeaks.peaks
        let left = 2 * pair < peaks.count ? peaks[2 * pair] : 0
        let right = 2 * pair + 1 < peaks.count ? peaks[2 * pair + 1] : left
        return falling((left, right), key: "out-\(pair)")
    }

    /// Output strips in the mixer (each output pair: its chain, volume, mute, meters).
    var mixerShowsOutputs: Bool = UserDefaults.standard.bool(forKey: "mixerShowsOutputs") {
        didSet { defaults.set(mixerShowsOutputs, forKey: "mixerShowsOutputs") }
    }

    /// A mix one place to the left (-1) or right (+1) in the mixer (and in every list of mixes);
    /// the stereo mix too.
    func moveMix(_ id: UUID, by step: Int) {
        var ids = mixerOrder
        guard let index = ids.firstIndex(of: id) else { return }
        let target = index + step
        guard target >= 0, target < ids.count else { return }
        ids.swapAt(index, target)
        setMixerOrder(ids)
    }

    /// A mix put before another one (nil: at the end).
    func moveMix(_ id: UUID, before other: UUID?) {
        var ids = mixerOrder
        guard id != other, let index = ids.firstIndex(of: id) else { return }
        ids.remove(at: index)
        let target = other.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex
        ids.insert(id, at: target)
        setMixerOrder(ids)
    }

    static let mixDragPrefix = "masterchain-mix:"

    private func falling(_ peaks: (left: Float, right: Float), key: String) -> (left: Float, right: Float) {
        let now = Date()
        let last = mixMeterLevels[key] ?? (0, 0, now)
        let fall = Float(pow(10, -20 * min(now.timeIntervalSince(last.time), 1) / 20))
        let levels = (left: max(peaks.left, last.left * fall), right: max(peaks.right, last.right * fall))
        mixMeterLevels[key] = (levels.left, levels.right, now)
        return levels
    }

    /// Applications that are running now and can be added to a mix (regular apps, not
    /// MasterChain), by name.
    func runningApps() -> [(bundleID: String, name: String)] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isAppRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// The application's icon (also when it isn't running).
    func appIcon(_ bundleID: String) -> NSImage? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let icon = app.icon { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Makes the MasterChain devices other applications (browser tabs) can play to, on the
    /// selected interface.
    func createMasterChainDevices() {
        guard let interface = selectedDevice?.uid else {
            errorMessage = String(localized: "Please select an output device.")
            return
        }
        // The interface behind MasterChain's outputs (their clock interface).
        let hardware = StereoRouter.subDevices(of: interface)?.main ?? interface
        if let error = MasterChainDevices.create(on: hardware) { errorMessage = error }
        refreshDevices()
    }

    /// Removes the MasterChain devices and makes them anew on the selected interface (same
    /// UIDs and names): for a device that misbehaves. Applications playing to them stop.
    func recreateMasterChainDevices() {
        MasterChainDevices.remove()
        createMasterChainDevices()
        if isRunning, InputMixStorage.captures(engineMixes).contains(where: { $0.hasPrefix("device:") }) {
            scheduleRestart(reason: "MasterChain devices made anew")
        }
    }

    /// Adds a MasterChain device to the standard ones (Tab 5, 6, …), on the selected interface.
    func addMasterChainDevice() {
        guard let interface = selectedDevice?.uid else {
            errorMessage = String(localized: "Please select an output device.")
            return
        }
        if let error = MasterChainDevices.add(on: StereoRouter.subDevices(of: interface)?.main ?? interface) { errorMessage = error }
        refreshDevices()
    }

    /// Removes an added MasterChain device. Mixes keep its source (silent until a device with
    /// that UID is there again).
    func removeMasterChainDevice(_ uid: String) {
        MasterChainDevices.removeAdded(uid)
        refreshDevices()
        if isRunning, InputMixStorage.captures(engineMixes).contains("device:\(uid)") {
            scheduleRestart(reason: "MasterChain device removed")
        }
    }

    /// Renames a MasterChain device (empty: its default name); the mixes' sources follow.
    func renameMasterChainDevice(_ uid: String, to name: String) {
        let result = MasterChainDevices.rename(uid, to: name)
        if let error = result.error { errorMessage = error }
        let newName = MasterChainDevices.existing().first { $0.uid == uid }?.name ?? name
        func renamed(_ mix: InputMix) -> InputMix {
            var mix = mix
            for index in mix.sources.indices {
                if case .device(let deviceUID, _) = mix.sources[index].kind, deviceUID == uid {
                    mix.sources[index].kind = .device(uid: uid, name: newName)
                }
            }
            return mix
        }
        inputMixes = inputMixes.map(renamed)
        stereoMix = renamed(stereoMix)
        refreshDevices()
        // Renamed in place: nothing else changes. Made anew (another device for Core Audio,
        // the same UID): its taps take it again live – audio is set up anew only if Core Audio
        // doesn't take that.
        if result.madeAnew, isRunning, !router.retapDevice(uid) {
            scheduleRestart(reason: "MasterChain device renamed")
        }
    }

    /// Diagnosis: a capture's level after its chain (left, right; linear).
    func captureLevel(_ key: String) -> (Float, Float) {
        guard let source = mixSources.first(where: { $0.kind.key == key }) else { return (0, 0) }
        let probe = MixSource(kind: source.kind, chain: source.chainKey == source.kind.key ? nil : source.chainKey)
        let levels = sourceMeters(probe, in: Self.diagnosisMix)
        return (levels.left, levels.right)
    }

    private static let diagnosisMix = UUID()

    /// Diagnosis of the captures (see `StereoRouter.captureDiagnosis`).
    func captureDiagnosis() -> (inputChannels: Int, mainTapChannels: Int, captureChannels: Int, captures: [StereoRouter.CaptureInfo],
                                layoutVerified: Bool?) {
        router.captureDiagnosis()
    }

    /// Widths of the mixer's strips the user changed (by key: "source-<id>", "mix-<id>",
    /// "stereo"), kept across launches.
    private(set) var mixerStripWidths: [String: Double] =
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
    private static let faderControlsHeight: CGFloat = 68

    /// A fader's height in a panel of this height at this share (at least 120 points).
    static func mixerFaderHeight(panel: CGFloat, share: Double) -> CGFloat {
        let share = min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
        // Low panels (the overview's mixer) get short faders rather than strips cut at the bottom.
        return max(40, panel * CGFloat(share) - faderControlsHeight)
    }

    /// The share that gives a fader this height in a panel of this height.
    static func mixerFaderShare(height: CGFloat, panel: CGFloat) -> Double {
        guard panel > 0 else { return defaultMixerFaderShare }
        let share = Double((height + faderControlsHeight) / panel)
        return min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
    }

    /// A strip's width: the one it was given, or `default`.
    func mixerStripWidth(_ key: String, default width: CGFloat) -> CGFloat {
        mixerStripWidths[key].map { CGFloat($0) } ?? width
    }

    /// A strip's width (nil: its usual one).
    func setMixerStripWidth(_ width: Double?, for key: String) {
        mixerStripWidths[key] = width
    }

    func resetMixerStripWidths() {
        mixerStripWidths = [:]
    }

    /// Plugin views hidden in the mixer, per effect and strip ("<source or mix id>/<slot id>").
    private(set) var mixerHiddenViews: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "mixerHiddenViews") ?? []) {
        didSet { defaults.set(mixerHiddenViews.sorted(), forKey: "mixerHiddenViews") }
    }

    /// The latency (frames) each effect's dry signal was last given.
    private var appliedLatencies: [UUID: Int] = [:]
    @ObservationIgnored private var latencyTimer: Timer?

    /// An effect whose latency changed since: its dry signal follows at once – after a chain
    /// rebuild when it had none before (the delay line is made then).
    private func followLatencies() {
        guard isRunning else { return }
        // Only effects that are blended with their dry signal: at 100 % wet the latency
        // doesn't matter (and a change of dry/wet sets the chains up anew anyway).
        let blended = Set((pairEffects + sourceChains.map(\.effects)).flatMap { $0 }.filter { $0.wet < 1 && !$0.bypassed }.map(\.id))
        guard !blended.isEmpty else { return }
        let rate = router.sampleRate
        var rebuild = false
        for (id, node) in effectNodes where blended.contains(id) {
            let latency = node.latencyFrames(sampleRate: rate)
            let before = appliedLatencies[id] ?? 0
            guard latency != before else { continue }
            node.setLatency(latency)
            appliedLatencies[id] = latency
            if before == 0, latency > 0 { rebuild = true }
        }
        if rebuild { pushEffects() }
    }

    /// Every plugin view in the mixer shown again.
    func resetMixerViews() {
        mixerHiddenViews = []
    }

    /// Whether an effect's small view is shown in a mixer strip (it is unless hidden there).
    func showsMixerView(_ slotID: UUID, in strip: UUID) -> Bool {
        !mixerHiddenViews.contains("\(strip.uuidString)/\(slotID.uuidString)")
    }

    func setShowsMixerView(_ shown: Bool, _ slotID: UUID, in strip: UUID) {
        let key = "\(strip.uuidString)/\(slotID.uuidString)"
        if shown { mixerHiddenViews.remove(key) } else { mixerHiddenViews.insert(key) }
    }

    /// Whether an effect has a small view for the mixer: the EQ's curve, a JSFX plugin's
    /// graphics, an Audio Unit's interface (not with "Reduce graphics load").
    func hasMixerView(_ slot: EffectSlot) -> Bool {
        switch slot.kind {
        case .eq(let profileID): return eqProfile(profileID) != nil
        case .jsfx:
            #if JSFX_GRAPHICS
            return jsfxInfo(slot.id)?.hasGraphics == true
            #else
            return false
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
            return audioUnit(slot.id) != nil && !reduceGraphics
            #else
            return false
            #endif
        case .clap:
            return clapHasWindow(slot.id) && !reduceGraphics
        }
    }

    let mixerWindow = InputMixerWindow()

    // MARK: Rules for applications (see AppRules.swift)

    /// What MasterChain does with applications on its own (leave out, into a mix with a chain).
    var appRules: [AppRule] = RouterModel.loadAppRules() {
        didSet { appRulesChanged() }
    }
    /// Launches (bundle ID # process ID) a rule already acted on.
    @ObservationIgnored var appliedRuleLaunches: Set<String> = []
    @ObservationIgnored var appRulesTimer: Timer?

    let rulesWindow = AppRulesWindow()

    /// The overview's columns of docked plugins (see OverviewWindow.swift).
    var overviewColumns: [OverviewColumn] = RouterModel.loadOverviewColumns() {
        didSet { saveOverviewColumns() }
    }

    let overviewWindow = OverviewWindow()
    @ObservationIgnored private var overviewHotKey: GlobalHotKey?
    /// MasterChain opened again while it runs: the overview.
    @ObservationIgnored private var reopenObserver: NSObjectProtocol?

    /// Columns of plugins with their graphics on top, the mixer below.
    func showOverview() {
        overviewWindow.show(model: self)
    }

    /// The overview as an overlay over everything (like Spotlight), or hidden again.
    func toggleOverviewOverlay() {
        overviewWindow.toggleOverlay(model: self)
    }

    /// The shortcut that shows and hides the overview overlay, in every application (⇧⌘M unless
    /// chosen in Settings → General).
    var overviewShortcut: KeyShortcut = KeyShortcut.load(key: "overviewShortcut") ?? .overviewDefault {
        didSet {
            overviewShortcut.save(key: "overviewShortcut")
            updateOverviewHotKey()
        }
    }

    var overviewHotKeyEnabled: Bool = UserDefaults.standard.object(forKey: "overviewHotKey") as? Bool ?? true {
        didSet {
            defaults.set(overviewHotKeyEnabled, forKey: "overviewHotKey")
            updateOverviewHotKey()
        }
    }

    func updateOverviewHotKey() {
        overviewHotKey?.unregister()
        overviewHotKey = nil
        guard overviewHotKeyEnabled else { return }
        overviewHotKey = GlobalHotKey(keyCode: overviewShortcut.keyCode, modifiers: overviewShortcut.carbonModifiers) { [weak self] in
            self?.toggleOverviewOverlay()
        }
    }

    func showRules() {
        rulesWindow.show(model: self)
    }

    func showMixer() {
        mixerWindow.show(model: self)
    }

    let settingsWindow = SettingsWindow()

    /// All settings in one window, by category.
    func showSettings() {
        settingsWindow.show(model: self)
    }

    let matrixWindow = RoutingMatrixWindow()

    /// The routing as a matrix (as in REAPER): sources down, output channels across.
    func showRoutingMatrix() {
        matrixWindow.show(model: self)
    }

    let graphWindow = AudioGraphWindow()

    /// The audio flow as a graph: sources → mixes → outputs, to reroute by dragging.
    func showGraph() {
        graphWindow.show(model: self)
    }

    /// Current input and output peak levels (linear) of a running effect.
    func meterLevels(_ slotID: UUID) -> (input: Float, output: Float)? {
        guard let node = effectNodes[slotID] else { return nil }
        return (node.inputPeak, node.outputPeak)
    }

    // MARK: Saved chains (like REAPER's FX chains)

    // MARK: MasterChain scenes (everything in one preset)

    /// ~/Library/Application Support/MasterChain/scenes (earlier "Scenes" or "States" folders
    /// are renamed on first use).
    var scenesFolder: URL {
        AppFolders.folder("scenes", former: ["Scenes", "States"])
    }

    /// Whether scenes include the window layout (open FX, EQ and rack windows with positions)
    /// and the display settings – when saving and when loading.
    var sceneIncludesWindows: Bool = UserDefaults.standard.object(forKey: "sceneIncludesWindows") as? Bool ?? true {
        didSet { defaults.set(sceneIncludesWindows, forKey: "sceneIncludesWindows") }
    }
    var sceneIncludesDisplay: Bool = UserDefaults.standard.object(forKey: "sceneIncludesDisplay") as? Bool ?? true {
        didSet { defaults.set(sceneIncludesDisplay, forKey: "sceneIncludesDisplay") }
    }

    /// Bumped when files or saved settings that views list change (scenes, presets): what reads
    /// them reads this too, so it follows.
    var fileRevision = 0

    /// Name of the state last loaded or saved on the selected interface (shown in the menu).
    var currentScene: String? {
        _ = fileRevision
        return (defaults.dictionary(forKey: Keys.currentStates) as? [String: String])?[selectedUID]
    }

    private func setCurrentScene(_ name: String?) {
        var all = defaults.dictionary(forKey: Keys.currentStates) as? [String: String] ?? [:]
        all[selectedUID] = name
        defaults.set(all, forKey: Keys.currentStates)
        var prints = defaults.dictionary(forKey: Keys.sceneFingerprints) as? [String: String] ?? [:]
        prints[selectedUID] = name == nil ? nil : sceneFingerprint()
        defaults.set(prints, forKey: Keys.sceneFingerprints)
        fileRevision += 1
    }

    /// Whether a scene file holds only settings (see `exportSettings`).
    func isSettingsScene(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        // Written with sorted keys and pretty-printed; cheaper than decoding the whole scene.
        return String(decoding: data, as: UTF8.self).contains("\"settingsOnly\" : true")
    }

    func savedScenes() -> [(name: String, url: URL)] {
        _ = fileRevision
        let files = (try? FileManager.default.contentsOfDirectory(at: scenesFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { [MasterChainScene.fileExtension, MasterChainScene.legacyFileExtension].contains($0.pathExtension) }
            .map { (name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Settings as a scene

    /// MasterChain's settings now (the settings window's).
    private func currentSettings() -> MasterChainScene.Settings {
        var settings = MasterChainScene.Settings()
        settings.volumeKeys = volumeKeysEnabled
        settings.distinctColors = distinctColors
        settings.showsAllOutputs = defaults.bool(forKey: "routingShowsAllOutputs")
        settings.unlinkStereoPairs = defaults.bool(forKey: "routingMatrixSinglePoints")
        settings.mixerFaderShare = mixerFaderShare
        settings.mixerShowsIdleDevices = defaults.bool(forKey: "mixerShowsIdleDevices")
        settings.hideNonAudioJSFX = hideNonAudioJSFX
        settings.hideGraphicsOnlyJSFX = hideGraphicsOnlyJSFX
        settings.hideAppleAudioUnits = defaults.bool(forKey: "hideAppleAudioUnits")
        settings.effectsWindowCurveHeight = defaults.object(forKey: "effectsWindowCurveHeight") as? Double
        settings.jsfxFolders = jsfxFolders
        settings.saveWindowsWithChains = saveWindowsWithChains
        settings.restoreWindowsWithChains = restoreWindowsWithChains
        settings.rackWindowsWithChains = rackWindowsWithChains
        settings.sceneIncludesWindows = sceneIncludesWindows
        settings.sceneIncludesDisplay = sceneIncludesDisplay
        settings.language = AppLanguage.current == .system ? "" : AppLanguage.current.rawValue
        return settings
    }

    /// Takes the settings from a scene file: its settings, display settings and colors – nothing
    /// of its routing, volumes, chains or mixes.
    func applySettings(from scene: MasterChainScene) {
        if let display = scene.display {
            glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            reduceGraphics = display.reduceGraphics
            rackCompact = display.rackCompact
            showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) { menuEffectsMode = mode }
        }
        colorCodePairs = scene.colorCoding
        pairColors = scene.pairColors
        guard let settings = scene.settings else { return }
        if let value = settings.volumeKeys { volumeKeysEnabled = value }
        if let value = settings.distinctColors { distinctColors = value }
        if let value = settings.showsAllOutputs { defaults.set(value, forKey: "routingShowsAllOutputs") }
        if let value = settings.unlinkStereoPairs { defaults.set(value, forKey: "routingMatrixSinglePoints") }
        if let value = settings.mixerFaderShare { mixerFaderShare = value }
        if let value = settings.mixerShowsIdleDevices { defaults.set(value, forKey: "mixerShowsIdleDevices") }
        if let value = settings.hideNonAudioJSFX { hideNonAudioJSFX = value }
        if let value = settings.hideGraphicsOnlyJSFX { hideGraphicsOnlyJSFX = value }
        if let value = settings.hideAppleAudioUnits { defaults.set(value, forKey: "hideAppleAudioUnits") }
        if let value = settings.effectsWindowCurveHeight { defaults.set(value, forKey: "effectsWindowCurveHeight") }
        if let value = settings.jsfxFolders, value != jsfxFolders { jsfxFolders = value }
        if let value = settings.saveWindowsWithChains { saveWindowsWithChains = value }
        if let value = settings.restoreWindowsWithChains { restoreWindowsWithChains = value }
        if let value = settings.rackWindowsWithChains { rackWindowsWithChains = value }
        if let value = settings.sceneIncludesWindows { sceneIncludesWindows = value }
        if let value = settings.sceneIncludesDisplay { sceneIncludesDisplay = value }
        if let value = settings.language { (AppLanguage(rawValue: value) ?? .system).choose() }
    }

    /// Saves MasterChain's settings as a settings scene (in the scenes folder, or where you
    /// choose): only the settings, display settings and colors – no routing, volumes, chains or
    /// mixes. Loading it (Scene menu, or "Import settings") changes only the settings.
    func exportSettings() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export settings")
        panel.message = String(localized: "Only MasterChain's settings go into this scene file – no routing, volumes, chains or mixes.")
        panel.nameFieldStringValue = MasterChainScene.fileName(for: String(localized: "MasterChain settings"))
        try? FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
        panel.directoryURL = scenesFolder
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var scene = MasterChainScene(name: url.deletingPathExtension().lastPathComponent, deviceName: "",
                                     routes: [], follows: [], volumes: [], chains: [], chainBypassed: [], autoGain: [],
                                     colorCoding: colorCodePairs, pairColors: pairColors,
                                     display: MasterChainScene.Display(glassWindows: glassWindows, minimalTitleBars: minimalTitleBars,
                                                                       reduceGraphics: reduceGraphics, rackCompact: rackCompact,
                                                                       showGainStaging: showGainStaging, menuEffectsMode: menuEffectsMode.rawValue))
        scene.settings = currentSettings()
        scene.channelNames = ChannelNaming.exported
        scene.settingsOnly = true
        do {
            try scene.encoded().write(to: url, options: .atomic)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Takes only the settings from a scene file (a settings scene, or any scene: its display
    /// settings and colors); the routing, volumes, chains and mixes stay as they are.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import settings")
        panel.message = String(localized: "Only the settings are taken from the scene file – your routing, volumes, chains and mixes stay as they are.")
        panel.allowedContentTypes = [UTType(filenameExtension: MasterChainScene.fileExtension)].compactMap { $0 }
        panel.directoryURL = scenesFolder
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            applySettings(from: try MasterChainScene.decode(Data(contentsOf: url)))
        } catch {
            errorMessage = String(localized: "The settings could not be imported: \(error.localizedDescription)")
        }
    }

    /// Asks for a name and saves the whole setup of the selected interface.
    func saveScene() {
        guard let device = selectedDevice else { return }
        // What to save: as chosen last time (at first: all, the windows and display as set).
        let last = (defaults.stringArray(forKey: "sceneSaveParts")).map { Set($0.compactMap(ScenePart.init(rawValue:))) }
            ?? Set(ScenePart.allCases.filter { ($0 != .windows || sceneIncludesWindows) && ($0 != .display || sceneIncludesDisplay) })
        guard let choice = Self.askForSceneParts(title: String(localized: "Save MasterChain scene"),
                                                 message: String(localized: "Saves the setup of “\(device.name)” – the parts chosen below."),
                                                 name: currentScene ?? "", parts: ScenePart.allCases, selected: last,
                                                 button: String(localized: "Save")),
              let name = choice.name else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: "sceneSaveParts")
        let url = scenesFolder.appendingPathComponent(MasterChainScene.fileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A scene named “\(name)” already exists. Replace it?")) { return }
        captureAudioUnitStates()
        captureJSFXStates()
        var state = sceneSnapshot(name: name, deviceName: device.name, withWindows: choice.parts.contains(.windows))
        if !choice.parts.contains(.display) { state.display = nil }
        if !choice.parts.contains(.mixer) { state.mixer = nil }
        if !choice.parts.contains(.capture) { state.capture = nil }
        if choice.parts.contains(.channelNames) { state.channelNames = ChannelNaming.exported }
        if choice.parts.contains(.overview) { state.overview = currentOverviewData() }
        state.parts = ScenePart.allCases.filter { choice.parts.contains($0) }.map(\.rawValue)
        do {
            try FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
            try state.encoded().write(to: url, options: .atomic)
            setCurrentScene(name)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The current setup as a scene.
    private func sceneSnapshot(name: String, deviceName: String, withWindows: Bool) -> MasterChainScene {
        let zoom = rackZoom
        let windows = withWindows ? jsfxGraphicsWindows : [:]
        return MasterChainScene(
            name: name, deviceName: deviceName,
            routes: routes.map { Int($0.rawValue) },
            // Aux outputs (pairs following others) are gone since 1.5; older versions read none.
            follows: [],
            volumes: (0..<pairCount).map { volume(for: $0) },
            chains: (0..<pairCount).map { pair in
                ChainPreset(name: pairLabel(pair), chain: chain(for: pair), profiles: eqProfiles,
                            window: { windows[$0]?.windowState },
                            rackZoom: { zoom[$0] })
            },
            chainBypassed: (0..<pairCount).map { isChainBypassed($0) },
            autoGain: (0..<pairCount).map { isAutoGainOn($0) },
            colorCoding: colorCodePairs, pairColors: pairColors,
            racks: withWindows ? openRackStates() : nil,
            display: sceneIncludesDisplay
                ? MasterChainScene.Display(glassWindows: glassWindows, minimalTitleBars: minimalTitleBars,
                                           reduceGraphics: reduceGraphics, rackCompact: rackCompact,
                                           showGainStaging: showGainStaging, menuEffectsMode: menuEffectsMode.rawValue)
                : nil,
            capture: MasterChainScene.Capture(uid: captureUID,
                                              name: captureUID.isEmpty ? "" : (devices.first { $0.uid == captureUID }?.name ?? "")),
            mixer: mixerSnapshot(windows: windows, zoom: zoom))
    }

    /// The input mixer for a scene: the mixes, the stereo mix, the chains their sources use.
    private func mixerSnapshot(windows: [UUID: any EffectWindow], zoom: [UUID: Double]) -> MasterChainScene.Mixer {
        // The sources' chains and the mixes' own.
        let keys = Set((inputMixes + [stereoMix]).flatMap(\.sources).map(\.chainKey))
            .union((inputMixes + [stereoMix]).map { Self.mixChainKey($0.id) })
        let chains = sourceChains.filter { keys.contains($0.key) }.sorted { $0.key < $1.key }.map { chain in
            MasterChainScene.SourceChainPreset(
                key: chain.key,
                chain: ChainPreset(name: chain.key, chain: chain.effects, profiles: eqProfiles,
                                   window: { windows[$0]?.windowState }, rackZoom: { zoom[$0] }),
                bypassed: chain.bypassed, autoGain: chain.autoGain)
        }
        return MasterChainScene.Mixer(mixes: inputMixes, stereoMix: stereoMix, stereoVolumeDB: mainMixVolumeDB,
                                      stereoMuted: mainMixMuted, stereoPan: mainMixPan, chains: chains,
                                      inputGains: sourceInputGains.filter { keys.contains($0.key) })
    }

    /// Takes the input mixer of a scene: its mixes and stereo mix, its sources' chains (fresh
    /// slots; the chains it doesn't have stay for sources added later). Returns the new slots.
    private func applyMixer(_ mixer: MasterChainScene.Mixer) -> [EffectSlot] {
        for source in mixSources { for slot in sourceChainEntry(source.chainKey).effects { forgetOpenWindow(slot.id) } }
        var chains = sourceChains
        var slots: [EffectSlot] = []
        for saved in mixer.chains {
            let result = saved.chain.instantiate()
            if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
            for (preset, slot) in zip(saved.chain.slots, result.slots) {
                if let zoom = preset.rackZoom { rackZoom[slot.id] = zoom }
            }
            slots += result.slots
            chains.removeAll { $0.key == saved.key }
            chains.append(SourceChain(key: saved.key, effects: result.slots, bypassed: saved.bypassed, autoGain: saved.autoGain))
        }
        changeMixes {
            sourceChains = chains
            inputMixes = Array(mixer.mixes.prefix(InputMix.maxMixes))
            stereoMix = mixer.stereoMix
        }
        mainMixVolumeDB = mixer.stereoVolumeDB
        mainMixMuted = mixer.stereoMuted
        mainMixPan = mixer.stereoPan ?? 0
        // The scene's sources' input gains (the others' stay).
        if let gains = mixer.inputGains {
            let keys = Set(mixer.chains.map(\.key)).union((mixer.mixes + [mixer.stereoMix]).flatMap(\.sources).map(\.chainKey))
            var all = sourceInputGains.filter { !keys.contains($0.key) }
            for (key, db) in gains where abs(db) >= 0.05 { all[key] = db }
            sourceInputGains = all
        }
        return slots
    }

    /// A fingerprint of what a scene holds, to see whether the setup changed since the scene was
    /// loaded or saved. Without window positions (they move all the time).
    private func sceneFingerprint() -> String {
        var scene = sceneSnapshot(name: "", deviceName: "", withWindows: false)
        // Without Audio Units' internal state: it is copied in now and then and may differ in
        // its bytes without a change.
        func withoutUnitStates(_ chain: ChainPreset) -> ChainPreset {
            var chain = chain
            chain.slots = chain.slots.map { slot in
                var slot = slot
                if case .audioUnit(let component, _) = slot.effect { slot.effect = .audioUnit(component, state: nil) }
                return slot
            }
            return chain
        }
        scene.chains = scene.chains.map(withoutUnitStates)
        if var mixer = scene.mixer {
            mixer.chains = mixer.chains.map { var c = $0; c.chain = withoutUnitStates(c.chain); return c }
            scene.mixer = mixer
        }
        guard let data = try? scene.encoded() else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the setup changed since the current scene was loaded or saved (shown as ✱).
    var isCurrentSceneModified: Bool {
        guard currentScene != nil,
              let saved = (defaults.dictionary(forKey: Keys.sceneFingerprints) as? [String: String])?[selectedUID] else { return false }
        return saved != sceneFingerprint()
    }

    /// A note when a scene or chain was made with a bigger version of MasterChain: effects this
    /// version doesn't run (they pass audio through) or doesn't know (left out). `nil` if none.
    func versionNotice(kind: String, slots: [EffectSlot], skipped: Int) -> String? {
        let audioUnits = Features.audioUnits ? 0 : slots.filter { $0.audioUnit != nil }.count
        let jsfx = Features.jsfx ? 0 : slots.filter { $0.jsfxPath != nil }.count
        let claps = Features.clap ? 0 : slots.filter { $0.clapID != nil }.count
        var parts: [String] = []
        if audioUnits > 0 { parts.append(String(localized: "\(audioUnits) Audio Unit(s)")) }
        if claps > 0 { parts.append(String(localized: "\(claps) CLAP effect(s)")) }
        if jsfx > 0 { parts.append(String(localized: "\(jsfx) JSFX plugin(s)")) }
        var notes: [String] = []
        if !parts.isEmpty {
            notes.append(String(localized: "This \(kind) was made with a bigger version of MasterChain: \(parts.joined(separator: ", ")) aren't available here – audio passes through them unchanged."))
        }
        if skipped > 0 {
            notes.append(String(localized: "\(skipped) effect(s) of a kind this version doesn't know were left out."))
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Applies a saved scene to the selected interface (what it doesn't have is left out):
    /// all its parts, or only `parts` (then it doesn't become the current scene).
    func loadScene(_ url: URL, parts chosen: Set<ScenePart>? = nil) {
        let state: MasterChainScene
        do {
            state = try MasterChainScene.decode(Data(contentsOf: url))
        } catch {
            errorMessage = String(localized: "The scene could not be loaded: \(error.localizedDescription)")
            return
        }
        // A settings scene: only the settings (the setup stays as it is).
        if state.settingsOnly == true {
            applySettings(from: state)
            if let names = state.channelNames {
                ChannelNaming.imported(names)
                refreshDevices()
            }
            return
        }
        var parts = state.savedParts.intersection(chosen ?? Set(ScenePart.allCases))
        // All of it: the windows and display as set in the settings.
        if chosen == nil {
            if !sceneIncludesDisplay { parts.remove(.display) }
            if !sceneIncludesWindows { parts.remove(.windows) }
        }
        ensureRoutes()
        let count = pairCount
        if parts.contains(.outputs) {
            routes = (0..<channelCount).map { i in
                i < state.routes.count ? ChannelSource(rawValue: UInt8(clamping: state.routes[i])) ?? .off : .off
            }
            pairVolumes = (0..<count).map { $0 < state.volumes.count ? state.volumes[$0] : PairVolume() }
        }
        // Chains: the old effects' windows close, each EQ gets its own copy of the settings.
        var chains: [[EffectSlot]] = []
        if parts.contains(.chains) {
            for pair in 0..<count { for slot in chain(for: pair) { forgetOpenWindow(slot.id) } }
            for pair in 0..<count {
                guard pair < state.chains.count else { chains.append([]); continue }
                let preset = state.chains[pair]
                let result = preset.instantiate()
                if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
                for (saved, slot) in zip(preset.slots, result.slots) {
                    if let zoom = saved.rackZoom { rackZoom[slot.id] = zoom }
                }
                chains.append(result.slots)
                // The pairs no longer show a saved chain's name.
                loadedChains[selectedUID]?[String(pair)] = nil
            }
            pairEffects = chains
            chainBypassed = (0..<count).map { $0 < state.chainBypassed.count && state.chainBypassed[$0] }
            chainAutoGain = (0..<count).map { $0 < state.autoGain.count && state.autoGain[$0] }
        }
        if parts.contains(.colors) {
            colorCodePairs = state.colorCoding
            pairColors = state.pairColors
        }
        if parts.contains(.capture), let capture = state.capture { captureUID = capture.uid }
        let mixerSlots = parts.contains(.mixer) ? (state.mixer.map(applyMixer) ?? []) : []
        // After the scene's mixes: its inputs played on channels go through mixes.
        if parts.contains(.outputs) || parts.contains(.mixer) { moveInputRoutesIntoMixes() }
        if parts.contains(.display), let display = state.display {
            glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            reduceGraphics = display.reduceGraphics
            rackCompact = display.rackCompact
            showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) { menuEffectsMode = mode }
        }
        if parts.contains(.overview), let data = state.overview { loadOverviewData(data) }
        if parts.contains(.channelNames), let names = state.channelNames {
            ChannelNaming.imported(names)
            refreshDevices()
        }
        if parts.contains(.windows) {
            // The effects' windows where they were (Audio Units only once they're loaded).
            for (pair, preset) in state.chains.prefix(chains.count).enumerated() {
                for (saved, slot) in zip(preset.slots, chains[pair]) {
                    if let window = saved.window, canOpenWindow(slot.id) { restorePluginWindow(slot.id, window) }
                }
            }
            // Exactly the scene's rack windows.
            if let racks = state.racks {
                closeRacks(except: Set(racks.keys))
                for (key, rack) in racks { restoreRack(key: key, rack) }
            }
        }
        if chosen == nil { setCurrentScene(url.deletingPathExtension().lastPathComponent) }
        if let notice = versionNotice(kind: String(localized: "scene"), slots: chains.flatMap { $0 } + mixerSlots,
                                      skipped: (parts.contains(.chains) ? state.chains.reduce(0) { $0 + $1.skippedSlots } : 0)
                                          + (parts.contains(.mixer) ? (state.mixer?.chains.reduce(0) { $0 + $1.chain.skippedSlots } ?? 0) : 0)) {
            errorMessage = notice
        }
    }

    /// Asks which of a scene's parts to load, then loads them.
    func loadSceneParts(_ url: URL) {
        guard let state = try? MasterChainScene.decode(Data(contentsOf: url)), state.settingsOnly != true else {
            loadScene(url)
            return
        }
        let available = ScenePart.allCases.filter { state.savedParts.contains($0) }
        let last = (defaults.stringArray(forKey: "sceneLoadParts")).map { Set($0.compactMap(ScenePart.init(rawValue:))) } ?? Set(available)
        guard let choice = Self.askForSceneParts(title: String(localized: "Load parts of “\(state.name)”"),
                                                 message: String(localized: "Only the parts chosen below change; the rest stays as it is."),
                                                 name: nil, parts: available, selected: last,
                                                 button: String(localized: "Load")) else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: "sceneLoadParts")
        loadScene(url, parts: choice.parts)
    }

    /// A scene part's name in the dialogs.
    private static func title(of part: ScenePart) -> String {
        switch part {
        case .outputs: return String(localized: "Output routing and volumes")
        case .chains: return String(localized: "Output effect chains (with bypass and auto gain)")
        case .mixer: return String(localized: "Input mixer (mixes, the sources' chains and input gains)")
        case .capture: return String(localized: "Where new applications come from")
        case .colors: return String(localized: "Colors")
        case .display: return String(localized: "Display settings")
        case .windows: return String(localized: "Window positions (plugin and rack windows)")
        case .overview: return String(localized: "Overview (columns, rows and mixer)")
        case .channelNames: return String(localized: "Channel names")
        }
    }

    /// Asks for a scene's parts (a checkbox each) and – with `name` – its name. Nil if cancelled
    /// or nothing chosen.
    private static func askForSceneParts(title: String, message: String, name: String?, parts: [ScenePart],
                                         selected: Set<ScenePart>, button: String) -> (name: String?, parts: Set<ScenePart>)? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        var field: NSTextField?
        if let name {
            let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            nameField.stringValue = name
            nameField.translatesAutoresizingMaskIntoConstraints = false
            nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(nameField)
            field = nameField
        }
        let boxes = parts.map { part -> (ScenePart, NSButton) in
            let box = NSButton(checkboxWithTitle: Self.title(of: part), target: nil, action: nil)
            box.state = selected.contains(part) ? .on : .off
            stack.addArrangedSubview(box)
            return (part, box)
        }
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: NSSize(width: max(300, stack.fittingSize.width), height: stack.fittingSize.height))
        alert.accessoryView = stack
        if let field { alert.window.initialFirstResponder = field }
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let chosen = Set(boxes.filter { $0.1.state == .on }.map(\.0))
        guard !chosen.isEmpty else { return nil }
        if let field {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, chosen)
        }
        return (nil, chosen)
    }

    /// File name of the state the selected interface loads at launch, or `nil` for the last
    /// state (then the pairs' launch chains apply).
    var startupScene: String? {
        _ = fileRevision
        return (defaults.dictionary(forKey: Keys.startupStates) as? [String: String])?[selectedUID]
    }

    func setStartupScene(_ fileName: String?) {
        var all = defaults.dictionary(forKey: Keys.startupStates) as? [String: String] ?? [:]
        all[selectedUID] = fileName
        defaults.set(all, forKey: Keys.startupStates)
        fileRevision += 1
    }

    /// Loads the launch state, if one is set and found. Returns whether it did.
    private func applyStartupScene() -> Bool {
        guard let fileName = startupScene else { return false }
        let url = scenesFolder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = String(localized: "The scene “\(URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent)” set for launch was not found; the last state was kept.")
            return false
        }
        loadScene(url)
        return true
    }

    func deleteScene(_ url: URL) {
        guard Self.confirm(String(localized: "Delete the scene “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        fileRevision += 1
    }

    func revealScenesFolder() {
        try? FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(scenesFolder)
    }

    /// ~/Library/Application Support/MasterChain/fx_chains
    var chainsFolder: URL {
        AppFolders.folder("fx_chains", former: ["fx chains", "FX Chains"])
    }

    /// Saved chains, alphabetically.
    func savedChains() -> [(name: String, url: URL)] {
        _ = fileRevision
        let files = (try? FileManager.default.contentsOfDirectory(at: chainsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == ChainPreset.fileExtension }
            .map { (name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Asks for a name and saves the pair's chain as a file.
    func saveChain(of pair: Int) {
        guard !chain(for: pair).isEmpty else { return }
        captureAudioUnitStates()
        captureJSFXStates()
        guard let name = Self.askForName(title: String(localized: "Save effect chain"),
                                         message: String(localized: "Saves the chain of \(pairLabel(pair)) so you can load it on any pair later."),
                                         defaultName: chainSummary(for: pair)) else { return }
        let url = chainsFolder.appendingPathComponent(ChainPreset.fileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A chain named “\(name)” already exists. Replace it?")) { return }
        do {
            try FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
            let windows = saveWindowsWithChains ? jsfxGraphicsWindows : [:]
            let withRack = rackWindowsWithChains
            let zoom = rackZoom
            let preset = ChainPreset(name: name, chain: chain(for: pair), profiles: eqProfiles,
                                     window: { windows[$0]?.windowState },
                                     rackZoom: { withRack ? zoom[$0] : nil },
                                     rack: withRack ? openRackStates()[Self.rackKey(pair: pair)] : nil)
            try preset.encoded().write(to: url, options: .atomic)
            rememberLoadedChain(name, for: pair)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Loads a saved chain into a pair, replacing its chain or appending to it.
    /// `restoreWindows` overrides the "restore FX window positions" option (e.g. at launch).
    func loadChain(_ url: URL, into pair: Int, append: Bool, restoreWindows: Bool? = nil, restoreRack: Bool = true) {
        do {
            let preset = try ChainPreset.decode(Data(contentsOf: url))
            let result = preset.instantiate()
            if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
            updateChain(for: pair) { chain in
                chain = append ? chain + result.slots : result.slots
            }
            // Replacing names the pair's chain; appending leaves it (now shown as modified).
            if !append { rememberLoadedChain(preset.name, for: pair) }
            if let notice = versionNotice(kind: String(localized: "chain"), slots: result.slots, skipped: preset.skippedSlots) {
                errorMessage = notice
            }
            if restoreWindows ?? restoreWindowsWithChains {
                // Same order as in the file; slots that didn't fit into the chain are skipped.
                for (saved, slot) in zip(preset.slots, result.slots) {
                    guard let window = saved.window, locateSlot(slot.id) != nil else { continue }
                    restorePluginWindow(slot.id, window)
                }
            }
            if rackWindowsWithChains {
                for (saved, slot) in zip(preset.slots, result.slots) {
                    if let zoom = saved.rackZoom { rackZoom[slot.id] = zoom }
                }
                if !append, restoreRack, let rack = preset.rack { self.restoreRack(pair: pair, rack) }
            }
        } catch {
            errorMessage = String(localized: "The chain could not be loaded: \(error.localizedDescription)")
        }
    }

    // MARK: Chain at launch

    /// File name of the saved chain a pair loads at launch (on the selected device), or `nil`
    /// to restore the last state.
    func startupChain(for pair: Int) -> String? {
        startupChains[selectedUID]?[String(pair)]
    }

    func setStartupChain(_ fileName: String?, for pair: Int) {
        var forDevice = startupChains[selectedUID] ?? [:]
        forDevice[String(pair)] = fileName
        startupChains[selectedUID] = forDevice
    }

    /// Display name of a pair's launch setting, for menus.
    func startupChainName(for pair: Int) -> String? {
        startupChain(for: pair).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    private func applyStartupChains() {
        for pair in 0..<pairCount {
            guard let fileName = startupChain(for: pair) else { continue }
            let url = chainsFolder.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                errorMessage = String(localized: "The chain “\(URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent)” for \(pairLabel(pair)) was not found; the last state was kept.")
                continue
            }
            // The replaced effects' windows don't reopen.
            let previous = chain(for: pair)
            for slot in previous { forgetOpenWindow(slot.id) }
            // A rack that was open at quit reopens where it was, not where the file says.
            let rackWasOpen = (defaults.stringArray(forKey: Keys.rackOpen) ?? []).contains(Self.rackKey(pair: pair))
            loadChain(url, into: pair, append: false, restoreWindows: true, restoreRack: !rackWasOpen)
            keepRackZoom(from: previous, to: chain(for: pair))
        }
    }

    /// Sizes in the rack survive relaunching with a launch chain: each new effect takes the size
    /// the effect at the same place had in the last session (same plugin file, or both EQs).
    /// The old slots' entries are dropped.
    private func keepRackZoom(from old: [EffectSlot], to new: [EffectSlot]) {
        for (before, after) in zip(old, new) {
            let same: Bool
            switch (before.kind, after.kind) {
            case (.eq, .eq): same = true
            case let (.jsfx(a, _), .jsfx(b, _)): same = a == b
            case let (.clap(a, _, _, _), .clap(b, _, _, _)): same = a == b
            default: same = false
            }
            if same, let zoom = rackZoom[before.id] { rackZoom[after.id] = zoom }
        }
        let kept = Set(new.map(\.id))
        for slot in old where !kept.contains(slot.id) { rackZoom[slot.id] = nil }
    }

    // MARK: Open FX windows across launches

    /// Remembers an open plugin window (position, size, placement, gain staging), so it reopens
    /// at the next launch.
    private func rememberOpenWindow(_ slotID: UUID) {
        guard let state = jsfxGraphicsWindows[slotID]?.windowState else { return }
        openWindowStates[slotID] = state
        saveOpenWindowStates()
    }

    private func forgetOpenWindow(_ slotID: UUID) {
        guard openWindowStates.removeValue(forKey: slotID) != nil else { return }
        saveOpenWindowStates()
    }

    private func saveOpenWindowStates() {
        let raw = Dictionary(uniqueKeysWithValues: openWindowStates.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: Keys.openPluginWindows) }
    }

    private static func loadOpenWindowStates(_ defaults: UserDefaults) -> [UUID: ChainPreset.WindowState] {
        guard let data = defaults.data(forKey: Keys.openPluginWindows),
              let raw = try? JSONDecoder().decode([String: ChainPreset.WindowState].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    /// Reopens the plugin windows that were open when the app quit (for the selected device's chains).
    private func reopenPluginWindows() {
        for (slotID, state) in openWindowStates {
            guard let found = locateSlot(slotID) else { continue }
            if canOpenWindow(slotID) {
                restorePluginWindow(slotID, state)
            } else if found.slot.audioUnit != nil {
                // Audio Units load in the background: their window opens once the unit runs.
                pendingAUWindows[slotID] = state
            }
        }
    }

    /// Audio Unit windows to reopen once their units are loaded (see `reopenPluginWindows`).
    private var pendingAUWindows: [UUID: ChainPreset.WindowState] = [:]

    /// Opens the waiting Audio Unit windows whose units run now (after new chains are built).
    private func openPendingAUWindows() {
        #if AUDIO_UNITS
        guard !pendingAUWindows.isEmpty else { return }
        for (slotID, state) in pendingAUWindows {
            if locateSlot(slotID) == nil || failedAUs[slotID] != nil {
                pendingAUWindows[slotID] = nil
            } else if isRunningAudioUnit(slotID) {
                pendingAUWindows[slotID] = nil
                restorePluginWindow(slotID, state)
            }
        }
        #endif
    }

    /// Opens a plugin's window at a saved position, with its saved placement and gain staging.
    private func restorePluginWindow(_ slotID: UUID, _ state: ChainPreset.WindowState) {
        if let placement = RackPlacement(rawValue: state.placement) { pluginWindowPlacements[slotID] = placement }
        if state.showsGainStaging { pluginWindowGainStaging.insert(slotID) } else { pluginWindowGainStaging.remove(slotID) }
        openJSFXGraphics(slotID)
        jsfxGraphicsWindows[slotID]?.restoreFrame(NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
    }

    func deleteChain(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        guard Self.confirm(String(localized: "Delete the chain “\(name)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func revealChainsFolder() {
        try? FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(chainsFolder)
    }

    #if JSFX
    // MARK: JSFX presets (RPL, like REAPER)

    /// Factory presets (from the plugin's `.rpl`) and the user's own presets of a JSFX slot.
    func jsfxPresets(_ slotID: UUID) -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = fileRevision
        guard let node = effectNodes[slotID] as? JSFXNode else { return ([], []) }
        return (JSFXPresets.load(bankPath: node.info.factoryBankPath),
                JSFXPresets.load(bankPath: JSFXPresets.userBankPath(forPlugin: node.path)))
    }

    func applyJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID, in pair: Int) {
        // Its own data (plugins like ReEQ keep their settings there): loaded into the plugin.
        if !preset.data.isEmpty, let node = effectNodes[slotID] as? JSFXNode {
            node.loadState(sliders: preset.sliders, data: preset.data)
        }
        updateSlot(slotID, in: pair) { slot in
            guard case .jsfx(let path, _) = slot.kind else { return }
            slot.kind = .jsfx(path: path, sliders: preset.sliders)
        }
    }

    /// Asks for a name and saves the slot's current slider values as a user preset.
    func saveJSFXPreset(slot slotID: UUID, in pair: Int) {
        guard let node = effectNodes[slotID] as? JSFXNode,
              let slot = chain(for: pair).first(where: { $0.id == slotID }),
              case .jsfx(_, let values) = slot.kind else { return }
        guard let name = Self.askForName(title: String(localized: "Save preset"),
                                         message: String(localized: "Saves the current settings of “\(node.info.name)”."),
                                         defaultName: "") else { return }
        let bank = JSFXPresets.userBankPath(forPlugin: node.path)
        if JSFXPresets.load(bankPath: bank).contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        // Store every slider, so the preset is complete even if defaults change – and the
        // plugin's own data (`@serialize`), where plugins like ReEQ keep their settings.
        var sliders: [Int: Double] = [:]
        for slider in node.info.sliders { sliders[slider.index] = values[slider.index] ?? slider.defaultValue }
        let saved = node.savedState()
        do {
            try JSFXPresets.save(JSFXPreset(name: name, sliders: sliders, data: saved?.data ?? Data()), toBank: bank, bankName: node.info.name)
            fileRevision += 1 // menus list the presets
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID) {
        guard let node = effectNodes[slotID] as? JSFXNode,
              Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        do {
            try JSFXPresets.delete(named: preset.name, fromBank: JSFXPresets.userBankPath(forPlugin: node.path))
            fileRevision += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    #endif

    // MARK: EQ presets (same RPL format)

    /// Factory presets (the built-in curves) and the user's own presets of the 10-band EQ.
    func eqPresets() -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = fileRevision
        let factory = EQCurve.allCases.map { curve in
            var profile = EQProfile(name: "")
            profile.gains = curve.gains
            return JSFXPreset(name: curve.localizedName, sliders: EQPresetSliders.sliders(of: profile))
        }
        let user = RPL.load(JSFXPresets.eqBankURL)?.presets.map { JSFXPreset(name: $0.name, sliders: $0.sliders) } ?? []
        return (factory, user)
    }

    /// Sets an EQ profile's bands, Qs and preamp from a preset (its name stays).
    func applyEQPreset(_ preset: JSFXPreset, to profileID: UUID) {
        updateEQProfile(profileID) { EQPresetSliders.apply(preset.sliders, to: &$0) }
    }

    /// Asks for a name and saves an EQ profile's settings as a user preset.
    func saveEQPreset(from profileID: UUID) {
        guard let profile = eqProfile(profileID) else { return }
        guard let name = Self.askForName(title: String(localized: "Save preset"),
                                         message: String(localized: "Saves the current settings of the 10-band EQ."),
                                         defaultName: "") else { return }
        var bank = RPL.load(JSFXPresets.eqBankURL) ?? RPL.Bank(name: JSFXPresets.eqBankName)
        if bank.presets.contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        bank.set(RPL.Preset(name: name, sliders: EQPresetSliders.sliders(of: profile)))
        do {
            try RPL.save(bank, to: JSFXPresets.eqBankURL)
            fileRevision += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteEQPreset(_ preset: JSFXPreset) {
        guard Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        guard var bank = RPL.load(JSFXPresets.eqBankURL) else { return }
        bank.remove(named: preset.name)
        do {
            try RPL.save(bank, to: JSFXPresets.eqBankURL)
            fileRevision += 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func revealJSFXPresetsFolder() {
        try? FileManager.default.createDirectory(at: JSFXPresets.userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(JSFXPresets.userFolder)
    }

    // MARK: Dialogs

    /// Small dialog with a text field; `nil` if cancelled or empty.
    private static func askForName(title: String, message: String, defaultName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func confirm(_ question: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Short description of a chain for the menu, e.g. "EQ: Sub → EQ: Loudness".
    func chainSummary(for pair: Int) -> String {
        let names = chain(for: pair).filter { !$0.bypassed }.map(slotName)
        return names.isEmpty ? String(localized: "No effects") : names.joined(separator: " → ")
    }

    func slotName(_ slot: EffectSlot) -> String {
        switch slot.kind {
        case .eq: return String(localized: "10-band EQ")
        case .jsfx(let path, _): return jsfxInfo(slot.id)?.name ?? URL(fileURLWithPath: path).lastPathComponent
        case .audioUnit(let component, _): return component.name
        case .clap(_, let name, _, _): return name
        }
    }

    // MARK: JSFX

    /// Plugin information of a loaded JSFX slot (`nil` if not loaded or failed).
    func jsfxInfo(_ slotID: UUID) -> JSFXInfo? {
        #if JSFX
        return (effectNodes[slotID] as? JSFXNode)?.info
        #else
        return nil
        #endif
    }

    /// Appends a JSFX plugin to the pair's chain. Returns the slot ID.
    @discardableResult
    func addJSFX(path: String, to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let slot = EffectSlot(kind: .jsfx(path: path, sliders: [:]))
        updateChain(for: pair) { $0.append(slot) }
        return slot.id
    }

    /// Replaces the file of a JSFX slot (slider values are reset).
    func replaceJSFX(_ slotID: UUID, in pair: Int, path: String) {
        updateSlot(slotID, in: pair) { $0.kind = .jsfx(path: path, sliders: [:]) }
    }

    /// Replaces an effect by a flat 10-band EQ (keeping its place, bypass and gain staging).
    func replaceWithEQ(_ slotID: UUID, in pair: Int) {
        if eqProfile(slotID) == nil { eqProfiles.append(EQProfile(id: slotID, name: String(localized: "10-band EQ"))) }
        updateSlot(slotID, in: pair) { $0.kind = .eq(profileID: slotID) }
    }

    /// Searches `jsfxFolders` in the background and updates `jsfxCatalog`.
    func rescanJSFX() {
        guard Features.jsfx else { return }
        scanGeneration += 1
        let generation = scanGeneration
        let folders = jsfxFolders
        isScanningJSFX = true
        Task.detached(priority: .utility) {
            let entries = JSFXScanner.scan(folders: folders)
            await MainActor.run { [weak self] in
                guard let self, generation == self.scanGeneration else { return }
                self.jsfxCatalog = entries
                self.isScanningJSFX = false
            }
        }
    }

    /// Lets the user add a folder to `jsfxFolders`.
    func addJSFXFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add a JSFX folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !jsfxFolders.contains($0) }
        if !new.isEmpty { jsfxFolders += new }
    }

    func removeJSFXFolder(_ folder: String) {
        jsfxFolders.removeAll { $0 == folder }
    }

    /// Adds REAPER's Effects folder back if it was removed.
    func addReaperJSFXFolder() {
        let reaper = JSFXScanner.reaperEffectsFolder()
        if !jsfxFolders.contains(reaper) { jsfxFolders.insert(reaper, at: 0) }
    }

    /// File dialog for a JSFX file outside the search folders.
    func chooseJSFXFileManually() -> String? {
        chooseJSFXFile()?.path
    }

    func setJSFXSlider(_ index: Int, to value: Double, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            guard case .jsfx(let path, var sliders) = slot.kind else { return }
            sliders[index] = value
            slot.kind = .jsfx(path: path, sliders: sliders)
        }
    }

    func resetJSFXSliders(slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            guard case .jsfx(let path, _) = slot.kind else { return }
            slot.kind = .jsfx(path: path, sliders: [:])
        }
    }

    /// The graphics renderer of a JSFX slot (shared by its window, editor, menu and rack),
    /// or `nil` if the slot has no loaded plugin with graphics.
    #if JSFX_GRAPHICS
    func graphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
        if let renderer = jsfxRenderers[slotID] { return renderer }
        guard let node = effectNodes[slotID] as? JSFXNode, node.info.hasGraphics else { return nil }
        // The node changes on reload or sample rate changes; the renderer follows it.
        let renderer = JSFXGraphicsRenderer(nodeProvider: { [weak self] in self?.effectNodes[slotID] as? JSFXNode })
        jsfxRenderers[slotID] = renderer
        return renderer
    }

    /// The renderer of a JSFX slot's embedded view (mixer slots): the plugin draws at the
    /// slot's size with `gfx_ext_flags & 1` set, like in REAPER's track and mixer panels.
    func embeddedGraphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
        if let renderer = jsfxEmbeddedRenderers[slotID] { return renderer }
        guard let node = effectNodes[slotID] as? JSFXNode, node.info.hasGraphics else { return nil }
        let renderer = JSFXGraphicsRenderer(embedded: true) { [weak self] in self?.effectNodes[slotID] as? JSFXNode }
        jsfxEmbeddedRenderers[slotID] = renderer
        return renderer
    }
    #endif

    /// Whether an effect has its own window: plugins with graphics, and the 10-band EQ.
    func canOpenWindow(_ slotID: UUID) -> Bool {
        if jsfxInfo(slotID)?.hasGraphics == true || isRunningAudioUnit(slotID) || clapHasWindow(slotID) { return true }
        return locateSlot(slotID)?.slot.eqProfileID != nil
    }

    /// Opens (or brings to front) an effect's own window: the plugin's graphics, or the EQ.
    func openJSFXGraphics(_ slotID: UUID) {
        if let existing = jsfxGraphicsWindows[slotID] {
            existing.show()
            return
        }
        let onPlacementChange: (RackPlacement) -> Void = { [weak self] in self?.setPluginWindowPlacement($0, for: slotID) }
        let onGainStagingChange: (Bool) -> Void = { [weak self] on in
            if on { self?.pluginWindowGainStaging.insert(slotID) } else { self?.pluginWindowGainStaging.remove(slotID) }
        }
        let onHide: () -> Void = { [weak self] in self?.showPlacementInPluginWindows = false }
        let onClose: () -> Void = { [weak self] in
            guard let self else { return }
            self.jsfxGraphicsWindows[slotID] = nil
            // Quitting the app doesn't count as closing: those windows reopen at the next launch.
            if !self.isTerminating { self.forgetOpenWindow(slotID) }
        }
        var made: (any EffectWindow)?
        #if JSFX_GRAPHICS
        if let renderer = graphicsRenderer(slotID) {
            made = JSFXGraphicsWindowController(
                title: pluginWindowTitle(slotID), renderer: renderer, slotID: slotID, model: self,
                placement: pluginWindowPlacement(slotID),
                showPlacementControls: showPlacementInPluginWindows,
                showGainStaging: pluginWindowGainStaging.contains(slotID),
                reflow: pluginWindowReflow.contains(slotID),
                onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                onReflowChange: { [weak self] on in
                    if on { self?.pluginWindowReflow.insert(slotID) } else { self?.pluginWindowReflow.remove(slotID) }
                },
                onHidePlacementControls: onHide, onClose: onClose)
        }
        #endif
        if made == nil, locateSlot(slotID)?.slot.eqProfileID != nil {
            made = EQWindowController(
                title: pluginWindowTitle(slotID), slotID: slotID, model: self,
                placement: pluginWindowPlacement(slotID),
                showPlacementControls: showPlacementInPluginWindows,
                showGainStaging: pluginWindowGainStaging.contains(slotID),
                onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                onHidePlacementControls: onHide, onClose: onClose)
        }
        #if AUDIO_UNITS
        if made == nil, let unit = (effectNodes[slotID] as? AUNode)?.unit {
            made = AUWindowController(
                title: pluginWindowTitle(slotID), unit: unit, slotID: slotID, model: self,
                placement: pluginWindowPlacement(slotID),
                showPlacementControls: showPlacementInPluginWindows,
                showGainStaging: pluginWindowGainStaging.contains(slotID),
                onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                onHidePlacementControls: onHide,
                onClose: { [weak self] in
                    onClose()
                    self?.captureAudioUnitStates()
                })
        }
        #endif
        #if CLAP
        if made == nil, let node = clapNode(slotID), node.hasGUI {
            // The window takes the interface over (the place that showed it shows a note).
            claimCLAPInterface(slotID, place: "window")
            var error: String?
            made = CLAPWindowController(
                title: pluginWindowTitle(slotID), node: node, slotID: slotID, model: self,
                placement: pluginWindowPlacement(slotID),
                showPlacementControls: showPlacementInPluginWindows,
                showGainStaging: pluginWindowGainStaging.contains(slotID),
                onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                onHidePlacementControls: onHide,
                onClose: { [weak self] in
                    onClose()
                    self?.releaseCLAPInterface(slotID, place: "window")
                    self?.captureAudioUnitStates() // its settings into the slot
                }, error: &error)
            if made == nil {
                releaseCLAPInterface(slotID, place: "window")
                if let error { errorMessage = error }
            }
        }
        #endif
        guard let controller = made else { return }
        controller.onChange = { [weak self] in self?.rememberOpenWindow(slotID) }
        jsfxGraphicsWindows[slotID] = controller
        controller.show()
        rememberOpenWindow(slotID)
    }

    // MARK: Racks

    /// Key of a rack window: "all" for all chains, "pair-N" for the chain of one pair,
    /// "source-<chain key>" for the chain of a mixer source (its strip).
    static func rackKey(pair: Int?) -> String {
        pair.map { "pair-\($0)" } ?? "all"
    }

    static func rackKey(sourceChain key: String) -> String { "source-" + key }

    static func rackPair(key: String) -> Int? {
        key.hasPrefix("pair-") ? Int(key.dropFirst(5)) : nil
    }

    /// The chain key of a mixer source's rack.
    static func rackSourceChain(key: String) -> String? {
        key.hasPrefix("source-") ? String(key.dropFirst(7)) : nil
    }

    /// The chain index of a mixer source's or a mix's chain by its key (it moves when the
    /// mixes change); nil if no source runs through it now, or the mix is gone.
    func chainIndex(ofSourceChain key: String) -> Int? {
        if key.hasPrefix("mix:") { return UUID(uuidString: String(key.dropFirst(4))).flatMap { mixChain(of: $0) } }
        return mixSources.firstIndex { $0.chainKey == key }.map { sourceChain($0) }
    }

    /// Opens a chain's single view (an output's, a source's or a mix's chain).
    func showSingleView(rackPair: Int?, rackChain: String?) {
        showRack(key: rackChain.map { Self.rackKey(sourceChain: $0) } ?? Self.rackKey(pair: rackPair))
    }

    /// Opens the rack window of a mix's own chain.
    func showMixRack(_ mixID: UUID) {
        showRack(key: Self.rackKey(sourceChain: Self.mixChainKey(mixID)))
    }

    /// Opens a mix's own chain in the effects window.
    func openMixChain(_ mixID: UUID) {
        if let chain = mixChain(of: mixID) { showEffectsEditor(pair: chain) }
    }

    func rackPlacement(pair: Int?) -> RackPlacement { rackPlacement(key: Self.rackKey(pair: pair)) }

    func rackPlacement(key: String) -> RackPlacement {
        rackPlacements[key] ?? .normal
    }

    func setRackPlacement(_ placement: RackPlacement, pair: Int?) {
        setRackPlacement(placement, key: Self.rackKey(pair: pair))
    }

    func setRackPlacement(_ placement: RackPlacement, key: String) {
        rackPlacements[key] = placement
        #if !MINIMAL
        rackWindows[key]?.apply(placement)
        #endif
    }

    /// Opens a rack window: all chains side by side (`pair == nil`) or one pair's chain.
    /// Open racks reopen at launch (e.g. as desktop widgets).
    func showRack(pair: Int? = nil, activate: Bool = true) {
        showRack(key: Self.rackKey(pair: pair), activate: activate)
    }

    /// Opens the rack window of a mixer source's chain (its strip; a stereo mix application
    /// gets its settings for that first).
    func showSourceRack(_ source: MixSource, in mix: UUID) {
        if mix == stereoMix.id, !stereoMix.sources.contains(where: { $0.id == source.id }) {
            stereoMix.sources.append(source)
        }
        showRack(key: Self.rackKey(sourceChain: source.chainKey))
    }

    /// Opens a rack window by its key (see `rackKey`); nothing if what it shows isn't there
    /// (a pair the device doesn't have, a source in no mix).
    private func showRack(key: String, activate: Bool = true) {
        #if !MINIMAL
        // The rack with all chains is gone (racks show one chain each); one saved still opens
        // as the first pair's.
        if key == Self.rackKey(pair: nil) {
            if pairCount > 0 { showRack(key: Self.rackKey(pair: 0), activate: activate) }
            return
        }
        let pair = Self.rackPair(key: key)
        let sourceChain = Self.rackSourceChain(key: key)
        if let pair, pair >= pairCount { return }
        if let sourceChain, chainIndex(ofSourceChain: sourceChain) == nil { return }
        let rack = rackWindows[key] ?? RackWindowController(model: self, pair: pair, sourceChain: sourceChain) { [weak self] in
            guard let self else { return }
            self.rackWindows[key] = nil
            self.saveOpenRacks()
        }
        rackWindows[key] = rack
        rack.show(placement: rackPlacement(key: key), activate: activate)
        saveOpenRacks()
        #endif
    }

    /// Opens a rack window ("all", "pair-N", "source-…") at a saved position, size and placement.
    private func restoreRack(key: String, _ state: ChainPreset.RackWindowState) {
        #if !MINIMAL
        if let pair = Self.rackPair(key: key), pair >= pairCount { return }
        if let placement = RackPlacement(rawValue: state.placement) { rackPlacements[key] = placement }
        showRack(key: key, activate: false)
        rackWindows[key]?.restoreFrame(NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
        #endif
    }

    private func restoreRack(pair: Int, _ state: ChainPreset.RackWindowState) {
        #if !MINIMAL
        guard pair < pairCount else { return }
        if let placement = RackPlacement(rawValue: state.placement) {
            rackPlacements[Self.rackKey(pair: pair)] = placement
        }
        showRack(pair: pair, activate: false)
        rackWindows[Self.rackKey(pair: pair)]?.restoreFrame(
            NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
        #endif
    }

    private func saveOpenRacks() {
        #if !MINIMAL
        defaults.set(rackWindows.keys.sorted(), forKey: Keys.rackOpen)
        #endif
    }

    /// Position, size and placement of the open rack windows, by rack key (none in Minimal).
    private func openRackStates() -> [String: ChainPreset.RackWindowState] {
        #if !MINIMAL
        return rackWindows.mapValues(\.rackState)
        #else
        return [:]
        #endif
    }

    private func closeRacks(except keep: Set<String>) {
        #if !MINIMAL
        for key in rackWindows.keys where !keep.contains(key) { rackWindows[key]?.close() }
        #endif
    }

    // MARK: Plugin window placement

    func pluginWindowPlacement(_ slotID: UUID) -> RackPlacement {
        pluginWindowPlacements[slotID] ?? .normal
    }

    func setPluginWindowPlacement(_ placement: RackPlacement, for slotID: UUID) {
        pluginWindowPlacements[slotID] = placement
    }

    /// Per place and effect ("place|slot ID"): its interface, its controls or both (one below the
    /// other), as chosen in the rack's zoom menu; missing: the interface when it is here (or first
    /// comes here), else the controls.
    var rackInterfaceModes: [String: String] =
        (UserDefaults.standard.dictionary(forKey: "rackInterfaceModes") as? [String: String]) ?? [:] {
        didSet { defaults.set(rackInterfaceModes, forKey: "rackInterfaceModes") }
    }

    func rackInterfaceMode(_ slotID: UUID, place: String) -> RackInterfaceMode? {
        rackInterfaceModes["\(place)|\(slotID.uuidString)"].flatMap(RackInterfaceMode.init(rawValue:))
    }

    func setRackInterfaceMode(_ mode: RackInterfaceMode?, for slotID: UUID, place: String) {
        rackInterfaceModes["\(place)|\(slotID.uuidString)"] = mode?.rawValue
    }

    /// How each Audio Unit's interface is scaled (missing: automatically), by slot ID.
    var auScalings: [String: String] = (UserDefaults.standard.dictionary(forKey: "auInterfaceScaling") as? [String: String]) ?? [:] {
        didSet { defaults.set(auScalings, forKey: "auInterfaceScaling") }
    }

    func audioUnitScaling(_ slotID: UUID) -> AUScaling {
        auScalings[slotID.uuidString].flatMap(AUScaling.init(rawValue:)) ?? .automatic
    }

    func setAudioUnitScaling(_ scaling: AUScaling, for slotID: UUID) {
        auScalings[slotID.uuidString] = scaling == .automatic ? nil : scaling.rawValue
    }

    /// Whether the interface is scaled at all (not shown at its own size): not when chosen, nor
    /// (automatically) for a plugin running in a process of its own – it checks where the mouse
    /// is itself, so scaled its buttons would miss.
    func audioUnitScales(_ slotID: UUID) -> Bool {
        let scaling = audioUnitScaling(slotID)
        return scaling != .ownSize && !(scaling == .automatic && remoteAudioUnits.contains(slotID))
    }

    /// Audio Units whose interface comes from a process of their own (seen when it was shown).
    var remoteAudioUnits: Set<UUID> = []

    /// The note for such a plugin, where its interface is shown.
    static let remoteAudioUnitNote = String(localized: "This plugin runs in a process of its own (macOS does that for some plugins, e.g. Intel ones under Rosetta). It checks where the mouse is itself, so it is shown at its own size – scaled, its buttons would miss.")

    /// Whether the effect's plugin can be loaded anew (`reloadPlugin`).
    func canReloadPlugin(_ slotID: UUID) -> Bool {
        #if AUDIO_UNITS
        if effectNodes[slotID] is AUNode { return true }
        #endif
        #if CLAP
        if effectNodes[slotID] is CLAPNode { return true }
        #endif
        return effectNodes[slotID] is JSFXNode
    }

    /// Loads an effect's plugin anew with its current state – for a plugin whose interface got
    /// stuck (drawn wrongly after moving between places or scaling). Its window opens again with
    /// it; the other places show the new one.
    func reloadPlugin(_ slotID: UUID) {
        #if AUDIO_UNITS
        if effectNodes[slotID] is AUNode {
            let windowOpen = jsfxGraphicsWindows[slotID] != nil
            auReloads.remove(slotID)
            if reloadAudioUnitForInterface(slotID, place: windowOpen ? "window" : "reload") {
                auInterfaceOwners[slotID] = nil
            }
            return
        }
        #endif
        #if CLAP
        if effectNodes[slotID] is CLAPNode {
            // Its state into the slot, then a new instance from it; its window opens again.
            let windowOpen = jsfxGraphicsWindows[slotID] != nil
            captureCLAPStates(onlyChanged: false)
            jsfxGraphicsWindows[slotID]?.close()
            clapGUIOwners[slotID] = nil
            effectNodes[slotID] = nil
            failedCLAP[slotID] = nil
            pushEffects()
            if windowOpen {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.openJSFXGraphics(slotID) } }
            }
            return
        }
        #endif
        if effectNodes[slotID] is JSFXNode { reloadJSFX(slotID) }
    }

    @ObservationIgnored private var jsfxStateTimer: Timer?

    /// Copies the JSFX plugins' own saved data (`@serialize`) into their slots, so it is kept with
    /// the chains, scenes and between launches (like the Audio Units' states).
    func captureJSFXStates() {
        capturingStates = true
        defer { capturingStates = false }
        for (id, node) in effectNodes {
            guard let jsfx = node as? JSFXNode, let found = locateSlot(id),
                  let data = jsfx.savedState()?.data, !data.isEmpty, data != found.slot.jsfxData else { continue }
            updateSlot(id, in: found.pair) { $0.jsfxData = data }
        }
    }

    /// Loads the plugin file again (e.g. after editing it in a text editor). Slider values stay.
    func reloadJSFX(_ slotID: UUID) {
        effectNodes[slotID] = nil
        failedJSFX[slotID] = nil
        pushEffects()
    }

    private func chooseJSFXFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a JSFX plugin")
        panel.message = String(localized: "JSFX files often have no file extension, or end in .jsfx.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // Start in the first search folder that exists (REAPER's Effects folder by default).
        if let folder = jsfxFolders.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            panel.directoryURL = URL(fileURLWithPath: folder)
        }
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Returns a running node for a JSFX slot: the existing one if file and sample rate still
    /// match, otherwise a freshly loaded one. Records load errors.
    #if JSFX
    private func jsfxNode(for slot: EffectSlot, path: String, sliders: [Int: Double], sampleRate: Double) -> JSFXNode? {
        if let node = effectNodes[slot.id] as? JSFXNode, node.path == path, node.sampleRate == sampleRate {
            // Audio stopped: nothing would take the queued values, so set them right away.
            node.setSliders(sliders, immediately: !isRunning)
            return node
        }
        if let failed = failedJSFX[slot.id], failed.path == path, failed.sampleRate == sampleRate {
            return nil // already failed with this file; don't retry on every change
        }
        do {
            let node = try JSFXNode(path: path, sampleRate: sampleRate, blockSize: EffectEngine.maxFrames)
            // Its own saved data first (plugins like ReEQ keep their settings there), then the sliders.
            if let data = slot.jsfxData, !data.isEmpty { node.loadState(sliders: sliders, data: data) }
            node.setSliders(sliders, immediately: true) // not running yet: set them right away
            jsfxErrors[slot.id] = nil
            failedJSFX[slot.id] = nil
            return node
        } catch {
            jsfxErrors[slot.id] = error.localizedDescription
            failedJSFX[slot.id] = (path, sampleRate)
            return nil
        }
    }
    #endif

    // MARK: CLAP

    #if CLAP
    /// Slots whose CLAP effect couldn't be loaded (with this ID and rate): not tried again on
    /// every change.
    private var failedCLAP: [UUID: (id: String, sampleRate: Double)] = [:]
    /// The parameter values last handed to each CLAP effect from its slot (only changes of the
    /// slot's values – a loaded chain, a scene, a slider – go to the plugin, never stale ones).
    private var appliedCLAPParams: [UUID: [Int: Double]] = [:]

    private func clapNode(for slot: EffectSlot, id: String, name: String, params: [Int: Double], state: Data?,
                          sampleRate: Double) -> CLAPNode? {
        if let node = effectNodes[slot.id] as? CLAPNode, node.pluginID == id, node.sampleRate == sampleRate {
            // The slot's values changed (a loaded chain, a scene): to the plugin.
            if appliedCLAPParams[slot.id] != params {
                let before = appliedCLAPParams[slot.id] ?? [:]
                for (param, value) in params where before[param] != value { node.set(UInt32(clamping: param), value) }
                appliedCLAPParams[slot.id] = params
            }
            return node
        }
        if let failed = failedCLAP[slot.id], failed.id == id, failed.sampleRate == sampleRate { return nil }
        // Another sample rate: a new instance takes the current settings over.
        let current = effectNodes[slot.id] as? CLAPNode
        let values = current?.values ?? params
        let saved = current?.stateData ?? state
        do {
            let node = try CLAPNode(id: id, name: name, values: values, state: saved, sampleRate: sampleRate,
                                    blockSize: EffectEngine.maxFrames)
            jsfxErrors[slot.id] = nil
            failedCLAP[slot.id] = nil
            appliedCLAPParams[slot.id] = params
            // Moved from the plugin's other format without its state: its values by name.
            if let source = pendingFormatParams.removeValue(forKey: slot.id) {
                let target = node.params.map { PluginFormats.Parameter(name: $0.name, min: $0.min, max: $0.max,
                                                                       value: node.value($0.id) ?? $0.defaultValue) }
                let transferred = PluginFormats.transfer(from: source, to: target)
                for (index, value) in transferred { node.set(node.params[index].id, value) }
                formatNotes[slot.id] = String(localized: "Taken over from the other format: \(transferred.count) of \(source.count) parameters (by name); the rest of its settings start fresh.")
                // Kept with the slot at the next state copy.
            }
            return node
        } catch {
            jsfxErrors[slot.id] = error.localizedDescription
            failedCLAP[slot.id] = (id, sampleRate)
            return nil
        }
    }

    /// Which place shows each CLAP effect's interface ("window", "effects", "rack", a mixer
    /// strip's): a plugin has one interface, shown in one place at a time.
    private(set) var clapGUIOwners: [UUID: String] = [:]

    /// Brings a CLAP effect's interface to `place` (its window closes if it showed it).
    func claimCLAPInterface(_ slotID: UUID, place: String) {
        guard clapGUIOwners[slotID] != place else { return }
        if clapGUIOwners[slotID] == "window", place != "window" { jsfxGraphicsWindows[slotID]?.close() }
        clapGUIOwners[slotID] = place
    }

    /// `place` no longer shows the interface (another place may take it).
    func releaseCLAPInterface(_ slotID: UUID, place: String) {
        if clapGUIOwners[slotID] == place { clapGUIOwners[slotID] = nil }
    }

    /// The running CLAP effect of a slot (nil while it isn't loaded).
    func clapNode(_ slotID: UUID) -> CLAPNode? {
        effectNodes[slotID] as? CLAPNode
    }

    /// Appends a CLAP effect to a chain; returns its slot ID.
    @discardableResult
    func addCLAP(id: String, name: String, to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let slot = EffectSlot(kind: .clap(id: id, name: name, params: [:], state: nil))
        updateChain(for: pair) { $0.append(slot) }
        return slot.id
    }

    /// Replaces an effect by a CLAP effect (keeping its place, bypass and gain staging).
    func replaceWithCLAP(_ slotID: UUID, in pair: Int, id: String, name: String) {
        updateSlot(slotID, in: pair) { $0.kind = .clap(id: id, name: name, params: [:], state: nil) }
    }

    /// Sets a CLAP effect's parameter (live) and keeps it with the slot.
    func setCLAPParam(_ param: UInt32, to value: Double, slot slotID: UUID) {
        clapNode(slotID)?.set(param, value)
        guard let found = locateSlot(slotID), case .clap(let id, let name, var params, let state) = found.slot.kind else { return }
        params[Int(param)] = value
        updateSlot(slotID, in: found.pair) { $0.kind = .clap(id: id, name: name, params: params, state: state) }
    }

    /// The installed CLAP effects (looked for once).
    func availableCLAPEffects(rescan: Bool = false) -> [CLAPEffect] {
        if rescan { CLAPHost.rescan() }
        return CLAPHost.installed()
    }

    /// More folders with CLAP effects, besides the usual ones.
    var clapFolders: [String] = UserDefaults.standard.stringArray(forKey: "clapFolders") ?? [] {
        didSet {
            defaults.set(clapFolders, forKey: "clapFolders")
            CLAPHost.setFolders(clapFolders)
        }
    }

    func addCLAPFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add a CLAP folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !clapFolders.contains($0) }
        if !new.isEmpty { clapFolders += new }
    }

    func removeCLAPFolder(_ folder: String) {
        clapFolders.removeAll { $0 == folder }
    }

    func revealCLAPFolder() {
        try? FileManager.default.createDirectory(at: CLAPHost.userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(CLAPHost.userFolder)
    }
    #endif

    #if CLAP && AUDIO_UNITS
    /// The same plugin in the other format, installed: a CLAP effect for an Audio Unit, or an
    /// Audio Unit for a CLAP effect (see `PluginFormats`).
    enum FormatAlternative {
        case clap(CLAPEffect)
        case audioUnit(AUComponent)

        var formatName: String {
            switch self {
            case .clap: return "CLAP"
            case .audioUnit: return "Audio Unit"
            }
        }
    }

    /// The installed Audio Units, kept a minute (asking macOS takes a moment; menus ask often).
    private var cachedAudioUnits: (time: Date, units: [AUComponent])?

    private var installedAudioUnits: [AUComponent] {
        if let cached = cachedAudioUnits, Date().timeIntervalSince(cached.time) < 60 { return cached.units }
        let units = availableAudioUnits()
        cachedAudioUnits = (Date(), units)
        return units
    }

    func formatAlternative(for slot: EffectSlot) -> FormatAlternative? {
        switch slot.kind {
        case .audioUnit(let component, _):
            return CLAPHost.installed().first {
                PluginFormats.isSamePlugin(name: component.name, vendor: component.manufacturerName,
                                           clapName: $0.name, clapVendor: $0.vendor, clapID: $0.id)
            }.map { .clap($0) }
        case .clap(let id, let name, _, _):
            let vendor = CLAPHost.installed().first { $0.id == id }?.vendor
            return installedAudioUnits.first {
                PluginFormats.isSamePlugin(name: $0.name, vendor: $0.manufacturerName, clapName: name, clapVendor: vendor, clapID: id)
            }.map { .audioUnit($0) }
        default:
            return nil
        }
    }

    /// Whether a slot's plugin couldn't be loaded (e.g. it isn't installed here).
    func pluginFailed(_ slotID: UUID) -> Bool {
        auErrors[slotID] != nil || jsfxErrors[slotID] != nil
    }

    /// Puts the same plugin in its other format in the slot's place (bypass, gain staging and
    /// dry/wet stay): with its whole state if the plugin keeps the same in both (JUCE), else its
    /// parameters by name (when it was loaded). A note in the effects window says which.
    func useOtherFormat(_ slotID: UUID) {
        captureAudioUnitStates() // the latest settings into the slots
        guard let found = locateSlot(slotID), let alternative = formatAlternative(for: found.slot) else { return }
        let pair = found.pair
        formatNotes[slotID] = nil
        switch (found.slot.kind, alternative) {
        case (.audioUnit(let component, let state), .clap(let effect)):
            let clapState = state.flatMap(PluginFormats.clapState(fromAudioUnitState:))
            if clapState == nil {
                let parameters = (audioUnit(slotID)?.parameterTree?.allParameters ?? []).filter { $0.flags.contains(.flag_IsWritable) }
                pendingFormatParams[slotID] = parameters.map {
                    PluginFormats.Parameter(name: $0.displayName, min: Double($0.minValue), max: Double($0.maxValue), value: Double($0.value))
                }
            }
            NSLog("MasterChain: %@ (AU) → CLAP %@ (%@)", component.name, effect.id, clapState == nil ? "parameters" : "state")
            updateSlot(slotID, in: pair) { $0.kind = .clap(id: effect.id, name: effect.name, params: [:], state: clapState) }
            if clapState != nil {
                formatNotes[slotID] = String(localized: "Taken over from the Audio Unit with its whole state.")
            } else if pendingFormatParams[slotID]?.isEmpty != false {
                pendingFormatParams[slotID] = nil
                formatNotes[slotID] = String(localized: "The Audio Unit's settings couldn't be taken over (it isn't loaded, and its state isn't readable for the other format): the CLAP effect starts with its defaults.")
            }
        case (.clap(let id, _, _, let state), .audioUnit(let component)):
            let auState = state.flatMap {
                PluginFormats.audioUnitState(fromCLAPState: $0, type: component.type, subtype: component.subtype,
                                             manufacturer: component.manufacturer, name: component.name)
            }
            // The state is JUCE's for JUCE plugins only: the values by name go along in any case
            // when the CLAP effect is loaded (they win where the state didn't apply).
            if let node = clapNode(slotID) {
                pendingFormatParams[slotID] = node.params.map {
                    PluginFormats.Parameter(name: $0.name, min: $0.min, max: $0.max, value: node.value($0.id) ?? $0.defaultValue)
                }
            }
            NSLog("MasterChain: CLAP %@ → %@ (AU)", id, component.name)
            updateSlot(slotID, in: pair) { $0.kind = .audioUnit(component, state: auState) }
            if pendingFormatParams[slotID] == nil {
                formatNotes[slotID] = auState != nil
                    ? String(localized: "Taken over from the CLAP effect with its state (if the plugin keeps the same in both formats).")
                    : String(localized: "The CLAP effect's settings couldn't be taken over: the Audio Unit starts with its defaults.")
            }
        default:
            return
        }
    }
    #endif

    /// Copies the CLAP effects' current parameters and state into their slots (saved with the
    /// chains and between launches), like `captureAudioUnitStates`.
    private func captureCLAPStates(onlyChanged: Bool) {
        #if CLAP
        for (id, node) in effectNodes {
            guard let clap = node as? CLAPNode, let found = locateSlot(id),
                  case .clap(let pluginID, let name, let oldParams, let oldState) = found.slot.kind else { continue }
            let params = clap.values
            // The periodic copy reads the whole state only when a parameter changed.
            if onlyChanged && params == oldParams { continue }
            let state = clap.stateData ?? oldState
            guard params != oldParams || state != oldState else { continue }
            appliedCLAPParams[id] = params
            updateSlot(id, in: found.pair) { $0.kind = .clap(id: pluginID, name: name, params: params, state: state) }
        }
        #endif
    }

    /// Whether a slot runs a CLAP effect with a window of its own.
    func clapHasWindow(_ slotID: UUID) -> Bool {
        #if CLAP
        return clapNode(slotID)?.hasGUI == true
        #else
        return false
        #endif
    }

    /// Whether a slot runs an Audio Unit right now (it then has its own window).
    func isRunningAudioUnit(_ slotID: UUID) -> Bool {
        #if AUDIO_UNITS
        return effectNodes[slotID] is AUNode
        #else
        return false
        #endif
    }

    /// Copies the Audio Units' current settings into their slots, so they are saved (with the
    /// chains and between launches). `onlyChanged`: only units whose parameters changed since
    /// (the periodic copy – reading a state can make a plugin's audio wait).
    /// `quitting`: while the app quits – units that crashed then before are left out (their
    /// state was copied while running, every 30 seconds).
    func captureAudioUnitStates(onlyChanged: Bool = false, quitting: Bool = false) {
        do {
            capturingStates = true
            defer { capturingStates = false }
            captureCLAPStates(onlyChanged: onlyChanged)
        }
        #if AUDIO_UNITS
        capturingStates = true
        defer { capturingStates = false }
        let skipped = Set(defaults.stringArray(forKey: Keys.auCrashedAtQuit) ?? [])
        for (id, node) in effectNodes {
            guard let au = node as? AUNode, !onlyChanged || au.hasUnsavedChanges else { continue }
            let name = "\(au.component.manufacturerName) \(au.component.name)"
            if quitting {
                if skipped.contains(name) { continue }
                // If reading the state crashes the app (some plugins, e.g. Native Instruments'
                // Raum, while quitting), the next launch knows which one it was.
                defaults.set(name, forKey: Keys.auReadingStateAtQuit)
                defaults.synchronize()
            }
            let data = au.stateData
            if quitting { defaults.removeObject(forKey: Keys.auReadingStateAtQuit) }
            guard let data, let found = locateSlot(id),
                  case .audioUnit(let component, let old) = found.slot.kind, old != data else { continue }
            updateSlot(id, in: found.pair) { $0.kind = .audioUnit(component, state: data) }
        }
        #endif
    }

    /// A unit whose state was being read when the app last quit crashed it: leave it out then.
    private func noteAudioUnitCrashedAtQuit() {
        guard let name = defaults.string(forKey: Keys.auReadingStateAtQuit) else { return }
        defaults.removeObject(forKey: Keys.auReadingStateAtQuit)
        var crashed = defaults.stringArray(forKey: Keys.auCrashedAtQuit) ?? []
        if !crashed.contains(name) { crashed.append(name) }
        defaults.set(crashed, forKey: Keys.auCrashedAtQuit)
        NSLog("MasterChain: %@ crashed while its state was read at quit; it is left out at quit from now on", name)
    }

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
    private var extraAudioUnits: [AUComponent] = []

    /// Registers the Audio Units of `auFolders` (at launch, before chains load them).
    func registerExtraAudioUnits() {
        extraAudioUnits = AUFolders.register(auFolders)
    }

    func addAudioUnitFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add an Audio Unit folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !auFolders.contains($0) }
        if !new.isEmpty { auFolders += new }
    }

    /// Takes a folder out of the list (its Audio Units stay registered until MasterChain quits).
    func removeAudioUnitFolder(_ folder: String) {
        auFolders.removeAll { $0 == folder }
    }

    func revealAudioUnitFolder() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Audio/Plug-Ins/Components", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// Audio Unit effects installed on this Mac, by manufacturer and name.
    func availableAudioUnits() -> [AUComponent] {
        let manager = AVAudioUnitComponentManager.shared()
        let found = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect].flatMap { type in
            manager.components(matching: AudioComponentDescription(componentType: type, componentSubType: 0,
                                                                   componentManufacturer: 0, componentFlags: 0,
                                                                   componentFlagsMask: 0))
        }
        let known = found.map { c in
            let d = c.audioComponentDescription
            return AUComponent(type: d.componentType, subtype: d.componentSubType, manufacturer: d.componentManufacturer,
                               name: c.name, manufacturerName: c.manufacturerName)
        }
        // And the ones of the extra folders macOS doesn't list (effects only).
        let effectTypes: Set<UInt32> = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect]
        let extra = extraAudioUnits.filter { unit in
            effectTypes.contains(unit.type) && !known.contains { $0.isSamePlugin(as: unit) }
        }
        return (known + extra)
        .sorted { ($0.manufacturerName.lowercased(), $0.name.lowercased()) < ($1.manufacturerName.lowercased(), $1.name.lowercased()) }
    }

    @discardableResult
    func addAudioUnit(_ component: AUComponent, to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let slot = EffectSlot(kind: .audioUnit(component, state: nil))
        updateChain(for: pair) { $0.append(slot) }
        return slot.id
    }

    /// The running Audio Unit of a slot (`nil` while loading or if it failed).
    /// Replaces an effect by an Audio Unit (keeping its place, bypass and gain staging).
    func replaceWithAudioUnit(_ slotID: UUID, in pair: Int, component: AUComponent) {
        updateSlot(slotID, in: pair) { $0.kind = .audioUnit(component, state: nil) }
    }

    func audioUnit(_ slotID: UUID) -> AUAudioUnit? {
        (effectNodes[slotID] as? AUNode)?.unit
    }

    /// The last render error of a running Audio Unit (`nil` if it renders fine).
    func audioUnitRenderError(_ slotID: UUID) -> OSStatus? {
        (effectNodes[slotID] as? AUNode)?.renderError
    }

    /// The interface of a slot's Audio Unit for the effects window: the kept one, or a new one
    /// requested from the unit (`nil` if it has none).
    /// `place` tells apart the places showing it at the same time (effects window, rack): a
    /// view can only be in one place, so each gets an interface of its own.
    /// Changes when an interface moved from one place to another (the places then refresh).
    private(set) var auInterfaceRevision = 0
    /// Natural size of each Audio Unit's interface (for the rack's zoom and width).
    private(set) var auInterfaceSizes: [UUID: CGSize] = [:]

    func setAudioUnitInterfaceSize(_ size: CGSize, for slotID: UUID) {
        if auInterfaceSizes[slotID] != size { auInterfaceSizes[slotID] = size }
    }

    /// A picture of the slot's interface where another place shows it (for a live preview);
    /// `nil` if none is on screen. Interfaces from another process (AUv3) may come out empty.
    func audioUnitInterfaceSnapshot(_ slotID: UUID, place: String) -> NSImage? {
        guard audioUnitInterfaceShownElsewhere(slotID, place: place), let kept = auControllers[slotID] else { return nil }
        if let last = auSnapshots[slotID], Date().timeIntervalSince(last.time) < 1 { return last.image }
        let view = kept.controller.view
        // Only from a window that's actually on screen (no work for hidden or covered ones).
        guard let window = view.window, window.isVisible, window.occlusionState.contains(.visible),
              view.bounds.width > 1, view.bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return auSnapshots[slotID]?.image }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        auSnapshots[slotID] = (Date(), image)
        return image
    }

    /// The place that shows the slot's interface now (nil: none).
    func audioUnitInterfaceOwner(_ slotID: UUID) -> String? {
        auInterfaceOwners[slotID]
    }

    /// Whether another place than `place` shows the slot's interface right now.
    func audioUnitInterfaceShownElsewhere(_ slotID: UUID, place: String) -> Bool {
        guard auControllers[slotID] != nil, let owner = auInterfaceOwners[slotID] else { return false }
        return owner != place
    }

    /// Brings a slot's interface to `place` (asked for there: opening its window, choosing
    /// "Interface", clicking a preview); the place that showed it then shows a preview.
    func claimAudioUnitInterface(_ slotID: UUID, place: String) {
        guard auInterfaceOwners[slotID] != place else { return }
        auInterfaceOwners[slotID] = place
        auInterfaceRevision += 1
    }

    /// Gives up a place's interface (its window closed): another place can show it then.
    func releaseAudioUnitInterface(_ slotID: UUID, place: String) {
        guard auInterfaceOwners[slotID] == place else { return }
        auInterfaceOwners[slotID] = nil
        auInterfaceRevision += 1
    }

    /// The slot's interface for `place`, if it is shown there: the place that asks first (or
    /// claims it) shows it; the others get `nil` and show a preview with a click to bring it.
    func audioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String,
                            completion: @escaping (NSViewController?) -> Void) {
        let unitID = ObjectIdentifier(unit) // not the unit itself: it isn't Sendable
        var closedHere = false
        if let kept = auControllers[slotID], kept.unit == unitID {
            if auInterfaceOwners[slotID] == nil { auInterfaceOwners[slotID] = place }
            guard auInterfaceOwners[slotID] == place else {
                completion(nil)
                return
            }
            if !auHandedOut.contains(slotID) {
                auHandedOut.insert(slotID)
                completion(kept.controller)
                return
            }
            // Shown somewhere already: it moves here directly, without leaving a window (the
            // place it leaves, or the parking window, gives it up as it is added here).
            if Self.movesAudioUnitInterfaces {
                NSLog("MasterChain: Audio Unit interface moves to %@", place)
                completion(kept.controller)
                return
            }
            // Shown somewhere already: an interface never moves to another view – plugins
            // made with iPlug2 (e.g. Analog Obsession's) free their graphics when their view
            // leaves a window and crash when it's shown again. Close it, ask for a new one –
            // a moment later, once the place that showed it let it go (some units hand out a
            // new one only then).
            kept.controller.view.removeFromSuperview()
            auClosedControllers[slotID] = WeakController(kept.controller)
            auControllers[slotID] = nil
            auHandedOut.remove(slotID)
            closedHere = true
        }
        if auWithoutInterface.contains(unitID) {
            completion(nil)
            return
        }
        if auInterfaceRequests[slotID] != nil {
            auInterfaceRequests[slotID]?.append((place, completion))
            return
        }
        auInterfaceRequests[slotID] = [(place, completion)]
        requestAudioUnitInterface(slotID, unit: unit, place: place, delay: closedHere ? 0.25 : 0, attempt: 0)
    }

    /// Asks the unit for an interface and hands it to the places waiting. A unit that gave one
    /// before and gives none now (it may give out only one until the old one is gone) is asked
    /// again a little later, a few times – never marked as having none.
    private func requestAudioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String, delay: Double, attempt: Int) {
        let unitID = ObjectIdentifier(unit)
        let ask = { [weak self] in
            // The slot got another unit (or none) meanwhile: nothing to ask.
            guard let self, let current = self.audioUnit(slotID), ObjectIdentifier(current) == unitID else {
                for request in self?.auInterfaceRequests.removeValue(forKey: slotID) ?? [] { request.completion(nil) }
                return
            }
            current.requestViewController { [weak self] controller in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        // The one closed before, handed out again: never shown again (iPlug2
                        // plugins crash when their view comes back) – as if none.
                        var controller = controller
                        if let controller0 = controller, self.auClosedControllers[slotID]?.value === controller0 {
                            NSLog("MasterChain: the Audio Unit handed out its closed interface again")
                            controller = nil
                        }
                        if controller == nil, self.auHadInterface.contains(unitID) {
                            if attempt < 1 {
                                NSLog("MasterChain: the Audio Unit gave no interface (attempt %ld); asking again", attempt + 1)
                                self.requestAudioUnitInterface(slotID, unit: current, place: place, delay: 0.4, attempt: attempt + 1)
                                return
                            }
                            // It gives out only one: a fresh instance (same state) gives a new one.
                            if !self.auFreshUnits.contains(unitID), self.reloadAudioUnitForInterface(slotID, place: place) {
                                for request in self.auInterfaceRequests.removeValue(forKey: slotID) ?? [] { request.completion(nil) }
                                return
                            }
                        }
                        self.handOutAudioUnitInterface(slotID, unitID: unitID, controller: controller)
                    }
                }
            }
        }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { ask() } }
        } else {
            ask()
        }
    }

    /// Audio Unit interfaces move between places as they are (default), instead of being closed
    /// and asked for anew (`defaults write de.masterchain.app auMoveInterfaces -bool NO`).
    static var movesAudioUnitInterfaces: Bool {
        UserDefaults.standard.object(forKey: "auMoveInterfaces") as? Bool ?? true
    }

    /// Loads the slot's unit anew (its current state, same sample rate) – for a unit that gives
    /// out only one interface. A plugin window that asked opens again with the new unit.
    private func reloadAudioUnitForInterface(_ slotID: UUID, place: String) -> Bool {
        guard let node = effectNodes[slotID] as? AUNode, !auReloads.contains(slotID) else { return false }
        NSLog("MasterChain: loading the Audio Unit anew for a new interface")
        auReloads.insert(slotID)
        if place == "window" { auReopenWindows.insert(slotID) }
        loadAudioUnit(slotID, component: node.component, state: node.stateData, sampleRate: node.sampleRate)
        return true
    }

    /// The unit's answer: kept, and handed to the place that shows it (the others get nil).
    private func handOutAudioUnitInterface(_ slotID: UUID, unitID: ObjectIdentifier, controller: NSViewController?) {
        let waiting = auInterfaceRequests.removeValue(forKey: slotID) ?? []
        if let controller {
            auControllers[slotID] = (unitID, controller)
            auHadInterface.insert(unitID)
            // A fresh instance gave its interface: when it gives none later, it may be loaded
            // anew again (only one that gives none at all isn't, so it can't go round in circles).
            auFreshUnits.remove(unitID)
            if auInterfaceOwners[slotID] == nil { auInterfaceOwners[slotID] = waiting.first?.place }
        } else if !auHadInterface.contains(unitID) {
            auWithoutInterface.insert(unitID)
        }
        let owner = auInterfaceOwners[slotID]
        for request in waiting {
            let given = request.place == owner ? controller : nil
            if given != nil { auHandedOut.insert(slotID) }
            request.completion(given)
        }
    }

    // MARK: Audio Unit presets

    /// Where user presets of an Audio Unit live: ~/Library/Audio/Presets/<manufacturer>/<name>,
    /// as `.aupreset` files (the unit's full state) – the folder Logic and GarageBand use too.
    private func auPresetFolder(_ component: AUComponent) -> URL {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Audio/Presets", isDirectory: true)
            .appendingPathComponent(clean(component.manufacturerName), isDirectory: true)
            .appendingPathComponent(clean(component.name), isDirectory: true)
    }

    /// The unit's own presets and the user's `.aupreset` files, by name.
    func audioUnitPresets(_ slotID: UUID) -> (factory: [AUAudioUnitPreset], user: [URL]) {
        _ = fileRevision
        guard let node = effectNodes[slotID] as? AUNode else { return ([], []) }
        let files = (try? FileManager.default.contentsOfDirectory(at: auPresetFolder(node.component), includingPropertiesForKeys: nil)) ?? []
        let user = files.filter { $0.pathExtension == "aupreset" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        return (node.unit.factoryPresets ?? [], user)
    }

    func applyAudioUnitPreset(_ preset: AUAudioUnitPreset, slot slotID: UUID) {
        guard let node = effectNodes[slotID] as? AUNode else { return }
        node.unit.currentPreset = preset
        node.notifyParametersChanged()
        captureAudioUnitStates()
        captureJSFXStates()
    }

    func applyAudioUnitPreset(file url: URL, slot slotID: UUID) {
        guard let node = effectNodes[slotID] as? AUNode,
              let data = try? Data(contentsOf: url),
              let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            errorMessage = String(localized: "The preset could not be loaded.")
            return
        }
        node.unit.fullState = state
        node.notifyParametersChanged() // so the plugin's interface shows the new values
        captureAudioUnitStates()
        captureJSFXStates()
    }

    /// Asks for a name and saves the unit's current settings as an `.aupreset` file.
    func saveAudioUnitPreset(slot slotID: UUID) {
        guard let node = effectNodes[slotID] as? AUNode, let state = node.unit.fullState else { return }
        guard let name = Self.askForName(title: String(localized: "Save preset"),
                                         message: String(localized: "Saves the current settings of “\(node.component.name)”."),
                                         defaultName: "") else { return }
        let folder = auPresetFolder(node.component)
        let url = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".aupreset")
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        var preset = state
        preset["name"] = name
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: preset, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            fileRevision += 1 // menus list the presets
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAudioUnitPreset(file url: URL) {
        guard Self.confirm(String(localized: "Delete the preset “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        fileRevision += 1
    }

    func revealAudioUnitPresets(slot slotID: UUID) {
        guard let node = effectNodes[slotID] as? AUNode else { return }
        let folder = auPresetFolder(node.component)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }


    private func auNode(for slot: EffectSlot, component: AUComponent, state: Data?, sampleRate: Double) -> AUNode? {
        if let node = effectNodes[slot.id] as? AUNode, node.component.isSamePlugin(as: component), node.sampleRate == sampleRate,
           !(auReloads.contains(slot.id) && loadedAUs[slot.id] != nil) {
            return node
        }
        if let loaded = loadedAUs[slot.id], loaded.component.isSamePlugin(as: component), loaded.sampleRate == sampleRate {
            loadedAUs[slot.id] = nil
            if auReloads.remove(slot.id) != nil { auFreshUnits.insert(ObjectIdentifier(loaded.unit.auAudioUnit)) }
            do {
                let node = try AUNode(unit: loaded.unit, component: component, sampleRate: sampleRate, maxFrames: EffectEngine.maxFrames)
                // Again after initializing: some units reset their state then.
                if loaded.state != nil {
                    AUNode.applyState(loaded.state, to: node.unit)
                    node.notifyParametersChanged()
                }
                // Moved from the plugin's other format without its state: its values by name.
                if let source = pendingFormatParams.removeValue(forKey: slot.id) {
                    let parameters = (node.unit.parameterTree?.allParameters ?? []).filter { $0.flags.contains(.flag_IsWritable) }
                    let target = parameters.map { PluginFormats.Parameter(name: $0.displayName, min: Double($0.minValue),
                                                                          max: Double($0.maxValue), value: Double($0.value)) }
                    let values = PluginFormats.transfer(from: source, to: target)
                    for (index, value) in values { parameters[index].value = AUValue(value) }
                    node.notifyParametersChanged()
                    formatNotes[slot.id] = String(localized: "Taken over from the other format: \(values.count) of \(source.count) parameters (by name); the rest of its settings start fresh.")
                }
                auErrors[slot.id] = nil
                return node
            } catch {
                auErrors[slot.id] = error.localizedDescription
                failedAUs[slot.id] = (component, sampleRate)
                return nil
            }
        }
        if let failed = failedAUs[slot.id], failed.component.isSamePlugin(as: component), failed.sampleRate == sampleRate {
            return nil
        }
        // A new sample rate needs a new instance; it takes over the current settings.
        let current = (effectNodes[slot.id] as? AUNode)?.stateData ?? state
        loadAudioUnit(slot.id, component: component, state: current, sampleRate: sampleRate)
        return nil
    }

    /// Instantiates an Audio Unit in the background (AUv3 out of process, AUv2 in process);
    /// when it's ready, the chain is rebuilt with it.
    private func loadAudioUnit(_ slotID: UUID, component: AUComponent, state: Data?, sampleRate: Double) {
        guard loadingAUs[slotID] != sampleRate else { return }
        loadingAUs[slotID] = sampleRate
        let description = AudioComponentDescription(componentType: component.type, componentSubType: component.subtype,
                                                    componentManufacturer: component.manufacturer,
                                                    componentFlags: 0, componentFlagsMask: 0)
        AVAudioUnit.instantiate(with: description, options: []) { [weak self] unit, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.loadingAUs[slotID] == sampleRate else { return }
                    self.loadingAUs[slotID] = nil
                    guard let unit else {
                        // Loaded anew for an interface: the running one stays.
                        if self.auReloads.remove(slotID) != nil {
                            self.auReopenWindows.remove(slotID)
                            NSLog("MasterChain: the Audio Unit could not be loaded anew; it keeps running")
                            return
                        }
                        self.auErrors[slotID] = error?.localizedDescription
                            ?? String(localized: "The Audio Unit could not be loaded. Is it still installed?")
                        self.failedAUs[slotID] = (component, sampleRate)
                        return
                    }
                    AUNode.applyState(state, to: unit.auAudioUnit)
                    self.loadedAUs[slotID] = (unit, component, sampleRate, state)
                    self.pushEffects()
                }
            }
        }
    }
    #endif

    var isEffectsEditorVisible: Bool { effectsWindow.isVisible }

    func hideEffectsEditor() {
        effectsWindow.hide()
    }

    /// Whether a rack window is open (`pair == nil`: the rack with all chains).
    func isRackOpen(pair: Int?) -> Bool {
        #if !MINIMAL
        return rackWindows[Self.rackKey(pair: pair)] != nil
        #else
        return false
        #endif
    }

    func closeRack(pair: Int?) {
        #if !MINIMAL
        rackWindows[Self.rackKey(pair: pair)]?.close()
        #endif
    }

    func showEffectsEditor(pair: Int? = nil, slot: UUID? = nil) {
        effectsWindow.show(pair: pair, slot: slot)
    }

    // MARK: EQ settings

    func eqProfile(_ id: UUID?) -> EQProfile? {
        eqProfiles.first { $0.id == id }
    }

    func updateEQProfile(_ id: UUID, _ change: (inout EQProfile) -> Void) {
        guard let index = eqProfiles.firstIndex(where: { $0.id == id }) else { return }
        change(&eqProfiles[index])
    }

    /// Drops EQ settings no chain of any device refers to (e.g. old shared profiles after
    /// every EQ got its own copy).
    private func pruneUnusedEQSettings() {
        let all = Set(eqProfiles.map(\.id))
        var used = Set((pairEffects + sourceChains.map(\.effects)).flatMap { $0.compactMap(\.eqProfileID) })
        for data in (defaults.dictionary(forKey: Keys.effects) as? [String: Data] ?? [:]).values {
            let chains = EffectStorage.decode(data, pairCount: 64, validProfileIDs: all) ?? []
            used.formUnion(chains.flatMap { $0.compactMap(\.eqProfileID) })
        }
        if used != all { eqProfiles.removeAll { !used.contains($0.id) } }
    }

    func isChainBypassed(_ pair: Int) -> Bool {
        if let key = chainKey(ofChain: pair) { return sourceChainEntry(key).bypassed }
        return pair < chainBypassed.count && chainBypassed[pair]
    }

    func setChainBypassed(_ bypassed: Bool, for pair: Int) {
        if let key = chainKey(ofChain: pair) {
            updateSourceChain(key) { $0.bypassed = bypassed }
            return
        }
        var all = (0..<pairCount).map { isChainBypassed($0) }
        guard pair < all.count else { return }
        all[pair] = bypassed
        chainBypassed = all
    }

    /// Automatic gain per chain for the engine: the pairs', the mix sources', the mixes'.
    private func pushAutoGain() {
        let all = (0..<EffectEngine.maxChains).map { index -> Bool in
            if let key = chainKey(ofChain: index) { return sourceChainEntry(key).autoGain }
            return index < Self.sourceChainBase && index < chainAutoGain.count && chainAutoGain[index]
        }
        router.effects.setAutoGain(all)
    }

    func isAutoGainOn(_ pair: Int) -> Bool {
        if let key = chainKey(ofChain: pair) { return sourceChainEntry(key).autoGain }
        return pair < chainAutoGain.count && chainAutoGain[pair]
    }

    func setAutoGain(_ on: Bool, for pair: Int) {
        if let key = chainKey(ofChain: pair) {
            updateSourceChain(key) { $0.autoGain = on }
            return
        }
        var all = (0..<pairCount).map { isAutoGainOn($0) }
        guard pair < all.count else { return }
        all[pair] = on
        chainAutoGain = all
    }

    /// The correction the chain's automatic gain compensation applies right now, in dB.
    func autoGainDB(_ pair: Int) -> Double {
        router.effects.autoGainDB(pair: pair)
    }

    /// The output gain (dB) that would make an effect as loud as its input, or `nil` without signal.
    func matchingOutputGain(_ slotID: UUID) -> Double? {
        effectNodes[slotID]?.matchingOutputGainDB.map { ($0 * 10).rounded() / 10 }
    }

    /// Sets an effect's output gain so it is as loud as its input (measured over the last few
    /// seconds of audio). Returns `false` if there was no signal to measure.
    @discardableResult
    func matchOutputLevel(slot slotID: UUID, in pair: Int) -> Bool {
        guard let gain = effectNodes[slotID]?.matchingOutputGainDB else {
            errorMessage = String(localized: "Play some audio through the effect first, then match its level.")
            return false
        }
        setGain(output: (gain * 10).rounded() / 10, slot: slotID, in: pair)
        return true
    }

    private func loadEffects() {
        saveEffectsNow()
        let savedAutoGain = (defaults.dictionary(forKey: Keys.chainAutoGain) as? [String: [Bool]])?[selectedUID] ?? []
        chainAutoGain = (0..<pairCount).map { $0 < savedAutoGain.count && savedAutoGain[$0] }
        let savedBypass = (defaults.dictionary(forKey: Keys.chainBypass) as? [String: [Bool]])?[selectedUID] ?? []
        chainBypassed = (0..<pairCount).map { $0 < savedBypass.count && savedBypass[$0] }
        let valid = Set(eqProfiles.map(\.id))
        let saved = (defaults.dictionary(forKey: Keys.effects) as? [String: Data])?[selectedUID]
        let chains: [[EffectSlot]]
        if let saved = EffectStorage.decode(saved, pairCount: pairCount, validProfileIDs: valid) {
            chains = saved
        } else {
            let old = (defaults.dictionary(forKey: Keys.eqAssignments) as? [String: [String]])?[selectedUID]
            chains = EffectStorage.migrate(eqAssignments: old, pairCount: pairCount, validProfileIDs: valid)
        }
        // Each EQ gets its own settings (older versions shared named profiles).
        let owned = EffectChain.ownEQSettings(chains, profiles: eqProfiles)
        if !owned.added.isEmpty { eqProfiles += owned.added }
        pairEffects = owned.chains
        pruneUnusedEQSettings()
    }

    /// Builds the live effect nodes for every pair and hands them to the audio thread.
    /// The chains' structure as last handed to the engine (which effects, in which order, on or
    /// off): while it stays, a change only of values goes to the running effects directly.
    @ObservationIgnored private var pushedStructure: [String] = []

    private func chainStructure() -> [String] {
        let chainIndices = Array(0..<pairCount) + mixSources.indices.map { sourceChain($0) } + mixChainIndices
        var result = ["rate \(router.sampleRate)"]
        for pair in chainIndices {
            result.append("chain \(pair) \(isChainBypassed(pair))")
            for slot in chain(for: pair) {
                // (if/else, not a switch: the editions have different kinds of effects.)
                let tag: String
                if case .eq(let id) = slot.kind {
                    tag = "eq \(id) \(eqProfile(id) != nil)"
                } else if case .jsfx(let path, _) = slot.kind {
                    tag = "jsfx " + path
                } else {
                    tag = String(describing: slot.kind)
                }
                result.append("\(slot.id) \(tag) \(slot.bypassed) \(effectNodes[slot.id] != nil)")
            }
        }
        return result
    }

    /// The chains changed. Only values (gain staging, dry/wet, EQ bands, JSFX sliders): they go to
    /// the running effects right away – no new chains for the engine, nothing loaded anew (UI
    /// changes, dragged sliders, must never disturb the audio). Anything else: new chains.
    private func effectsChanged() {
        #if AUDIO_UNITS
        let pendingAUs = !auReloads.isEmpty || !loadedAUs.isEmpty
        #else
        let pendingAUs = false
        #endif
        guard !pendingAUs, !pushedStructure.isEmpty, chainStructure() == pushedStructure else {
            pushEffects()
            return
        }
        let sampleRate = router.sampleRate
        let chainIndices = Array(0..<pairCount) + mixSources.indices.map { sourceChain($0) } + mixChainIndices
        for pair in chainIndices {
            for slot in chain(for: pair) {
                guard let node = effectNodes[slot.id] else { continue }
                node.setGainStaging(inputDB: slot.inputGain, outputDB: slot.outputGain)
                node.setWet(slot.wet)
                if case .eq(let id) = slot.kind, let profile = eqProfile(id) {
                    (node as? EQNode)?.update(profile: profile, sampleRate: sampleRate)
                }
                #if JSFX
                if case .jsfx(_, let sliders) = slot.kind {
                    (node as? JSFXNode)?.setSliders(sliders, immediately: !isRunning)
                }
                #endif
            }
        }
    }

    @ObservationIgnored private var eqSaveWork: DispatchWorkItem?

    /// The EQ settings saved a moment after the last change (not at every step of a drag).
    private func scheduleEQSave() {
        eqSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let data = EQStorage.encodeProfiles(self.eqProfiles) else { return }
                self.defaults.set(data, forKey: Keys.eqProfiles)
            }
        }
        eqSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func pushEffects() {
        let sampleRate = router.sampleRate
        var nodes: [UUID: EffectNode] = [:]
        // The pairs' chains, then (from `sourceChainBase` on) the mix sources', then the mixes'.
        let sources = mixSources
        let chainIndices = Array(0..<pairCount) + sources.indices.map { sourceChain($0) } + mixChainIndices
        let built: [(Int, [EffectNode])] = chainIndices.map { pair -> (Int, [EffectNode]) in
            // Bypassed effects stay loaded (keeping their state), but aren't processed.
            let list: [EffectNode] = chain(for: pair).compactMap { slot -> (EffectNode, Bool)? in
                let node: EffectNode? = {
                    switch slot.kind {
                    case .eq(let id):
                        guard let profile = eqProfile(id) else { return nil }
                        let node = effectNodes[slot.id] as? EQNode ?? EQNode()
                        node.update(profile: profile, sampleRate: sampleRate)
                        return node
                    case .jsfx(let path, let sliders):
                        #if JSFX
                        return jsfxNode(for: slot, path: path, sliders: sliders, sampleRate: sampleRate)
                        #else
                        // No JSFX host in this version: the effect passes audio through.
                        _ = (path, sliders)
                        jsfxErrors[slot.id] = String(localized: "This version of MasterChain has no JSFX support.")
                        return nil
                        #endif
                    case .audioUnit(let component, let state):
                        #if AUDIO_UNITS
                        return auNode(for: slot, component: component, state: state, sampleRate: sampleRate)
                        #else
                        // Audio Units are part of the Full version only: audio passes through.
                        _ = (component, state)
                        jsfxErrors[slot.id] = String(localized: "Audio Units are part of the Full version of MasterChain.")
                        return nil
                        #endif
                    case .clap(let id, let name, let params, let state):
                        #if CLAP
                        return clapNode(for: slot, id: id, name: name, params: params, state: state, sampleRate: sampleRate)
                        #else
                        // CLAP effects are part of the Full version: audio passes through.
                        _ = (id, name, params, state)
                        jsfxErrors[slot.id] = String(localized: "CLAP effects are part of the Full version of MasterChain.")
                        return nil
                        #endif
                    }
                }()
                guard let node else { return nil }
                node.setGainStaging(inputDB: slot.inputGain, outputDB: slot.outputGain)
                node.setWet(slot.wet)
                // Its dry signal as late as the effect (dry and wet line up).
                let latency = node.latencyFrames(sampleRate: sampleRate)
                node.setLatency(latency)
                appliedLatencies[slot.id] = latency
                nodes[slot.id] = node
                return (node, slot.bypassed)
            }
            // A bypassed chain keeps its effects loaded but processes none of them.
            .filter { !$0.1 && !isChainBypassed(pair) }
            .map { $0.0 }
            return (pair, list)
        }
        var chains = [[EffectNode]](repeating: [], count: (chainIndices.max() ?? -1) + 1)
        for (pair, nodes) in built { chains[pair] = nodes }
        effectNodes = nodes
        // Forget errors of slots that were removed.
        let slotIDs = Set((pairEffects + sources.map { sourceChainEntry($0.chainKey).effects }
                           + mixChainIndices.map { chain(for: $0) }).flatMap { $0.map(\.id) })
        jsfxErrors = jsfxErrors.filter { slotIDs.contains($0.key) }
        failedJSFX = failedJSFX.filter { slotIDs.contains($0.key) }
        #if CLAP
        failedCLAP = failedCLAP.filter { slotIDs.contains($0.key) }
        appliedCLAPParams = appliedCLAPParams.filter { slotIDs.contains($0.key) }
        #endif
        #if AUDIO_UNITS
        loadedAUs = loadedAUs.filter { slotIDs.contains($0.key) }
        // Kept interfaces of removed slots or replaced units go.
        let liveUnits = Dictionary(uniqueKeysWithValues: nodes.compactMap { id, node in
            (node as? AUNode).map { (id, ObjectIdentifier($0.unit)) }
        })
        // Interfaces of units that are gone close (out of the parking window, if there).
        for (id, kept) in auControllers where liveUnits[id] != kept.unit { AUViewParking.release(kept.controller.view) }
        auControllers = auControllers.filter { liveUnits[$0.key] == $0.value.unit }
        auHandedOut = auHandedOut.filter { auControllers[$0] != nil }
        auInterfaceOwners = auInterfaceOwners.filter { liveUnits[$0.key] != nil }
        auSnapshots = auSnapshots.filter { auControllers[$0.key] != nil }
        auWithoutInterface = auWithoutInterface.filter { Set(liveUnits.values).contains($0) }
        auHadInterface = auHadInterface.filter { Set(liveUnits.values).contains($0) }
        auClosedControllers = auClosedControllers.filter { liveUnits[$0.key] != nil && $0.value.value != nil }
        auFreshUnits = auFreshUnits.filter { Set(liveUnits.values).contains($0) }
        failedAUs = failedAUs.filter { slotIDs.contains($0.key) }
        if auErrors.keys.contains(where: { !slotIDs.contains($0) }) { auErrors = auErrors.filter { slotIDs.contains($0.key) } }
        // An Audio Unit window shows one unit; when the slot got another one (other plugin,
        // sample rate change), it closes.
        for (id, window) in jsfxGraphicsWindows {
            #if CLAP
            // A CLAP window shows one instance: another one (other plugin, sample rate) closes it.
            if let clapWindow = window as? CLAPWindowController, nodes[id] !== clapWindow.node { clapWindow.close() }
            #endif
            if let auWindow = window as? AUWindowController, (nodes[id] as? AUNode)?.unit !== auWindow.unit {
                auWindow.close()
                // Loaded anew for its interface: the window opens again with the new unit.
                if auReopenWindows.remove(id) != nil, nodes[id] is AUNode {
                    // The new interface is for the window (the other places show a preview).
                    auInterfaceOwners[id] = "window"
                    DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.openJSFXGraphics(id) } }
                }
            }
        }
        #endif
        // Plugin window titles show the outputs and the place in the chain, which may have changed.
        for (id, window) in jsfxGraphicsWindows where slotIDs.contains(id) { window.setTitle(pluginWindowTitle(id)) }
        // Close graphics windows and stop renderers of removed slots (or slots whose plugin
        // no longer has graphics, e.g. after choosing another file).
        for (id, window) in jsfxGraphicsWindows where !slotIDs.contains(id) { window.close() }
        #if JSFX_GRAPHICS
        for (id, renderer) in jsfxRenderers where !slotIDs.contains(id) || (effectNodes[id] as? JSFXNode)?.info.hasGraphics != true {
            if let window = jsfxGraphicsWindows[id] { window.close() }
            renderer.stop()
            jsfxRenderers[id] = nil
        }
        for (id, renderer) in jsfxEmbeddedRenderers where !slotIDs.contains(id) || (effectNodes[id] as? JSFXNode)?.info.hasGraphics != true {
            renderer.stop()
            jsfxEmbeddedRenderers[id] = nil
        }
        #endif
        router.effects.setChains(chains)
        pushedStructure = chainStructure()
        #if AUDIO_UNITS
        // Windows of units that weren't loaded yet when the app started.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.openPendingAUWindows() }
        }
        #endif
    }

    // MARK: Volume

    var pairCount: Int { Volume.pairCount(channelCount: channelCount) }

    /// Pairs with at least one output that isn't Off. Pairs that are completely off are hidden
    /// in the menu, the effects window and the rack (their settings are kept).
    var activePairs: [Int] {
        // Routed, or an input mix plays on it.
        let routed = (0..<pairCount).map { pair in
            source(for: 2 * pair) != .off || source(for: 2 * pair + 1) != .off || !mixes(onPair: pair).isEmpty
        }
        return (0..<pairCount).filter { routed[$0] }
    }

    /// The pairs with an effect chain shown (the active ones).
    var chainPairs: [Int] { activePairs }

    /// "1/2", "3/4", …; a mix source's chain by the source's name.
    func pairLabel(_ pair: Int) -> String {
        if let mix = mix(ofChain: pair) {
            return displayName(ofMix: mix.id)
        }
        if let index = sourceIndex(ofChain: pair) {
            let source = mixSources[index]
            let name = sourceName(source.kind)
            // A chain of its own: with the mixes it is in.
            return source.chainKey == source.kind.key ? name : "\(name) (\(mixNames(using: source.chainKey)))"
        }
        return Volume.pairLabel(pair: pair, channelCount: channelCount)
    }

    func volume(for pair: Int) -> PairVolume {
        pair < pairVolumes.count ? pairVolumes[pair] : PairVolume()
    }

    func updateVolume(for pair: Int, _ change: (inout PairVolume) -> Void) {
        ensureRoutes()
        guard pair < pairVolumes.count else { return }
        change(&pairVolumes[pair])
    }

    private func loadVolumes() {
        let saved = (defaults.dictionary(forKey: Keys.volumes) as? [String: Data])?[selectedUID]
        pairVolumes = Volume.decode(saved, pairCount: pairCount)
    }

    // MARK: Volume keys

    func openAccessibilitySettings() {
        MediaKeyTap.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateMediaKeyTap(prompt: Bool) {
        permissionTimer?.invalidate()
        permissionTimer = nil

        guard volumeKeysEnabled else {
            mediaKeyTap?.stop()
            mediaKeyTap = nil
            needsAccessibilityPermission = false
            return
        }

        let tap = mediaKeyTap ?? MediaKeyTap { [weak self] key, isDown, fine in
            self?.handleVolumeKey(key, isDown: isDown, fine: fine) ?? false
        }
        mediaKeyTap = tap
        if tap.start() {
            needsAccessibilityPermission = false
            return
        }

        // No Accessibility permission yet: ask once, then retry until it is granted.
        needsAccessibilityPermission = true
        if prompt { MediaKeyTap.requestAccessibilityPermission() }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.volumeKeysEnabled, MediaKeyTap.hasAccessibilityPermission else { return }
                self.updateMediaKeyTap(prompt: false)
            }
        }
    }

    /// Returns whether the key was handled (and should not change the system volume).
    private func handleVolumeKey(_ key: VolumeKey, isDown: Bool, fine: Bool) -> Bool {
        // Outputs nothing is routed to stay as they are (unless set otherwise in Settings).
        var following = pairVolumes
        if !volumeKeysChangeIdleOutputs {
            for pair in following.indices where !pairReceivesAudio(pair) { following[pair].followsVolumeKeys = false }
        }
        // Only take over the keys while MasterChain plays and at least one pair follows them.
        guard isRunning, Volume.summary(following) != nil else { return false }
        guard isDown else { return true }

        let changed = Volume.apply(key, fine: fine, to: following)
        pairVolumes = changed.indices.map { pair in
            var volume = changed[pair]
            volume.followsVolumeKeys = pairVolumes[pair].followsVolumeKeys
            return volume
        }
        if let summary = Volume.summary(changed) {
            let labels = changed.indices.filter { changed[$0].followsVolumeKeys }.map(pairLabel)
            hud.show(level: summary.level, muted: summary.muted, label: labels.joined(separator: " · "))
        }
        return true
    }

    /// A sample rate change sets audio up anew (default, the safer way) instead of being followed
    /// live.
    /// Real-time mode: a small audio buffer (low latency) and fewer screen updates (meters, plugin
    /// graphics) – audio first.
    var realtimeMode: Bool = UserDefaults.standard.bool(forKey: GraphicsLoad.realtimeKey) {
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

    /// The I/O buffer as it runs (frames; 0 while stopped).
    var runningBufferFrames: Int { isRunning ? Int(router.bufferFrames) : 0 }

    /// The plugins with a latency of their own (frames at the current rate), most first.
    var latentPlugins: [(id: UUID, frames: Int)] {
        appliedLatencies.filter { $0.value > 0 }.map { (id: $0.key, frames: $0.value) }.sorted { $0.frames > $1.frames }
    }

    /// The latency of the longest chain's plugins together (frames).
    var longestChainLatency: Int {
        let chains = pairEffects + sourceChains.map(\.effects)
        return chains.map { chain in chain.filter { !$0.bypassed }.reduce(0) { $0 + (appliedLatencies[$1.id] ?? 0) } }.max() ?? 0
    }

    var sampleRateRestarts: Bool = UserDefaults.standard.object(forKey: "sampleRateRestarts") as? Bool ?? true {
        didSet { defaults.set(sampleRateRestarts, forKey: "sampleRateRestarts") }
    }

    /// Settings → Audio: the clock interface to this rate – audio stopped, the rate set, set
    /// up anew once the interface runs at it (or followed live, if so set).
    func setClockSampleRate(_ rate: Double, deviceID: AudioObjectID) {
        guard CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) != rate else { return }
        guard isRunning, sampleRateRestarts else {
            CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
            return
        }
        router.stop()
        CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
        // Started again once the interface is at the rate (at most two seconds).
        var tries = 0
        func startWhenReady() {
            tries += 1
            if CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) == rate || tries >= 20 {
                start()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { startWhenReady() } }
            }
        }
        startWhenReady()
    }

    /// Whether the volume keys also change outputs nothing is routed to (default: no).
    var volumeKeysChangeIdleOutputs: Bool = UserDefaults.standard.bool(forKey: "volumeKeysChangeIdleOutputs") {
        didSet { defaults.set(volumeKeysChangeIdleOutputs, forKey: "volumeKeysChangeIdleOutputs") }
    }

    /// Whether anything is routed to a pair: one of its channels plays something, or a mix
    /// plays on it.
    func pairReceivesAudio(_ pair: Int) -> Bool {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < routes.count }
        return channels.contains { routes[$0] != .off } || !mixes(onPair: pair).isEmpty
    }

    // MARK: Presets

    func apply(_ preset: RoutingPreset) {
        routes = preset.routes(channelCount: channelCount)
    }

    private var channelCount: Int { min(selectedDevice?.outputChannels ?? 0, StereoRouter.maxChannels) }

    /// The selected interface's output channels MasterChain plays on.
    var outputChannelCount: Int { channelCount }

    /// Swaps what a pair's two channels play (L ↔ R; also two inputs).
    func swapChannels(ofPair pair: Int) {
        let left = 2 * pair
        let right = left + 1
        guard right < channelCount else { return }
        // Each plays what the other did (stereo mix L/R, mono, inputs).
        let a = source(for: left)
        let b = source(for: right)
        setSource(b, for: left)
        setSource(a, for: right)
        // The mixes' points: what went to the pair's left goes to its right, and back.
        for index in mixes(onPair: pair) {
            let bits = inputMixes[index].routes(onPair: pair)
            typealias Bit = InputMix.RouteBit
            var swapped = 0
            if bits & Bit.leftToLeft != 0 { swapped |= Bit.leftToRight }
            if bits & Bit.leftToRight != 0 { swapped |= Bit.leftToLeft }
            if bits & Bit.rightToLeft != 0 { swapped |= Bit.rightToRight }
            if bits & Bit.rightToRight != 0 { swapped |= Bit.rightToLeft }
            setMixRoutes(index, onPair: pair, swapped)
        }
    }

    private func loadRoutes() {
        let saved = (defaults.dictionary(forKey: Keys.routes) as? [String: [Int]])?[selectedUID]
        routes = RoutingStorage.decode(saved, channelCount: channelCount)
        moveInputRoutesIntoMixes()
        ensureMainMix()
    }

    /// Inputs reach the outputs only through a mix. A channel that plays an input itself (set
    /// by an earlier version, or a scene from it) gets a mix of that input instead ("Input n",
    /// made once and used again), its left on that channel; the channel itself goes off.
    func moveInputRoutesIntoMixes() {
        let channels = routes.indices.filter { routes[$0].inputIndex != nil }
        guard !channels.isEmpty else { return }
        var changed = routes
        for channel in channels {
            guard let input = routes[channel].inputIndex else { continue }
            let name = String(localized: "Input \(input + 1)")
            let kind = MixSource.Kind.input(channel: input)
            var index = inputMixes.firstIndex { $0.name == name && $0.sources.count == 1 && $0.sources[0].kind == kind }
            if index == nil, inputMixes.count < InputMix.maxMixes {
                inputMixes.append(InputMix(name: name, sources: [MixSource(kind: kind)]))
                index = inputMixes.count - 1
            }
            guard let index else { continue }
            let pair = channel / 2
            let point = channel % 2 == 0 ? InputMix.RouteBit.leftToLeft : InputMix.RouteBit.leftToRight
            let bits = inputMixes[index].outputPairs.contains(pair) ? inputMixes[index].routes(onPair: pair) : 0
            setMixRoutes(index, onPair: pair, bits | point)
            changed[channel] = .off
        }
        routes = changed
        NSLog("MasterChain: %ld channels played an input directly; they play it through a mix now", channels.count)
    }

    func toggleRunning() { isRunning ? stop() : start() }

    func start() {
        errorMessage = nil
        guard let device = selectedDevice else {
            errorMessage = String(localized: "Please select an output device.")
            return
        }
        do {
            combinationPresentAtStart = InterfaceCombination.current?.presentUIDs ?? []
            // The MasterChain devices back where they wait while MasterChain runs (handed to the
            // stereo mix's device when it quit).
            MasterChainDevices.takeBack(playingOn: StereoRouter.subDevices(of: device.uid)?.main ?? device.uid)
            try router.start(outputDeviceUID: device.uid, captureUID: captureDevice?.uid, captureAll: capturesAllDevices)
            capturing = captureKey
            pushEffects() // filters depend on the device's sample rate
            isRunning = true
            defaults.set(true, forKey: Keys.running)
            checkSystemOutput()
            checkInputAccess()
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    /// A restart asked for by the router or at login, a moment later (changes often come in a
    /// row), and only while running.
    @ObservationIgnored private var pendingRestart: DispatchWorkItem?
    /// Restarts because of overloads, to give up when they don't help (a Mac that's simply busy).
    @ObservationIgnored private var overloadRestarts: [Date] = []

    private func scheduleRestart(reason: String) {
        if reason == "overloads" {
            let now = Date()
            overloadRestarts = overloadRestarts.filter { now.timeIntervalSince($0) < 300 }
            guard overloadRestarts.count < 2 else { return }
            overloadRestarts.append(now)
        }
        pendingRestart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                NSLog("MasterChain: restarting audio (%@)", reason)
                self.start()
            }
        }
        pendingRestart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func stop() {
        pendingRestart?.cancel()
        router.stop()
        isRunning = false
        defaults.set(false, forKey: Keys.running)
    }

    func refreshDevices() {
        let previousCount = selectedDevice?.outputChannels
        syncInterfaceCombination()
        var devices = CA.outputDevices()
        // The combination is there even when none of its interfaces is (its channels are
        // placeholders then): MasterChain keeps playing on it.
        if let combination = InterfaceCombination.current, !combination.members.isEmpty,
           !devices.contains(where: { InterfaceCombination.isCombined($0.uid) }) {
            devices.append(OutputDevice(id: AudioObjectID(kAudioObjectUnknown), uid: InterfaceCombination.uid,
                                        name: InterfaceCombination.name,
                                        channelNames: ChannelNaming.apply(combination.channelNames(inputs: false), device: InterfaceCombination.uid, inputs: false),
                                        inputNames: ChannelNaming.apply(combination.channelNames(inputs: true), device: InterfaceCombination.uid, inputs: true)))
        }
        // Set only when changed: every setting redraws the whole interface.
        if devices != self.devices { self.devices = devices }
        if let count = selectedDevice?.outputChannels, count != previousCount || routes.count != count {
            loadRoutes()
            loadVolumes()
            loadEffects()
        }
    }

    private func observeDeviceList() {
        var addr = CA.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in
            Task { @MainActor in self?.deviceListChanged() }
        }
        // The tap listens to the system output device; follow it when it changes.
        var output = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(CA.system, &output, .main) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkSystemOutput()
                // Only while following the system output; a chosen device stays.
                if self.isRunning, self.captureDevice == nil { self.start() }
            }
        }
        checkSystemOutput()
    }

    /// The system output is an aggregate device (e.g. interface + BlackHole): the tap then
    /// gets only silence while the apps are muted, so the menu shows a warning.
    /// (MasterChain's own output may be an aggregate device.)
    private(set) var systemOutputIsAggregate = false
    /// The device to use as system output instead: the aggregate's first sub-device that isn't
    /// a virtual one like BlackHole (usually the audio interface), with its name.
    private(set) var suggestedSystemOutput: (uid: String, name: String)? = nil

    private func checkSystemOutput() {
        let sub = CA.defaultOutputDeviceUID().flatMap { CA.aggregateSubDevices(ofUID: $0) }
        let aggregate = sub != nil
        if systemOutputIsAggregate != aggregate { systemOutputIsAggregate = aggregate }
        let candidates = (sub?.uids ?? []).compactMap { uid -> (uid: String, name: String)? in
            guard let id = CA.deviceID(forUID: uid) else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid)
        }
        let suggestion = candidates.first { !$0.name.localizedCaseInsensitiveContains("BlackHole") } ?? candidates.first
        if suggestedSystemOutput?.uid != suggestion?.uid { suggestedSystemOutput = suggestion }
    }

    /// Sets the system output to the suggested device (the listener then restarts the tap).
    func useSuggestedSystemOutput() {
        guard let suggestion = suggestedSystemOutput else { return }
        if !CA.setDefaultOutputDevice(uid: suggestion.uid) {
            errorMessage = String(localized: "The system output could not be changed. Change it in System Settings → Sound.")
        }
    }

    /// The combination of interfaces (Settings → Audio): its channels as last seen kept, its
    /// aggregate device made anew when an interface came or went.
    func syncInterfaceCombination() {
        guard var combination = InterfaceCombination.current, !combination.members.isEmpty else { return }
        let before = combination
        combination.refreshMembers(from: CA.outputDevices().filter { !InterfaceCombination.isCombined($0.uid) })
        if combination != before { InterfaceCombination.current = combination }
        if !combination.deviceIsCurrent, let error = combination.apply() { errorMessage = error }
    }

    /// MasterChain's outputs are its own – the channel list of the combination (Settings →
    /// Audio), with interfaces behind them. Set up once from the interface chosen before: it
    /// becomes the combination's interface, its channels the outputs, and what was kept for it
    /// (routing, volumes, chains, scenes) is kept for the outputs.
    private func moveToOwnOutputs() {
        let old = selectedUID
        guard !InterfaceCombination.isCombined(old) else { return }
        if InterfaceCombination.current?.members.isEmpty ?? true {
            var combination = InterfaceCombination()
            if let device = devices.first(where: { $0.uid == old }) {
                combination.members = [.init(uid: device.uid, name: device.name,
                                             outputNames: device.channelNames, inputNames: device.inputNames)]
                combination.outputChannels = InterfaceCombination.inOrder(combination.members, inputs: false)
                combination.inputChannels = InterfaceCombination.inOrder(combination.members, inputs: true)
            }
            // One interface: no extra device for other applications.
            combination.publishesDevice = false
            InterfaceCombination.current = combination
        }
        let combined = InterfaceCombination.uid
        if !old.isEmpty {
            for key in [Keys.routes, Keys.volumes, Keys.effects, Keys.chainBypass, Keys.chainAutoGain, Keys.eqAssignments,
                        Keys.currentStates, Keys.sceneFingerprints, Keys.startupStates, Keys.startupChains,
                        Keys.loadedChains, Keys.menuSelectedSlots] {
                guard var all = defaults.dictionary(forKey: key), let value = all[old], all[combined] == nil else { continue }
                all[combined] = value
                defaults.set(all, forKey: key)
            }
            // Your names of the interface's channels stay its own (the outputs show them).
            // What was read already: for the outputs too.
            if startupChains[combined] == nil, let value = startupChains[old] { startupChains[combined] = value }
            if loadedChains[combined] == nil, let value = loadedChains[old] { loadedChains[combined] = value }
            if menuSelectedSlots[combined] == nil, let value = menuSelectedSlots[old] { menuSelectedSlots[combined] = value }
        }
        selectedUID = combined
        defaults.set(combined, forKey: Keys.device)
        refreshDevices()
        NSLog("MasterChain: playing on its own outputs (from %@)", old)
    }

    /// The combination's interfaces there when audio was set up last.
    var combinationPresentAtStart: [String] = []

    /// Settings → Audio: the combination as being edited (applied in one go with "Apply" or when
    /// the settings close – audio isn't set up anew at every step).
    var editedInterfaceCombination: InterfaceCombination? = nil

    var interfaceCombinationEdited: Bool {
        editedInterfaceCombination.map { $0 != (InterfaceCombination.current ?? InterfaceCombination()) } ?? false
    }

    func applyEditedInterfaceCombination() {
        guard let edited = editedInterfaceCombination, interfaceCombinationEdited else { return }
        setInterfaceCombination(edited.members.isEmpty ? nil : edited)
        editedInterfaceCombination = nil
    }

    /// Settings → Audio: the combination changed – kept, its device made anew, played on.
    func setInterfaceCombination(_ combination: InterfaceCombination?) {
        InterfaceCombination.current = combination
        if let combination, !combination.members.isEmpty {
            if let error = combination.apply() { errorMessage = error }
        } else {
            InterfaceCombination.destroyDevice()
        }
        refreshDevices()
        if isRunning, InterfaceCombination.isCombined(selectedUID) { start() }
    }

    private func deviceListChanged() {
        refreshDevices()
        // Playing on the combination: an interface of it came or went – audio set up anew (the
        // channels stay where they are, the missing ones placeholders).
        if isRunning, InterfaceCombination.isCombined(selectedUID) {
            let present = InterfaceCombination.current?.presentUIDs ?? []
            if present != combinationPresentAtStart {
                start()
                return
            }
        }
        // Interface unplugged → stop cleanly; plugged back in → resume automatically.
        if isRunning, selectedDevice == nil {
            router.stop()
            isRunning = false
            errorMessage = String(localized: "Output device was disconnected.")
        } else if !isRunning, selectedDevice != nil, defaults.bool(forKey: Keys.running) {
            start()
        } else if isRunning, capturing != captureKey {
            // The chosen capture device was unplugged (system output now) or is back.
            start()
        }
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
