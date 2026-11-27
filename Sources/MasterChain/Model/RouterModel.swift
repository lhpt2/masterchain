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

    var selectedUID: String {
        get { audioState.selectedUID }
        set {
            saveEffectsNow()
            audioState.selectedUID = newValue
            defaults.set(audioState.selectedUID, forKey: Keys.device)
            loadRoutes()
            loadVolumes()
            loadEffects()
            if audioState.isRunning { start() }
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
            if audioState.isRunning { start() }
        }
    }

    /// `captureUID` for "all applications on every interface": a tap of everything that plays,
    /// whatever device it plays to.
    static let captureAllDevices = "*all*"

    var capturesAllDevices: Bool { captureUID == Self.captureAllDevices }

    /// The device being captured, if one is chosen and present.
    var captureDevice: OutputDevice? {
        captureUID.isEmpty || capturesAllDevices ? nil : audioState.devices.first { $0.uid == captureUID }
    }

    /// What is captured now, to compare (`audioState.capturing`).
    var captureKey: String? { capturesAllDevices ? Self.captureAllDevices : captureDevice?.uid }

    /// Name of the system output (System Settings → Sound), for menus.
    /// The system output's name (as last read: the menu doesn't ask Core Audio while drawn).
    var systemOutputName: String? {
        audioState.systemOutputUID.flatMap { uid in audioState.devices.first { $0.uid == uid }?.name }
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
            router.setMonoPairs(Self.monoMask(audioState.pairVolumes))
            guard !selectedUID.isEmpty, selectedDevice != nil, let data = Volume.encode(audioState.pairVolumes) else { return }
            var all = defaults.dictionary(forKey: Keys.volumes) as? [String: Data] ?? [:]
            all[selectedUID] = data
            defaults.set(all, forKey: Keys.volumes)
        }
    }

    /// The settings of every EQ in all chains (of all audioState.devices), each stored under its slot's ID.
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
    /// The mixes as the engine runs them: without sources that would feed MasterChain back into
    /// itself (see `feedbackInputs`).
    var engineMixes: [InputMix] {
        let blocked = feedbackInputs
        guard !blocked.isEmpty else { return inputMixes }
        return inputMixes.map { mix in
            var mix = mix
            mix.sources.removeAll { Self.source($0.kind, uses: blocked) }
            return mix
        }
    }

    /// Input channels that would feed MasterChain back into itself: a loopback device's
    /// inputs while MasterChain plays on that device too. Worked out when the mixes or the
    /// combined interfaces change (`refreshFeedbackInputs`), not each time it is read.
    func refreshFeedbackInputs() {
        feedbackInputs = InterfaceCombination.current?.feedbackInputs(isLoopback: CA.isLoopback(uid:)) ?? []
    }

    /// Whether a source takes one of these input channels.
    static func source(_ kind: MixSource.Kind, uses channels: Set<Int>) -> Bool {
        switch kind {
        case .input(let channel): return channels.contains(channel)
        case .inputPair(let first): return channels.contains(first) || channels.contains(first + 1)
        default: return false
        }
    }

    /// The sources whose chains run, as last handed to the engine.
    var pushedSources: [InputMixStorage.Source] = []

    /// While the mixes and the stereo mix change together (a source moving between them): one
    /// update afterwards, not one per step – a step in between (the source in neither) would
    /// set audio up anew, which other apps playing to a MasterChain device (browser tabs) don't
    /// survive.
    var changingMixes = false

    /// A feedback source has been reported (see `mixesChanged`).
    var feedbackInputs: Set<Int> = []

    func changeMixes(_ change: () -> Void) {
        changingMixes = true
        change()
        changingMixes = false
        mixesChanged()
    }

    func mixesChanged() {
        refreshFeedbackInputs()
        guard !changingMixes else { return }
        // A main mix that plays what plays in no mix of its own, whatever changed (a mix removed).
        ensureMainMix()
        if router.setCapturedApps(InputMixStorage.captures(engineMixes)) {
            scheduleRestart(reason: "applications of the input mixes")
        }
        router.setMixes(engineMixes)
        // Left out: said once (until it is fixed).
        // Sources that would feed back stay silent (`engineMixes`); the input matrix marks them.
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
            pushSourceInputGains()
            defaults.set(mixerState.sourceInputGains, forKey: Keys.sourceInputGains)
        }
    }

    /// Safety mute: an output pair whose level goes above the limit goes silent at once (feedback,
    /// a plugin gone wild), until it is let play again (REAPER does that too).
    var safetyMute: Bool {
        get { audioState.safetyMute }
        set {
            audioState.safetyMute = newValue
            defaults.set(newValue, forKey: Keys.safetyMute)
            pushSafetyLimit()
        }
    }

    var safetyLimitDB: Double {
        get { audioState.safetyLimitDB }
        set {
            audioState.safetyLimitDB = newValue
            defaults.set(newValue, forKey: Keys.safetyLimitDB)
            pushSafetyLimit()
        }
    }

    func pushSafetyLimit() {
        router.setSafetyLimit(safetyMute ? Float(pow(10, safetyLimitDB / 20)) : 0)
    }

    /// What the safety mute silenced, from the engine (checked every second).
    func checkSafetyMute() {
        let tripped = router.safetyTripped()
        guard tripped != audioState.safetyMuted else { return }
        let new = tripped & ~audioState.safetyMuted
        audioState.safetyMuted = tripped
        // Newly silenced: said at once, where the user looks (and in the menu and the mixer).
        if new != 0 {
            let pairs = safetyMutedPairs(new).map { pairLabel($0) }.joined(separator: ", ")
            Log.audio.note("safety mute: outputs %@ went over %.0f dBFS", pairs, safetyLimitDB)
            hud.show(message: String(localized: "Outputs \(pairs) muted for safety"), symbol: "exclamationmark.octagon.fill")
        }
    }

    /// The output pairs in a safety mute mask.
    func safetyMutedPairs(_ mask: UInt64? = nil) -> [Int] {
        let mask = mask ?? audioState.safetyMuted
        return (0..<min(pairCount, 64)).filter { mask & (1 << UInt64($0)) != 0 }
    }

    /// Lets output pairs play again after the safety mute (all of them: nil).
    func releaseSafetyMute(pair: Int? = nil) {
        let pairs: UInt64 = pair.map { $0 < 64 ? 1 << UInt64($0) : 0 } ?? .max
        router.resetSafety(pairs)
        checkSafetyMute()
    }

    /// Mix sources (by chain key) whose polarity is inverted (Ø): their input gain negative.
    var invertedSources: Set<String> {
        get { mixerState.invertedSources }
        set {
            mixerState.invertedSources = newValue
            pushSourceInputGains()
            defaults.set(newValue.sorted(), forKey: Keys.invertedSources)
        }
    }

    /// The sources' input gains (linear, negative for an inverted polarity) to the engine.
    func pushSourceInputGains() {
        var gains = sourceInputGains.mapValues { Float(pow(10, $0 / 20)) }
        for key in invertedSources { gains[key] = -(gains[key] ?? 1) }
        router.setSourceInputGains(gains)
    }

    /// The pairs in mono as a bit mask (pairs from 64 on can't be).
    static func monoMask(_ volumes: [PairVolume]) -> UInt64 {
        var mask: UInt64 = 0
        for (pair, volume) in volumes.prefix(64).enumerated() where volume.mono { mask |= 1 << UInt64(pair) }
        return mask
    }
    static let sourceInputGainRange: ClosedRange<Double> = -24...24

    func sourceInputGain(_ chainKey: String) -> Double { sourceInputGains[chainKey] ?? 0 }

    func setSourceInputGain(_ db: Double, for chainKey: String) {
        let db = min(max(db, Self.sourceInputGainRange.lowerBound), Self.sourceInputGainRange.upperBound)
        sourceInputGains[chainKey] = abs(db) < 0.05 ? nil : db
    }

    /// The saved input gains, to the engine (at launch).
    func loadSourceInputGains() {
        sourceInputGains = (defaults.dictionary(forKey: Keys.sourceInputGains) as? [String: Double]) ?? [:]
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

    /// The mixes saved a moment after a run of changes.
    let mixesSave = Debouncer(delay: 0.5)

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
        mixerState.mixesLoaded = true
        ensureMainMix()
    }

    func scheduleMixesSave() {
        mixesSave.schedule { [weak self] in self?.writeMixes() }
    }

    /// A pending save of the mixes now.
    func saveMixesNow() {
        mixesSave.flush()
    }

    private func writeMixes() {
        let setup = InputMixSetup(mixes: inputMixes, chains: sourceChains)
        if let data = InputMixStorage.encode(setup) {
            defaults.set(data, forKey: Keys.inputMixes)
        }
    }

    /// True while Audio Units' states are copied into their slots.
    var capturingStates = false
    /// The chains saved a moment after a run of changes (a gain slider being dragged, several
    /// states captured): with Audio Units' states the data can be large.
    let effectsSave = Debouncer(delay: 0.5)

    func scheduleEffectsSave() {
        effectsSave.schedule { [weak self] in self?.writeEffects() }
    }

    /// A pending save of the chains now (before they are read back, the device changes, or the
    /// app quits).
    func saveEffectsNow() {
        effectsSave.flush()
    }

    private func writeEffects() {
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

    var launchAtLogin: Bool {
        get { audioState.launchAtLogin }
        set {
            audioState.launchAtLogin = newValue
            guard audioState.launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if audioState.launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                audioState.errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
            }
        }
    }

    let router = StereoRouter()
    let hud = VolumeHUD()
    var mediaKeyTap: MediaKeyTap?
    var permissionTimer: Timer?
    lazy var effectsWindow = EffectsWindowController(model: self)

    /// Folders searched for JSFX plugins (default: REAPER's Effects folder).
    var jsfxFolders: [String] {
        get { effectState.jsfxFolders }
        set {
            effectState.jsfxFolders = newValue
            defaults.set(effectState.jsfxFolders, forKey: Keys.jsfxFolders)
            rescanJSFX()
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

    /// Plugins whose window has its own "minimal title bar" choice (slot → on or off).
    var pluginMinimalTitleBars: [UUID: Bool] {
        get { viewState.pluginMinimalTitleBars }
        set {
            viewState.pluginMinimalTitleBars = newValue
            defaults.set(Dictionary(uniqueKeysWithValues: viewState.pluginMinimalTitleBars.map { ($0.key.uuidString, $0.value) }),
                         forKey: Keys.pluginMinimalTitleBars)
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

    /// Whose color a chain index stands for: an output pair (its index) or a mix ("mix:<ID>",
    /// the stereo mix included). Mix sources' chains have none of their own.
    func colorKey(_ pair: Int) -> String {
        mix(ofChain: pair).map { "mix:" + $0.id.uuidString } ?? String(pair)
    }

    /// All routing entities with a color, in order (pairs, mixes, the stereo mix): by chain index.
    var colorEntities: [Int] { Array(0..<pairCount) + mixChainIndices }

    /// An entity's color when none was chosen: the standard colors in turn, or (`audioState.distinctColors`)
    /// evenly spread hues – a second, darker round after twelve, so neighbours differ too.
    func automaticColor(_ pair: Int) -> Color {
        let entities = colorEntities
        let index = entities.firstIndex(of: pair) ?? pair
        guard audioState.distinctColors else { return PairColor.standard(for: index).color }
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
        guard let saved = audioState.pairColors[colorKey(pair)] else {
            if audioState.distinctColors { return nil }
            return .standard(for: colorEntities.firstIndex(of: pair) ?? pair)
        }
        return PairColor(rawValue: saved)
    }

    /// The entity's color (preset, custom or automatic), whether or not color coding is on.
    func pairColorValue(_ pair: Int) -> Color {
        if let saved = audioState.pairColors[colorKey(pair)] {
            if let custom = PairColor.color(hex: saved) { return custom }
            if let preset = PairColor(rawValue: saved) { return preset.color }
        }
        return automaticColor(pair)
    }

    /// The pair's color, or `nil` if color coding is off.
    func pairColor(_ pair: Int) -> Color? {
        audioState.colorCodePairs ? pairColorValue(pair) : nil
    }

    func setPairColor(_ color: PairColor, for pair: Int) {
        audioState.pairColors[colorKey(pair)] = color.rawValue
    }

    /// Any color, e.g. from the color panel (saved as "#RRGGBB").
    func setCustomPairColor(_ color: NSColor, for pair: Int) {
        audioState.pairColors[colorKey(pair)] = PairColor.hex(color)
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
        audioState.pairColors = [:]
    }


    /// Set while the app quits, so closing windows then isn't remembered as "closed".
    var isTerminating = false
    /// Receives `masterchain://` commands (command-line tool, Shortcuts, …).
    var urlCommands: URLCommandHandler?
    /// Undo and redo (⌘Z, ⇧⌘Z).
    var undoHistory: UndoHistory?
    var terminationObserver: NSObjectProtocol?

    /// Open rack windows by key.
    #if !MINIMAL

    /// The chains' single views (windows of their own, a column or a row each), by chain key.
    var singleViews: [String: OverviewColumn] {
        get { viewState.singleViews }
        set {
            viewState.singleViews = newValue
            if let data = try? JSONEncoder().encode(viewState.singleViews) { defaults.set(data, forKey: Keys.singleViews) }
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
    /// Whether plugin windows show the placement buttons in their title bar.
    var showPlacementInPluginWindows: Bool {
        get { viewState.showPlacementInPluginWindows }
        set {
            viewState.showPlacementInPluginWindows = newValue
            defaults.set(viewState.showPlacementInPluginWindows, forKey: Keys.showPlacementInPluginWindows)
            for window in viewState.jsfxGraphicsWindows.values { window.setPlacementControlsVisible(viewState.showPlacementInPluginWindows) }
        }
    }

    #if JSFX_GRAPHICS
    /// One graphics renderer per JSFX slot, shared by all places showing its graphics.
    var jsfxRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    /// Renderers of the embedded views in the mixer's slots (own canvas size, `gfx_ext_flags` 1).
    var jsfxEmbeddedRenderers: [UUID: JSFXGraphicsRenderer] = [:]
    #endif

    #if AUDIO_UNITS
    /// Each Audio Unit's interface, per slot (with the unit it belongs to): asked for once and
    /// then moved between the places that show it. Many plugins have only one interface – asking
    /// again moves it away from where it is shown, leaves that place empty, or even crashes them.
    var auControllers: [UUID: (unit: ObjectIdentifier, controller: NSViewController)] = [:]
    /// Slots whose kept interface was handed to a place already (it is never handed out twice).
    var auHandedOut = Set<UUID>()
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
    /// Units loaded anew for an interface that haven't given it yet: not loaded anew again.
    var auFreshUnits: Set<ObjectIdentifier> = []
    /// The last picture of each interface, for the previews (taken at most once a second: drawing
    /// a plugin's interface off-screen can be slow).
    var auSnapshots: [UUID: (time: Date, image: NSImage)] = [:]
    #endif
    let defaults = UserDefaults.standard

    init() {
        MainThreadWatchdog.start()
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

        // The first contact with Core Audio (it loads its drivers, lists the devices) can take
        // seconds right after login. Made on the setup queue, so the menu bar opens at once and
        // shows that MasterChain is starting; the rest follows on the main thread.
        audioState.isStarting = true
        let began = Date()
        StereoRouter.setupQueue.async { [weak self] in
            _ = CA.outputDevices()
            _ = CA.defaultOutputDeviceUID()
            _ = MasterChainDevices.existing()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let took = Date().timeIntervalSince(began)
                    if took > 0.2 { Log.audio.note("Core Audio answered after %.0f ms (off the main thread)", took * 1000) }
                    self?.finishLaunch()
                }
            }
        }
    }

    /// The launch once Core Audio answers (see `init`): devices, outputs, chains, mixes, audio,
    /// windows. Until then the menu shows only that MasterChain is starting (nothing to change,
    /// nothing saved over).
    private func finishLaunch() {
        let began = Date()
        MainThreadWatchdog.during("launch: devices") { refreshDevices() }
        // MasterChain plays on outputs of its own (the combination's channels).
        MainThreadWatchdog.during("launch: own outputs") { setUpOwnOutputs() }
        #if AUDIO_UNITS
        // Audio Units of the extra folders, before the chains load them.
        MainThreadWatchdog.during("launch: Audio Units") { registerExtraAudioUnits() }
        #endif
        loadRoutes()
        loadVolumes()
        MainThreadWatchdog.during("launch: effects") { loadEffects() }
        MainThreadWatchdog.during("launch: mixes") { loadMixes() }
        MainThreadWatchdog.during("launch: app rules") { startAppRules() }
        router.onSampleRateChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.pushEffects() }
        }
        router.onRestartNeeded = { [weak self] reason in
            MainActor.assumeIsolated { self?.scheduleRestart(reason: reason) }
        }
        observeDeviceList()
        // Plugins whose latency changes later (a lookahead setting): the dry signal follows.
        latencyTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                MainThreadWatchdog.during("latencies, safety mute") {
                    self?.followLatencies()
                    self?.checkSafetyMute()
                }
            }
        }
        pushSafetyLimit()
        MainThreadWatchdog.during("launch: media keys") { updateMediaKeyTap(prompt: false) }
        MainThreadWatchdog.during("launch: JSFX scan") { rescanJSFX() }

        if self.defaults.bool(forKey: Keys.running) {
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
            MainActor.assumeIsolated { MainThreadWatchdog.during("Audio Unit states") { self?.captureAudioUnitStates(onlyChanged: true) } }
        }
        #endif
        urlCommands = URLCommandHandler(model: self)
        updateOverviewHotKey()
        // JSFX plugins' own data (ReEQ's bands …) copied into their slots now and then.
        jsfxStateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { MainThreadWatchdog.during("JSFX states") { self?.captureJSFXStates() } }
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
                self?.router.stop(waiting: true)
                self?.captureJSFXStates()
                // What plays to the MasterChain audioState.devices goes on where the stereo mix took it from.
                if let self {
                    let captured = self.capturesAllDevices ? CA.defaultOutputDeviceUID() : (self.captureDevice?.uid ?? CA.defaultOutputDeviceUID())
                    if let captured { MasterChainDevices.handOver(to: captured) }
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
            MainThreadWatchdog.during("launch: startup scene, chains") {
                if self?.applyStartupScene() != true { self?.applyStartupChains() }
            }
            MainThreadWatchdog.during("launch: plugin windows") { self?.reopenPluginWindows() }
        }
        let openRacks = self.defaults.stringArray(forKey: Keys.rackOpen) ?? []
        if !openRacks.isEmpty {
            // After the device and chains are set up, so the racks show the plugins' graphics.
            // Without taking focus from the app you're using.
            DispatchQueue.main.async { [weak self] in
                MainThreadWatchdog.during("launch: racks") { for key in openRacks { self?.showRack(key: key, activate: false) } }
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
        if !defaults.bool(forKey: Keys.running) { audioState.isStarting = false }
        catchUpOnDeviceList()
        let took = Date().timeIntervalSince(began)
        if took > 0.2 { Log.model.note("the launch's setup took %.0f ms on the main thread", took * 1000) }
    }

    var selectedDevice: OutputDevice? { audioState.devices.first { $0.uid == selectedUID } }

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
            audioState.errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
            return
        }
        InputAccess.request { [weak self] granted in
            guard let self else { return }
            if granted {
                if self.audioState.isRunning { self.start() }
            } else {
                self.audioState.errorMessage = String(localized: "MasterChain may not use the audio inputs, so they stay silent. Allow it in System Settings → Privacy & Security → Microphone.")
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
            defaults.set(mixerState.defaultMixID?.uuidString, forKey: Keys.defaultMixID)
            // What plays in no mix of its own goes along.
            ensureMainMix()
        }
    }

    // MARK: The main mix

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

    static let mixDragPrefix = "masterchain-mix:"

    static let diagnosisMix = UUID()

    static let stripWidthRange: ClosedRange<CGFloat> = 80...420

    static let defaultMixerFaderShare = 0.6
    static let mixerFaderShareRange: ClosedRange<Double> = 0.25...0.85
    /// The height handle, pan, mute/solo and the value above and below the fader itself.
    static let faderControlsHeight: CGFloat = 68

    var latencyTimer: Timer?

    let mixerWindow = InputMixerWindow()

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
            viewState.overviewShortcut.save(key: Keys.overviewShortcut)
            updateOverviewHotKey()
        }
    }

    var overviewHotKeyEnabled: Bool {
        get { viewState.overviewHotKeyEnabled }
        set {
            viewState.overviewHotKeyEnabled = newValue
            defaults.set(viewState.overviewHotKeyEnabled, forKey: Keys.overviewHotKey)
            updateOverviewHotKey()
        }
    }

    let settingsWindow = SettingsWindow()



    #if JSFX

    #endif

    /// The graphics renderer of a JSFX slot (shared by its window, editor, menu and rack),
    /// or `nil` if the slot has no loaded plugin with graphics.
    #if JSFX_GRAPHICS
    #endif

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
            defaults.set(effectState.auFolders, forKey: Keys.auFolders)
            effectState.extraAudioUnits = AUFolders.register(effectState.auFolders)
        }
    }

    #endif

    /// Builds the live effect nodes for every pair and hands them to the audio thread.
    /// The chains' structure as last handed to the engine (which effects, in which order, on or
    /// off): while it stays, a change only of values goes to the running effects directly.
    var pushedStructure: [String] = []

    /// The EQs' settings saved a moment after a run of changes.
    let eqSave = Debouncer(delay: 0.5)

    /// A sample rate change sets audio up anew (default, the safer way) instead of being followed
    /// live.
    /// Real-time mode: a small audio buffer (low latency) and fewer screen updates (meters, plugin
    /// graphics) – audio first.
    var realtimeMode: Bool {
        get { audioState.realtimeMode }
        set {
            audioState.realtimeMode = newValue
            defaults.set(audioState.realtimeMode, forKey: GraphicsLoad.realtimeKey)
            if audioState.isRunning { scheduleRestart(reason: "real-time mode") }
        }
    }

    /// The real-time mode's buffer (frames).
    var realtimeBufferFrames: Int {
        get { audioState.realtimeBufferFrames }
        set {
            audioState.realtimeBufferFrames = newValue
            defaults.set(audioState.realtimeBufferFrames, forKey: Keys.realtimeBufferFrames)
            if audioState.isRunning, realtimeMode { scheduleRestart(reason: "real-time buffer") }
        }
    }

    /// A restart asked for by the router or at login, a moment later (changes often come in a
    /// row), and only while running.
    let restartLater = Debouncer(delay: 1)
    /// The device list changed while audio was being set up (see `deviceListChanged`).
    var deviceListChangedWhileStarting = false
    /// A start waiting for Core Audio to settle after a stop (see `start`).
    var pendingStart: DispatchWorkItem?
    /// Restarts because of overloads, to give up when they don't help (a Mac that's simply busy).
    var overloadRestarts: [Date] = []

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
