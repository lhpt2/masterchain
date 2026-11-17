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
                errorMessage = String(localized: "Launch at login: \(error.localizedDescription)")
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

    /// Makes sure there is a routing entry for every output of the device.
    func ensureRoutes() {
        if routes.count != channelCount { loadRoutes() }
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
