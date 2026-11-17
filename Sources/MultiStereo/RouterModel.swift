import AppKit
import CoreAudio
import Foundation
import MultiStereoCore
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
            loadEQAssignments()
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
            pushEQ()
        }
    }

    /// EQ profile per output pair of the selected device (`nil` = no EQ). Saved per device.
    @Published var pairEQ: [UUID?] = [] {
        didSet {
            pushEQ()
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.eqAssignments) as? [String: [String]] ?? [:]
            all[selectedUID] = EQStorage.encodeAssignments(pairEQ)
            defaults.set(all, forKey: Keys.eqAssignments)
        }
    }

    /// Whether the keyboard volume keys control MultiStereo instead of the system volume.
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
    private lazy var eqWindow = EQWindowController(model: self)
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let device = "outputDeviceUID"
        static let routes = "routesByDevice"
        static let volumes = "pairVolumesByDevice"
        static let volumeKeys = "volumeKeysEnabled"
        static let eqProfiles = "eqProfiles"
        static let eqAssignments = "eqAssignmentsByDevice"
        static let running = "wasRunning"
    }

    init() {
        let defaults = UserDefaults.standard
        selectedUID = defaults.string(forKey: Keys.device) ?? ""
        volumeKeysEnabled = defaults.bool(forKey: Keys.volumeKeys)
        eqProfiles = EQStorage.decodeProfiles(defaults.data(forKey: Keys.eqProfiles))

        refreshDevices()
        if selectedUID.isEmpty, let firstMulti = devices.first(where: { $0.outputChannels >= 4 }) ?? devices.first {
            selectedUID = firstMulti.uid
        }
        loadRoutes()
        loadVolumes()
        loadEQAssignments()
        router.onSampleRateChange = { [weak self] _ in
            MainActor.assumeIsolated { self?.pushEQ() }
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
        if pairEQ.count != pairCount { loadEQAssignments() }
    }

    // MARK: Equalizer

    func eqProfileID(for pair: Int) -> UUID? {
        pair < pairEQ.count ? pairEQ[pair] : nil
    }

    func setEQProfile(_ id: UUID?, for pair: Int) {
        ensureRoutes()
        guard pair < pairEQ.count else { return }
        pairEQ[pair] = id
    }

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

    func deleteEQProfile(_ id: UUID) {
        eqProfiles.removeAll { $0.id == id }
        // Other devices drop the deleted ID when their assignments are loaded.
        pairEQ = pairEQ.map { $0 == id ? nil : $0 }
    }

    /// Pairs of the selected device that use a profile, e.g. "1/2, 3/4".
    func pairsUsing(_ id: UUID) -> String {
        pairEQ.indices.filter { pairEQ[$0] == id }.map(pairLabel).joined(separator: ", ")
    }

    func showEQEditor(selecting id: UUID? = nil) {
        eqWindow.show(selecting: id)
    }

    private func loadEQAssignments() {
        let saved = (defaults.dictionary(forKey: Keys.eqAssignments) as? [String: [String]])?[selectedUID]
        pairEQ = EQStorage.decodeAssignments(saved, pairCount: pairCount, validIDs: Set(eqProfiles.map(\.id)))
    }

    /// Computes the filters for every output channel and hands them to the audio thread.
    private func pushEQ() {
        let sampleRate = router.sampleRate
        var cache: [UUID: ChannelEQ] = [:]
        let channels: [ChannelEQ?] = (0..<channelCount).map { channel in
            guard let id = eqProfileID(for: channel / 2), let profile = eqProfile(id) else { return nil }
            if let cached = cache[id] { return cached }
            let eq = ChannelEQ(sections: GraphicEQ.sections(gains: profile.gains, sampleRate: sampleRate),
                               preamp: GraphicEQ.decibelsToGain(profile.preamp))
            cache[id] = eq
            return eq
        }
        router.eq.update(channels)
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
        // Only take over the keys while MultiStereo plays and at least one pair follows them.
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
            pushEQ() // filters depend on the device's sample rate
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
            loadEQAssignments()
        }
    }

    private func observeDeviceList() {
        var addr = CA.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in
            Task { @MainActor in self?.deviceListChanged() }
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
