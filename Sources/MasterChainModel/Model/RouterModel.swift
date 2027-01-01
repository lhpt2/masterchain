import AppKit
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
#if AUDIO_UNITS
    @preconcurrency import AudioToolbox
    import AVFoundation
#endif

/// The menu effects views' names and symbols.
extension MenuEffectsMode {
    package var label: LocalizedStringKey {
        switch self {
        case .compact: "Compact"
        case .list: "List"
        case .single: "One plugin"
        }
    }

    package var symbol: String {
        switch self {
        case .compact: "text.justify.left"
        case .list: "list.bullet"
        case .single: "rectangle.on.rectangle"
        }
    }
}

@MainActor
package final class RouterModel {
    /// The observed state, by subject (the properties below hand it on): kept out of this class,
    /// so looking up its members doesn't expand the observation macros of all of them.
    /// Stored properties here carry their type: without it, every file that uses one had its
    /// initializer type-checked again (the slowest expressions of the whole build).
    /// The interface, routing, volumes, colors and audio settings.
    package let audioState: AudioState = AudioState()
    /// The effect chains, plugins and their states.
    package let effectState: EffectState = EffectState()
    /// The input mixes, their sources and the mixer window.
    package let mixerState: MixerState = MixerState()
    /// How things are shown: windows, overview, racks, display settings.
    package let viewState: ViewState = ViewState()

    /// `captureUID` for "all applications on every interface": a tap of everything that plays,
    /// whatever device it plays to.
    package static let captureAllDevices = "*all*"

    package var capturesAllDevices: Bool {
        captureUID == Self.captureAllDevices
    }

    /// The device being captured, if one is chosen and present.
    package var captureDevice: OutputDevice? {
        captureUID.isEmpty || capturesAllDevices ? nil : audioState.devices.first { $0.uid == captureUID }
    }

    /// What is captured now, to compare (`audioState.capturing`).
    package var captureKey: String? {
        capturesAllDevices ? Self.captureAllDevices : captureDevice?.uid
    }

    /// Name of the system output (System Settings → Sound), for menus.
    /// The system output's name (as last read: the menu doesn't ask Core Audio while drawn).
    package var systemOutputName: String? {
        audioState.systemOutputUID.flatMap { uid in audioState.devices.first { $0.uid == uid }?.name }
    }

    /// Input channels that would feed MasterChain back into itself: a loopback device's
    /// inputs while MasterChain plays on that device too. Worked out when the mixes or the
    /// combined interfaces change (`refreshFeedbackInputs`), not each time it is read.
    /// Every change of a mix calls this (each step of a fader drag): Core Audio is asked at
    /// most once a second, and the observed value is only set when it differs (setting it
    /// redraws every view that read it, equal or not). `force`: now (the interfaces changed).
    package func refreshFeedbackInputs(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(feedbackInputsRead) > 1 else { return }
        feedbackInputsRead = now
        let inputs = InterfaceCombination.current?.feedbackInputs(isLoopback: CA.isLoopback(uid:)) ?? []
        if inputs != feedbackInputs {
            feedbackInputs = inputs
            sourceIndexCache = nil
        }
    }

    /// Whether a source takes one of these input channels.
    package static func source(_ kind: MixSource.Kind, uses channels: Set<Int>) -> Bool {
        switch kind {
        case let .input(channel): channels.contains(channel)
        case let .inputPair(first): channels.contains(first) || channels.contains(first + 1)
        default: false
        }
    }

    /// The sources whose chains run, as last handed to the engine.
    package var pushedSources: [InputMixStorage.Source] = []

    /// While the mixes and the stereo mix change together (a source moving between them): one
    /// update afterwards, not one per step – a step in between (the source in neither) would
    /// set audio up anew, which other apps playing to a MasterChain device (browser tabs) don't
    /// survive.
    package var changingMixes = false

    /// A feedback source has been reported (see `mixesChanged`).
    package var feedbackInputs: Set<Int> = []
    @ObservationIgnored package var feedbackInputsRead: Date = .distantPast

    package func changeMixes(_ change: () -> Void) {
        changingMixes = true
        change()
        changingMixes = false
        mixesChanged()
    }

    package func pushSafetyLimit() {
        router.setSafetyLimit(safetyMute ? Float(Decibels.gain(safetyLimitDB)) : 0)
    }

    /// The output pairs in a safety mute mask.
    package func safetyMutedPairs(_ mask: UInt64? = nil) -> [Int] {
        let mask = mask ?? audioState.safetyMuted
        return (0 ..< min(pairCount, 64)).filter { mask & (1 << UInt64($0)) != 0 }
    }

    /// Lets output pairs play again after the safety mute (all of them: nil).
    package func releaseSafetyMute(pair: Int? = nil) {
        let pairs: UInt64 = pair.map { $0 < 64 ? 1 << UInt64($0) : 0 } ?? .max
        router.resetSafety(pairs)
        checkSafetyMute()
    }

    /// The sources' input gains (linear, negative for an inverted polarity) to the engine.
    package func pushSourceInputGains() {
        var gains = sourceInputGains.mapValues { Float(Decibels.gain($0)) }
        for key in invertedSources {
            gains[key] = -(gains[key] ?? 1)
        }
        router.setSourceInputGains(gains)
    }

    /// The pairs in mono as a bit mask (pairs from 64 on can't be).
    package static func monoMask(_ volumes: [PairVolume]) -> UInt64 {
        var mask: UInt64 = 0
        for (pair, volume) in volumes.prefix(64).enumerated() where volume.mono {
            mask |= 1 << UInt64(pair)
        }
        return mask
    }

    /// The pairs the engine plays in mono: those switched to mono (an output's Mono button) and
    /// MasterChain's mono outputs (Settings → Audio, the channel list).
    package var monoPairMask: UInt64 {
        let outputs = InterfaceCombination.isCombined(selectedUID) ? (InterfaceCombination.current?.monoOutputMask ?? 0) : 0
        // A surround output: no mono check (its pairs aren't left and right).
        var volumes = volumesFollowingSurround(audioState.pairVolumes)
        for pair in volumes.indices where output(ofPair: pair).width > 2 {
            volumes[pair].mono = false
        }
        return Self.monoMask(volumes) | outputs
    }

    /// The brickwall limiters to the engine (a surround output's later pairs: its first one's).
    package func pushLimits() {
        router.setLimits(volumesFollowingSurround(audioState.pairVolumes).map { $0.limitDB.map { Float(Decibels.gain($0)) } ?? 0 })
    }

    /// Whether output pair `pair` is a mono output of its own (not only switched to mono).
    package func isMonoOutput(_ pair: Int) -> Bool {
        InterfaceCombination.isCombined(selectedUID) && (InterfaceCombination.current?.isMonoOutput(pair) ?? false)
    }

    package func pushMonoPairs() {
        router.setMonoPairs(monoPairMask)
    }

    // MARK: Surround outputs (Settings → Audio, the channel list)

    /// For each output pair, the first pair of its output (a surround output's later pairs:
    /// its first one; every other pair: itself).
    package var outputLeads: [Int] {
        guard InterfaceCombination.isCombined(selectedUID), let leads = InterfaceCombination.current?.outputLeads else {
            return Array(0 ..< pairCount)
        }
        return (0 ..< pairCount).map { $0 < leads.count ? leads[$0] : $0 }
    }

    /// An output pair's output: its first pair and channel count (1 mono, 2 stereo, more:
    /// surround).
    package func output(ofPair pair: Int) -> (pair: Int, width: Int) {
        guard InterfaceCombination.isCombined(selectedUID), let combination = InterfaceCombination.current else { return (pair, 2) }
        return combination.output(ofPair: pair)
    }

    /// The pairs of the output that starts at `pair` (one, but for a surround output).
    package func pairs(ofOutput pair: Int) -> [Int] {
        let output = output(ofPair: pair)
        return Array(output.pair ..< min(output.pair + (max(output.width, 2) + 1) / 2, max(pairCount, output.pair + 1)))
    }

    /// A later pair of a surround output (its strip, fader and menu entries are its first pair's).
    package func isLaterSurroundPair(_ pair: Int) -> Bool {
        let leads = outputLeads
        return pair < leads.count && leads[pair] != pair
    }

    /// The pair volumes as played: a surround output's later pairs with its first pair's volume,
    /// mute and limiter.
    package func volumesFollowingSurround(_ volumes: [PairVolume]) -> [PairVolume] {
        let leads = outputLeads
        var result = volumes
        for pair in result.indices where pair < leads.count && leads[pair] != pair && leads[pair] < volumes.count {
            result[pair] = volumes[leads[pair]]
            result[pair].mono = false
        }
        return result
    }

    /// The outputs shown as strips: the active pairs, a surround output once (by its first pair).
    package var outputStripPairs: [Int] {
        let leads = outputLeads
        var seen = Set<Int>()
        return chainPairs.map { $0 < leads.count ? leads[$0] : $0 }.filter { seen.insert($0).inserted }.sorted()
    }

    /// Whether any pair of an output is muted for safety.
    package func isSafetyMuted(output pair: Int) -> Bool {
        pairs(ofOutput: pair).contains { $0 < 64 && audioState.safetyMuted & (1 << UInt64($0)) != 0 }
    }

    /// An output's safety mute released (all its pairs).
    package func releaseSafetyMute(output pair: Int) {
        let mask = pairs(ofOutput: pair).reduce(UInt64(0)) { $0 | ($1 < 64 ? 1 << UInt64($1) : 0) }
        router.resetSafety(mask)
        checkSafetyMute()
    }

    /// Whether a mix plays on an output: on a surround output, each of its channels (as many as
    /// both have) on the output's channel of the same number.
    package func mix(_ mix: InputMix, playsOnOutput pair: Int) -> Bool {
        let output = output(ofPair: pair)
        guard output.width > 2 else { return mix.outputPairs.contains(pair) }
        let count = min(mix.channels, output.width)
        return count > 0 && (0 ..< count).allSatisfy { mix.outputs(ofChannel: $0).contains(2 * output.pair + $0) }
    }

    /// A mix onto an output or off it (a surround output: channel by channel, see above; off:
    /// none of its channels plays there any more).
    package func setMix(_ id: UUID, onOutput pair: Int, _ on: Bool) {
        let output = output(ofPair: pair)
        guard output.width > 2 else {
            if let index = inputMixes.firstIndex(where: { $0.id == id }) {
                setMix(index, onPair: output.pair, on)
            }
            return
        }
        let first = 2 * output.pair
        let span = first ..< first + output.width
        updateMix(id) { mix in
            for channel in 0 ..< max(mix.channels, mix.outputs.count) {
                for target in mix.outputs(ofChannel: channel) where span.contains(target) {
                    mix.setOutput(target, ofChannel: channel, false)
                }
            }
            if on {
                for channel in 0 ..< min(mix.channels, output.width) {
                    mix.setOutput(first + channel, ofChannel: channel, true)
                }
            }
        }
    }

    package func toggleMix(_ id: UUID, onOutput pair: Int) {
        guard let mix = inputMixes.first(where: { $0.id == id }) else { return }
        setMix(id, onOutput: pair, !self.mix(mix, playsOnOutput: pair))
    }

    package static let sourceInputGainRange: ClosedRange<Double> = -24 ... 24

    package func sourceInputGain(_ chainKey: String) -> Double {
        sourceInputGains[chainKey] ?? 0
    }

    package func setSourceInputGain(_ db: Double, for chainKey: String) {
        let db = min(max(db, Self.sourceInputGainRange.lowerBound), Self.sourceInputGainRange.upperBound)
        sourceInputGains[chainKey] = abs(db) < 0.05 ? nil : db
    }

    /// The saved input gains, to the engine (at launch).
    package func loadSourceInputGains() {
        #if !MINIMAL
            // (Minimal: no input gain to set, the full version's ones aren't loaded.)
            sourceInputGains = (defaults.dictionary(forKey: Keys.sourceInputGains) as? [String: Double]) ?? [:]
        #endif
    }

    /// The mixes' order (their chains' indices), as last handed to the engine.
    package var pushedMixIDs: [UUID] = []

    /// The sources of all mixes with their chains, each chain once (the engine's order; their
    /// chains are `sourceChain(index)`).
    package var mixSources: [InputMixStorage.Source] {
        InputMixStorage.sources(engineMixes)
    }

    /// The mixes saved a moment after a run of changes.
    package let mixesSave: Debouncer = Debouncer(delay: 0.5)

    package func scheduleMixesSave() {
        mixesSave.schedule { [weak self] in self?.writeMixes() }
    }

    /// A pending save of the mixes now.
    package func saveMixesNow() {
        mixesSave.flush()
    }

    /// True while Audio Units' states are copied into their slots.
    package var capturingStates = false
    /// The chains saved a moment after a run of changes (a gain slider being dragged, several
    /// states captured): with Audio Units' states the data can be large.
    package let effectsSave: Debouncer = Debouncer(delay: 0.5)

    package func scheduleEffectsSave() {
        effectsSave.schedule { [weak self] in self?.writeEffects() }
    }

    /// A pending save of the chains now (before they are read back, the device changes, or the
    /// app quits).
    package func saveEffectsNow() {
        effectsSave.flush()
    }

    // MARK: Saved setup (the working copy of current.mcscene)

    /// A value of the setup MasterChain keeps (routing, volumes, chains …); it plays on one
    /// device of its own, so there is one of each.
    package func stored<T>(_ key: String) -> T? {
        defaults.object(forKey: key) as? T
    }

    /// Keeps a value of the setup (nil removes it). Only while the interface is present –
    /// otherwise an empty routing or chain of one not yet connected would overwrite the saved one
    /// – unless `whenAbsent` (the scene names).
    package func store(_ value: Any?, _ key: String, whenAbsent: Bool = false) {
        guard !selectedUID.isEmpty, whenAbsent || selectedDevice != nil else { return }
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    package let router: StereoRouter = StereoRouter()
    package let hud: VolumeHUD = VolumeHUD()
    package var mediaKeyTap: MediaKeyTap?
    package var permissionTimer: Timer?
    /// The app's windows (`AppUI`), handed in by the app at launch.
    package var ui: (any AppUI)?

    package struct LoadedChain: Codable, Equatable {
        package var name: String
        package var slotIDs: [UUID]
    }

    package func rememberLoadedChain(_ name: String, for pair: Int) {
        loadedChains[String(pair)] = LoadedChain(name: name, slotIDs: chain(for: pair).map(\.id))
    }

    /// What the menu shows for a pair: the name of its loaded chain (with ✱ once effects were
    /// added, removed or reordered), or a summary of its effects.
    package func chainTitle(for pair: Int) -> String {
        let current = chain(for: pair)
        guard !current.isEmpty, let loaded = loadedChains[String(pair)] else { return chainSummary(for: pair) }
        return loaded.slotIDs == current.map(\.id) ? loaded.name : loaded.name + " ✱"
    }

    /// Whether a plugin's window has a minimal title bar: its own choice, else the setting.
    package func pluginMinimalTitleBar(_ slotID: UUID) -> Bool {
        pluginMinimalTitleBars[slotID] ?? minimalTitleBars
    }

    package func setPluginMinimalTitleBar(_ on: Bool, for slotID: UUID) {
        // The same as the setting for all: no choice of its own.
        pluginMinimalTitleBars[slotID] = on == minimalTitleBars ? nil : on
    }

    /// Set while the app quits, so closing windows then isn't remembered as "closed".
    package var isTerminating = false
    /// Receives `masterchain://` commands (command-line tool, Shortcuts, …).
    package var urlCommands: URLCommandHandler?
    /// OSC and MIDI (Settings → Remote control).
    package var remoteControl: RemoteControl?
    /// Undo and redo (⌘Z, ⇧⌘Z).
    package var undoHistory: UndoHistory?
    package var terminationObserver: NSObjectProtocol?

    // Open rack windows by key.
    #if !MINIMAL

    #endif


    #if AUDIO_UNITS
        /// The Audio Units' interfaces: kept, handed out, asked for (see `AUInterfaces`).
        @ObservationIgnored package let auInterfaces = AUInterfaces()
    #endif
    package let defaults: UserDefaults = Stored.defaults

    package init() {
        MiddleButtonScrolling.start()
        let defaults = Stored.defaults
        // No saved setup in the working copy (routing is always stored once there is one): it
        // comes from current.mcscene (see `CurrentSceneFile.needsLoad`).
        CurrentSceneFile.needsLoad = defaults.array(forKey: Keys.routes) == nil
        effectState.eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))
        effectState.jsfxFolders = defaults.stringArray(forKey: Keys.jsfxFolders) ?? [JSFXScanner.reaperEffectsFolder()]
        // The last chosen view; the list by default.
        viewState.menuEffectsMode = MenuEffectsMode(rawValue: defaults.string(forKey: Keys.menuEffectsMode) ?? "") ?? .list
        viewState.showPlacementInPluginWindows = true // always shown (the option was removed)
        viewState.openWindowStates = Self.loadOpenWindowStates(defaults)
        effectState.startupChains = defaults.dictionary(forKey: Keys.startupChains) as? [String: String] ?? [:]
        if let data = defaults.data(forKey: Keys.loadedChains),
           let saved = try? JSONDecoder().decode([String: LoadedChain].self, from: data)
        {
            effectState.loadedChains = saved
        }
        audioState.pairColors = defaults.dictionary(forKey: Keys.pairColors) as? [String: String] ?? [:]
        viewState.menuSelectedSlots = defaults.dictionary(forKey: Keys.menuSelectedSlots) as? [String: String] ?? [:]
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
        audioState.phase = .starting
        let began = Date()
        StereoRouter.setupQueue.async { [weak self] in
            _ = CA.outputDevices()
            _ = CA.defaultOutputDeviceUID()
            _ = MasterChainDevices.existing()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let took = Date().timeIntervalSince(began)
                    if took > 0.2 {
                        Log.audio.note("Core Audio answered after %.0f ms (off the main thread)", took * 1000)
                    }
                    self?.finishLaunch()
                }
            }
        }
    }

    package var selectedDevice: OutputDevice? {
        audioState.devices.first { $0.uid == selectedUID }
    }

    package func source(for channel: Int) -> ChannelSource {
        channel < routes.count ? routes[channel] : .off
    }

    package func setSource(_ source: ChannelSource, for channel: Int) {
        ensureRoutes()
        guard channel < routes.count else { return }
        routes[channel] = source
        if source.inputIndex != nil {
            checkInputAccess()
        }
    }

    /// Names of the selected device's input channels (routes can play one of them, mono).
    package var inputNames: [String] {
        selectedDevice?.inputNames ?? []
    }

    /// Makes sure there is a routing and a volume entry for every output of the device.
    package func ensureRoutes() {
        if routes.count != channelCount {
            loadRoutes()
        }
        if pairVolumes.count != pairCount {
            loadVolumes()
        }
        if pairEffects.count != pairCount {
            loadEffects()
        }
    }

    // MARK: Input mixes

    /// The mix sources' chains are addressed like pairs, from here on (the engine's index).
    package static let sourceChainBase = EffectEngine.sourceChainBase

    // MARK: Mixes' chains

    /// The input mixes' chains are addressed like pairs, from here on (index = the mix's place
    /// in `inputMixes`).
    package static let mixChainBase = EffectEngine.mixChainBase

    // MARK: Devices that play

    /// When a MasterChain device's capture last had a level (see `isIdleDevice`).
    /// Not observed: the mixer's strips write it while they are drawn – observed, every write
    /// redrew all of them again, over and over (the mixer made the whole Mac slow).
    @ObservationIgnored package var deviceLastHeard: [String: Date] = [:]

    /// The processes that play, read at most once a second (for all strips together), in the
    /// background (Core Audio can take long to answer, with Bluetooth devices especially).
    /// Not observed, like `deviceLastHeard`; the strips read it every two seconds anyway.
    @ObservationIgnored package var processesRead: (time: Date, processes: [CA.AudioProcessInfo]) = (.distantPast, [])
    @ObservationIgnored package var processesReading = false

    /// What is dragged in the mixer: a mix's source, or an application.
    package enum MixerDrag {
        case source(mix: UUID, source: UUID)
        case app(bundleID: String, name: String)

        package var text: String {
            switch self {
            case let .source(mix, source): "masterchain-source:\(mix.uuidString):\(source.uuidString)"
            case let .app(bundleID, name): "masterchain-app:\(bundleID):\(name)"
            }
        }

        package init?(_ text: String) {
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

    /// Meter levels as shown (mixes, sources, outputs): peaks falling by 20 dB/s.
    package let meters: FallingMeters = FallingMeters()

    /// Mix sources' last peaks (shared by the meters of all mixes they are in).
    /// Not observed (like the two below): the meters write them while they are drawn, many
    /// times a second – observed, every write redrew every meter that read them.
    @ObservationIgnored package var sourcePeaks: [String: (left: Float, right: Float, time: Date)] = [:]

    /// The output channels' RMS, read once per frame for all strips.
    @ObservationIgnored package var channelRMSRead: (rms: [Float], time: Date) = ([], .distantPast)

    /// A mix source's place in the engine (`mixSources`) by its chain key – worked out once per
    /// change of the mixes, not per meter and frame (nil: anew).
    @ObservationIgnored package var sourceIndexCache: [String: Int]?

    /// Peaks as meters show them: falling by 20 dB/s. (Each meter is read by one view.)
    /// The output channels' peaks, taken once for all strips (the engine resets them when read).
    @ObservationIgnored package var channelPeaks: (peaks: [Float], time: Date) = ([], .distantPast)

    package static let mixDragPrefix = "masterchain-mix:"

    package static let diagnosisMix = UUID()

    /// A mixer strip's width: at least room for its fader, meters with their peak readout and
    /// the column of its mute groups (`GroupColumn`), with the strip's padding.
    package static let stripWidthRange: ClosedRange<CGFloat> = 120 ... 420
    /// A JSFX plugin's embedded view in a strip: its height when its `@gfx` line names none (with
    /// the strip's width: like REAPER's track panel), and how far it can be dragged
    /// (high enough for plugins drawn as a whole channel strip, as in REAPER's mixer).
    package static let defaultMixerJSFXHeight: CGFloat = 60
    package static let mixerJSFXHeightRange: ClosedRange<CGFloat> = 30 ... 600
    /// … for a plugin not drawn as a mixer strip (a wide `@gfx` size or none; the strip's width):
    /// kept flat, like REAPER's track panel.
    package static let mixerJSFXFlatHeightRange: ClosedRange<CGFloat> = 30 ... 160

    package static let defaultMixerFaderShare = 0.6
    package static let mixerFaderShareRange: ClosedRange<Double> = 0.25 ... 0.85
    /// The height handle, pan, mute/solo and the value above and below the fader itself.
    package static let faderControlsHeight: CGFloat = 68

    package var latencyTimer: Timer?

    // MARK: Rules for applications (see AppRules.swift)

    /// Launches (bundle ID # process ID) a rule already acted on.
    package var appliedRuleLaunches: Set<String> = []
    package var appRulesTimer: Timer?

    package var overviewHotKey: GlobalHotKey?
    /// MasterChain opened again while it runs: the overview.
    package var reopenObserver: NSObjectProtocol?

    #if JSFX

    #endif

    // The graphics renderer of a JSFX slot (shared by its window, editor, menu and rack),
    // or `nil` if the slot has no loaded plugin with graphics.
    #if JSFX && !MINIMAL
    #endif

    /// The note for such a plugin, where its interface is shown.
    package static let remoteAudioUnitNote = String(localized: "This plugin runs in a process of its own (macOS does that for some plugins, e.g. Intel ones under Rosetta). It checks where the mouse is itself, so it is shown at its own size – scaled, its buttons would miss.")

    package var jsfxStateTimer: Timer?

    // Returns a running node for a JSFX slot: the existing one if file and sample rate still
    // match, otherwise a freshly loaded one. Records load errors.
    #if JSFX
    #endif

    #if AUDIO_UNITS

        // MARK: Audio Units

        /// ~/Library/Audio/Plug-Ins/Components, where AUv2 plugins are installed for this user.
        /// More folders with Audio Units (AUv2 `.component` bundles), besides the ones macOS knows:
        /// registered for MasterChain while it runs (see `AUFolders`).
        package var auFolders: [String] {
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
    package var pushedStructure: [String] = []

    /// The EQs' settings saved a moment after a run of changes.
    package let eqSave: Debouncer = Debouncer(delay: 0.5)

    /// A restart asked for by the router or at login, a moment later (changes often come in a
    /// row), and only while running.
    package let restartLater: Debouncer = Debouncer(delay: 1)
    /// The device list changed while audio was being set up (see `deviceListChanged`).
    package var deviceListChangedWhileStarting = false
    /// The interfaces' level controls watched for changes made on the hardware (see
    /// `watchHardwareVolumes`): what is watched, and how to stop.
    package var hardwareVolumeWatches: [String: () -> Void] = [:]
    /// A start waiting for Core Audio to settle after a stop (see `start`).
    package var pendingStart: DispatchWorkItem?
    /// A scene's crossfade running (see `RouterModel_SceneFade`).
    package var sceneFadeTimer: Timer?
    /// Restarts because of overloads, to give up when they don't help (a Mac that's simply busy).
    package var overloadRestarts: [Date] = []
}

/// Views follow the model: its properties read the observed state objects.
extension RouterModel: Observable {}
