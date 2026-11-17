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
            if isRunning { start() }
        }
    }

    /// Bit n = Kanalpaar n aktiv.
    @Published var pairMask: UInt64 {
        didSet {
            defaults.set(Int64(bitPattern: pairMask), forKey: Keys.pairs)
            router.pairMask = pairMask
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
        static let pairs = "pairMask"
        static let volume = "volume"
        static let running = "wasRunning"
    }

    init() {
        let defaults = UserDefaults.standard
        selectedUID = defaults.string(forKey: Keys.device) ?? ""
        pairMask = defaults.object(forKey: Keys.pairs) != nil
            ? UInt64(bitPattern: Int64(defaults.integer(forKey: Keys.pairs)))
            : 0b11 // Standard: 1/2 und 3/4
        volume = defaults.object(forKey: Keys.volume) != nil ? defaults.double(forKey: Keys.volume) : 1.0

        router.pairMask = pairMask
        router.gain = Float(volume)

        refreshDevices()
        if selectedUID.isEmpty, let firstMulti = devices.first(where: { $0.outputChannels >= 4 }) ?? devices.first {
            selectedUID = firstMulti.uid
        }
        observeDeviceList()

        if self.defaults.bool(forKey: Keys.running) { start() }
    }

    var selectedDevice: OutputDevice? { devices.first { $0.uid == selectedUID } }

    func isPairEnabled(_ pair: Int) -> Bool { pairMask & (UInt64(1) << UInt64(pair)) != 0 }

    func setPair(_ pair: Int, enabled: Bool) {
        if enabled { pairMask |= UInt64(1) << UInt64(pair) } else { pairMask &= ~(UInt64(1) << UInt64(pair)) }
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
        devices = CA.outputDevices()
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
