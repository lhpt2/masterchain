import AppKit
import CoreAudio
import Foundation
import MasterChainCore
import ServiceManagement

@MainActor
final class RouterModel: ObservableObject {
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var isRunning = false
    @Published var errorMessage: String?

    @Published var selectedUID: String {
        didSet {
            defaults.set(selectedUID, forKey: Keys.device)
            loadRoutes()
            loadVolumes()
            loadEffects()
            if isRunning { start() }
        }
    }

    /// Source per output channel of the selected device (index 0 = output 1).
    /// Saved per device, so every audio interface keeps its own routing.
    @Published var routes: [ChannelSource] = [] {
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
    @Published var pairVolumes: [PairVolume] = [] {
        didSet {
            router.setChannelGains(Volume.channelGains(pairVolumes, channelCount: channelCount))
            guard !selectedUID.isEmpty, selectedDevice != nil, let data = Volume.encode(pairVolumes) else { return }
            var all = defaults.dictionary(forKey: Keys.volumes) as? [String: Data] ?? [:]
            all[selectedUID] = data
            defaults.set(all, forKey: Keys.volumes)
        }
    }

    /// All EQ profiles (shared by all devices).
    @Published var eqProfiles: [EQProfile] {
        didSet {
            if let data = EQStorage.encodeProfiles(eqProfiles) { defaults.set(data, forKey: Keys.eqProfiles) }
            pushEffects()
        }
    }

    /// Whole chain bypassed per output pair (the effects keep their own on/off state). Saved per device.
    @Published var chainBypassed: [Bool] = [] {
        didSet {
            pushEffects()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainBypass) as? [String: [Bool]] ?? [:]
            all[selectedUID] = chainBypassed
            defaults.set(all, forKey: Keys.chainBypass)
        }
    }

    /// Whether input/output gain knobs and meters are shown for each effect.
    @Published var showGainStaging: Bool {
        didSet { defaults.set(showGainStaging, forKey: Keys.showGainStaging) }
    }

    /// Automatic gain compensation for the whole chain, per output pair. Saved per device.
    @Published var chainAutoGain: [Bool] = [] {
        didSet {
            router.effects.setAutoGain(chainAutoGain)
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.chainAutoGain) as? [String: [Bool]] ?? [:]
            all[selectedUID] = chainAutoGain
            defaults.set(all, forKey: Keys.chainAutoGain)
        }
    }

    /// Effect chain per output pair of the selected device (index 0 = 1/2). Saved per device.
    @Published var pairEffects: [[EffectSlot]] = [] {
        didSet {
            pushEffects()
            guard !selectedUID.isEmpty, selectedDevice != nil, let data = EffectStorage.encode(pairEffects) else { return }
            var all = defaults.dictionary(forKey: Keys.effects) as? [String: Data] ?? [:]
            all[selectedUID] = data
            defaults.set(all, forKey: Keys.effects)
        }
    }

    /// Whether the keyboard volume keys control MasterChain instead of the system volume.
    @Published var volumeKeysEnabled: Bool {
        didSet {
            defaults.set(volumeKeysEnabled, forKey: Keys.volumeKeys)
            updateMediaKeyTap(prompt: volumeKeysEnabled)
        }
    }

    /// `true` while the volume keys are enabled but the Accessibility permission is missing.
    @Published private(set) var needsAccessibilityPermission = false

    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
            }
        }
    }

    private let router = StereoRouter()
    private let hud = VolumeHUD()
    private var mediaKeyTap: MediaKeyTap?
    private var permissionTimer: Timer?
    private lazy var effectsWindow = EffectsWindowController(model: self)
    /// Live effect instances by slot ID, reused across changes so filters keep their state.
    private var effectNodes: [UUID: EffectNode] = [:]
    private let defaults = UserDefaults.standard

    private enum Keys {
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
        static let showGainStaging = "showGainStaging"
        static let running = "wasRunning"
    }

    init() {
        LegacyMigration.runOnce()
        let defaults = UserDefaults.standard
        selectedUID = defaults.string(forKey: Keys.device) ?? ""
        volumeKeysEnabled = defaults.bool(forKey: Keys.volumeKeys)
        eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))
        showGainStaging = defaults.bool(forKey: Keys.showGainStaging)

        refreshDevices()
        if selectedUID.isEmpty, let firstMulti = devices.first(where: { $0.outputChannels >= 4 }) ?? devices.first {
            selectedUID = firstMulti.uid
        }
        loadRoutes()
        loadVolumes()
        loadEffects()
        router.onSampleRateChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.pushEffects() }
        }
        observeDeviceList()
        updateMediaKeyTap(prompt: false)

        if self.defaults.bool(forKey: Keys.running) { start() }
    }

    var selectedDevice: OutputDevice? { devices.first { $0.uid == selectedUID } }

    func source(for channel: Int) -> ChannelSource {
        channel < routes.count ? routes[channel] : .off
    }

    func setSource(_ source: ChannelSource, for channel: Int) {
        ensureRoutes()
        guard channel < routes.count else { return }
        routes[channel] = source
    }

    /// Makes sure there is a routing and a volume entry for every output of the device.
    func ensureRoutes() {
        if routes.count != channelCount { loadRoutes() }
        if pairVolumes.count != pairCount { loadVolumes() }
        if pairEffects.count != pairCount { loadEffects() }
    }

    // MARK: Effects

    func chain(for pair: Int) -> [EffectSlot] {
        pair < pairEffects.count ? pairEffects[pair] : []
    }

    func updateChain(for pair: Int, _ change: (inout [EffectSlot]) -> Void) {
        ensureRoutes()
        guard pair < pairEffects.count else { return }
        var chain = pairEffects[pair]
        change(&chain)
        pairEffects[pair] = Array(chain.prefix(EffectChain.maxSlotsPerPair))
    }

    /// Appends a built-in EQ with a new flat profile to the pair's chain and returns the slot ID.
    @discardableResult
    func addEQ(to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let slot = EffectSlot(kind: .eq(profileID: addEQProfile()))
        updateChain(for: pair) { $0.append(slot) }
        return slot.id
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

    func updateSlot(_ id: UUID, in pair: Int, _ change: (inout EffectSlot) -> Void) {
        updateChain(for: pair) { chain in
            guard let index = chain.firstIndex(where: { $0.id == id }) else { return }
            change(&chain[index])
        }
    }

    /// Short description of a chain for the menu, e.g. "EQ: Sub → EQ: Loudness".
    func chainSummary(for pair: Int) -> String {
        let names = chain(for: pair).filter { !$0.bypassed }.map(slotName)
        return names.isEmpty ? String(localized: "No effects") : names.joined(separator: " → ")
    }

    func slotName(_ slot: EffectSlot) -> String {
        switch slot.kind {
        case .eq(let id): return String(localized: "EQ: \(eqProfile(id)?.name ?? "?")")
        }
    }

    func showEffectsEditor(pair: Int? = nil, slot: UUID? = nil) {
        effectsWindow.show(pair: pair, slot: slot)
    }

    // MARK: EQ profiles

    func eqProfile(_ id: UUID?) -> EQProfile? {
        eqProfiles.first { $0.id == id }
    }

    func updateEQProfile(_ id: UUID, _ change: (inout EQProfile) -> Void) {
        guard let index = eqProfiles.firstIndex(where: { $0.id == id }) else { return }
        change(&eqProfiles[index])
    }

    /// Creates a new flat profile and returns its ID.
    @discardableResult
    func addEQProfile() -> UUID {
        let names = Set(eqProfiles.map(\.name))
        var n = eqProfiles.count + 1
        while names.contains(String(localized: "EQ \(n)")) { n += 1 }
        let profile = EQProfile(name: String(localized: "EQ \(n)"))
        eqProfiles.append(profile)
        return profile.id
    }

    /// Deletes a profile and removes the EQ slots that use it (on the selected device;
    /// other devices drop them when their chains are loaded).
    func deleteEQProfile(_ id: UUID) {
        eqProfiles.removeAll { $0.id == id }
        pairEffects = pairEffects.map { $0.filter { $0.eqProfileID != id } }
    }

    /// Pairs of the selected device whose chain uses a profile, e.g. "1/2, 3/4".
    func pairsUsing(_ id: UUID) -> String {
        pairEffects.indices.filter { pairEffects[$0].contains { $0.eqProfileID == id } }
            .map(pairLabel).joined(separator: ", ")
    }

    func isChainBypassed(_ pair: Int) -> Bool {
        pair < chainBypassed.count && chainBypassed[pair]
    }

    func setChainBypassed(_ bypassed: Bool, for pair: Int) {
        var all = (0..<pairCount).map { isChainBypassed($0) }
        guard pair < all.count else { return }
        all[pair] = bypassed
        chainBypassed = all
    }

    /// Gain staging of a slot, in dB.
    func setGain(input: Double? = nil, output: Double? = nil, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            if let input { slot.inputGain = min(max(input, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound) }
            if let output { slot.outputGain = min(max(output, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound) }
        }
    }

    /// Current input and output peak levels (linear) of a running effect.
    func meterLevels(_ slotID: UUID) -> (input: Float, output: Float)? {
        guard let node = effectNodes[slotID] else { return nil }
        return (node.inputPeak, node.outputPeak)
    }

    func isAutoGainOn(_ pair: Int) -> Bool {
        pair < chainAutoGain.count && chainAutoGain[pair]
    }

    func setAutoGain(_ on: Bool, for pair: Int) {
        var all = (0..<pairCount).map { isAutoGainOn($0) }
        guard pair < all.count else { return }
        all[pair] = on
        chainAutoGain = all
    }

    /// The correction the chain's automatic gain compensation applies right now, in dB.
    func autoGainDB(_ pair: Int) -> Double {
        router.effects.autoGainDB(pair: pair)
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
        let savedAutoGain = (defaults.dictionary(forKey: Keys.chainAutoGain) as? [String: [Bool]])?[selectedUID] ?? []
        chainAutoGain = (0..<pairCount).map { $0 < savedAutoGain.count && savedAutoGain[$0] }
        let savedBypass = (defaults.dictionary(forKey: Keys.chainBypass) as? [String: [Bool]])?[selectedUID] ?? []
        chainBypassed = (0..<pairCount).map { $0 < savedBypass.count && savedBypass[$0] }
        let valid = Set(eqProfiles.map(\.id))
        let saved = (defaults.dictionary(forKey: Keys.effects) as? [String: Data])?[selectedUID]
        if let chains = EffectStorage.decode(saved, pairCount: pairCount, validProfileIDs: valid) {
            pairEffects = chains
        } else {
            let old = (defaults.dictionary(forKey: Keys.eqAssignments) as? [String: [String]])?[selectedUID]
            pairEffects = EffectStorage.migrate(eqAssignments: old, pairCount: pairCount, validProfileIDs: valid)
        }
    }

    /// Builds the live effect nodes for every pair and hands them to the audio thread.
    private func pushEffects() {
        let sampleRate = router.sampleRate
        var nodes: [UUID: EffectNode] = [:]
        let chains: [[EffectNode]] = (0..<pairCount).map { pair in
            // A bypassed chain keeps its effects (and their state), but processes none of them.
            chain(for: pair).compactMap { slot -> (EffectNode, Bool)? in
                switch slot.kind {
                case .eq(let id):
                    guard let profile = eqProfile(id) else { return nil }
                    let node = effectNodes[slot.id] as? EQNode ?? EQNode()
                    node.update(profile: profile, sampleRate: sampleRate)
                    node.setGainStaging(inputDB: slot.inputGain, outputDB: slot.outputGain)
                    nodes[slot.id] = node
                    return (node, slot.bypassed)
                }
            }
            .filter { !$0.1 && !isChainBypassed(pair) }
            .map { $0.0 }
        }
        effectNodes = nodes
        router.effects.setChains(chains)
    }

    // MARK: Volume

    var pairCount: Int { Volume.pairCount(channelCount: channelCount) }

    func pairLabel(_ pair: Int) -> String { Volume.pairLabel(pair: pair, channelCount: channelCount) }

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
        // Only take over the keys while MasterChain plays and at least one pair follows them.
        guard isRunning, Volume.summary(pairVolumes) != nil else { return false }
        guard isDown else { return true }

        pairVolumes = Volume.apply(key, fine: fine, to: pairVolumes)
        if let summary = Volume.summary(pairVolumes) {
            let labels = pairVolumes.indices.filter { pairVolumes[$0].followsVolumeKeys }.map(pairLabel)
            hud.show(level: summary.level, muted: summary.muted, label: labels.joined(separator: " · "))
        }
        return true
    }

    // MARK: Presets

    func apply(_ preset: RoutingPreset) {
        routes = preset.routes(channelCount: channelCount)
    }

    private var channelCount: Int { min(selectedDevice?.outputChannels ?? 0, StereoRouter.maxChannels) }

    private func loadRoutes() {
        let saved = (defaults.dictionary(forKey: Keys.routes) as? [String: [Int]])?[selectedUID]
        routes = RoutingStorage.decode(saved, channelCount: channelCount)
    }

    func toggleRunning() { isRunning ? stop() : start() }

    func start() {
        errorMessage = nil
        guard let device = selectedDevice else {
            errorMessage = String(localized: "Please select an output device.")
            return
        }
        do {
            try router.start(outputDeviceUID: device.uid)
            pushEffects() // filters depend on the device's sample rate
            isRunning = true
            defaults.set(true, forKey: Keys.running)
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        router.stop()
        isRunning = false
        defaults.set(false, forKey: Keys.running)
    }

    func refreshDevices() {
        let previousCount = selectedDevice?.outputChannels
        devices = CA.outputDevices()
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
                guard let self, self.isRunning else { return }
                self.start()
            }
        }
    }

    private func deviceListChanged() {
        refreshDevices()
        // Interface unplugged → stop cleanly; plugged back in → resume automatically.
        if isRunning, selectedDevice == nil {
            router.stop()
            isRunning = false
            errorMessage = String(localized: "Output device was disconnected.")
        } else if !isRunning, selectedDevice != nil, defaults.bool(forKey: Keys.running) {
            start()
        }
    }
}
