import CoreAudio
import Foundation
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
            if isRunning { start() }
        }
    }

    /// Quelle je Ausgangskanal des gewählten Geräts (Index 0 = Ausgang 1).
    /// Wird pro Gerät gespeichert, sodass jede Soundkarte ihr eigenes Routing behält.
    @Published var routes: [ChannelSource] = [] {
        didSet {
            router.setRoutes(routes)
            // Nur speichern, wenn das Gerät gerade da ist – sonst würde ein leeres Routing
            // das gespeicherte überschreiben (z. B. Soundkarte beim Start noch nicht verbunden).
            guard !selectedUID.isEmpty, selectedDevice != nil else { return }
            var all = defaults.dictionary(forKey: Keys.routes) as? [String: [Int]] ?? [:]
            all[selectedUID] = routes.map { Int($0.rawValue) }
            defaults.set(all, forKey: Keys.routes)
        }
    }

    @Published var volume: Double {
        didSet {
            defaults.set(volume, forKey: Keys.volume)
            router.gain = Float(volume)
        }
    }

    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                errorMessage = "Autostart: \(error.localizedDescription)"
            }
        }
    }

    private let router = StereoRouter()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let device = "outputDeviceUID"
        static let routes = "routesByDevice"
        static let volume = "volume"
        static let running = "wasRunning"
    }

    init() {
        let defaults = UserDefaults.standard
        selectedUID = defaults.string(forKey: Keys.device) ?? ""
        volume = defaults.object(forKey: Keys.volume) != nil ? defaults.double(forKey: Keys.volume) : 1.0

        router.gain = Float(volume)

        refreshDevices()
        if selectedUID.isEmpty, let firstMulti = devices.first(where: { $0.outputChannels >= 4 }) ?? devices.first {
            selectedUID = firstMulti.uid
        }
        loadRoutes()
        observeDeviceList()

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

    /// Stellt sicher, dass es für jeden Ausgang des Geräts einen Routing-Eintrag gibt.
    func ensureRoutes() {
        if routes.count != channelCount { loadRoutes() }
    }

    // MARK: Presets

    /// L/R auf alle Paare: 1=L, 2=R, 3=L, 4=R, …
    func presetStereoAllPairs() {
        routes = (0..<channelCount).map { $0 % 2 == 0 ? .left : .right }
    }

    /// Nur 1/2 wie normal, alles andere aus.
    func presetFirstPairOnly() {
        routes = (0..<channelCount).map { $0 == 0 ? .left : ($0 == 1 ? .right : .off) }
    }

    /// Mono-Summe auf alle Ausgänge.
    func presetMonoAll() {
        routes = Array(repeating: .mono, count: channelCount)
    }

    func presetAllOff() {
        routes = Array(repeating: .off, count: channelCount)
    }

    private var channelCount: Int { min(selectedDevice?.outputChannels ?? 0, StereoRouter.maxChannels) }

    private func loadRoutes() {
        let count = channelCount
        let saved = (defaults.dictionary(forKey: Keys.routes) as? [String: [Int]])?[selectedUID]
        if let saved {
            routes = (0..<count).map { i in
                i < saved.count ? ChannelSource(rawValue: UInt8(clamping: saved[i])) ?? .off : .off
            }
        } else {
            presetStereoAllPairs()
        }
    }

    func toggleRunning() { isRunning ? stop() : start() }

    func start() {
        errorMessage = nil
        guard let device = selectedDevice else {
            errorMessage = "Bitte ein Ausgabegerät wählen."
            return
        }
        do {
            try router.start(outputDeviceUID: device.uid)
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
        // Soundkarte abgezogen → sauber stoppen; wieder da → automatisch weiter.
        if isRunning, selectedDevice == nil {
            router.stop()
            isRunning = false
            errorMessage = "Ausgabegerät wurde getrennt."
        } else if !isRunning, selectedDevice != nil, defaults.bool(forKey: Keys.running) {
            start()
        }
    }
}
