import Foundation
import ImageIO
import MasterChainCore
import Network
import QuartzCore
import UniformTypeIdentifiers

/// The bridge for modue control decks (modue.com): MasterChain's plugin for the modue app
/// (`integrations/modue`) connects here, on this Mac only, over a WebSocket. It gets the faders,
/// switches and plugin views it can put on the deck's modules, moves faders and switches mutes,
/// and receives the faders' positions (for the motor faders) and a plugin's graphics as images
/// (for One Touch's screen), touches going back to the plugin.
///
/// Messages are JSON, one per WebSocket text frame:
/// - from the plugin: `hello`; `set {id, value}` (0…1); `step {id, delta}` (knob steps);
///   `press {id}` (toggles); `view {slot, width, height, fps}` / `unview {slot}`;
///   `pointer {slot, x, y, down}` (0…1 of the view);
/// - to the plugin: `targets {faders, toggles, views}` (each `{id, title}`; views `{slot, title}`),
///   `values {values: {id: number}}` (what changed), `frame {slot, image}` (a JPEG data URL).
@MainActor
final class ModueBridge {
    private weak var model: RouterModel?
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var timer: Timer?
    /// The values last sent (only changes go out).
    private var sentValues: [String: Double] = [:]
    private var sentTargets: Data?

    static let defaultPort = 18763

    /// A connected modue app.
    private final class Client {
        let connection: NWConnection
        /// The plugin views it shows, by slot.
        var views: [UUID: View] = [:]
        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    /// A plugin's graphics drawn for a module's screen: a renderer of its own, at the size of the
    /// widget, so the plugin's window keeps its size.
    private final class View {
        let renderer: JSFXGraphicsRenderer
        var fps: Double
        var lastSent: CFTimeInterval = 0
        /// A frame is on its way: the next waits (a slow link doesn't pile frames up).
        var sending = false
        init(renderer: JSFXGraphicsRenderer, fps: Double) {
            self.renderer = renderer
            self.fps = fps
        }
    }

    init(model: RouterModel) {
        self.model = model
        configure()
    }

    /// Starts or stops as Settings → Remote control says.
    func configure() {
        stop()
        guard Stored.defaults.bool(forKey: Keys.modueEnabled) else { return }
        let stored = Stored.defaults.integer(forKey: Keys.moduePort)
        let port = NWEndpoint.Port(rawValue: UInt16(clamping: stored > 0 ? stored : Self.defaultPort)) ?? 18763
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        // This Mac only: the modue app runs here.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            Log.model.note("modue bridge: port %d can't be opened", Int(port.rawValue))
            return
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendState() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        listener?.cancel()
        listener = nil
        for client in clients.values {
            close(client)
        }
        clients = [:]
    }

    /// Whether the bridge listens (Settings shows it).
    var isRunning: Bool {
        listener != nil
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let client = Client(connection: connection)
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                switch state {
                case .failed, .cancelled: self.drop(client)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive(client)
    }

    private func receive(_ client: Client) {
        client.connection.receiveMessage { [weak self, weak client] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                if let data, !data.isEmpty {
                    self.handle(data, from: client)
                }
                if error == nil {
                    self.receive(client)
                } else {
                    self.drop(client)
                }
            }
        }
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        close(client)
    }

    private func close(_ client: Client) {
        for (slot, view) in client.views {
            view.renderer.detachRemote(slot.uuidString)
            view.renderer.stop()
        }
        client.views = [:]
        client.connection.cancel()
    }

    private func send(_ object: [String: Any], to client: Client, completion: (() -> Void)? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        client.connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            MainActor.assumeIsolated { completion?() }
        })
    }

    // MARK: Messages from the plugin

    private func handle(_ data: Data, from client: Client) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = message["type"] as? String else { return }
        let id = message["id"] as? String ?? ""
        switch type {
        case "hello":
            // Everything again: the targets, then all values.
            if let targets = targets() {
                send(targets, to: client)
            }
            send(["type": "values", "values": values()], to: client)
        case "set":
            if let value = (message["value"] as? NSNumber)?.doubleValue {
                set(id, to: min(max(value, 0), 1))
            }
        case "step":
            if let delta = (message["delta"] as? NSNumber)?.doubleValue, let current = values()[id] {
                set(id, to: min(max(current + delta * 0.02, 0), 1))
            }
        case "press":
            toggle(id)
        case "view":
            view(message, for: client)
        case "unview":
            if let slot = (message["slot"] as? String).flatMap(UUID.init(uuidString:)), let view = client.views.removeValue(forKey: slot) {
                view.renderer.detachRemote(slot.uuidString)
                view.renderer.stop()
            }
        case "pointer":
            guard let slot = (message["slot"] as? String).flatMap(UUID.init(uuidString:)), let view = client.views[slot],
                  let x = (message["x"] as? NSNumber)?.doubleValue, let y = (message["y"] as? NSNumber)?.doubleValue else { return }
            view.renderer.remotePointer(x: x, y: y, down: message["down"] as? Bool)
        default:
            break
        }
    }

    // MARK: What the deck can control

    /// Faders (0…1 as the fader in the window), toggles (0/1) and plugin views.
    private func targets() -> [String: Any]? {
        guard let model else { return nil }
        var faders: [[String: String]] = []
        var toggles: [[String: String]] = []
        for pair in 0 ..< model.pairCount {
            let label = model.pairLabel(pair)
            faders.append(["id": "out:\(pair)", "title": String(localized: "Outputs \(label)")])
            toggles.append(["id": "mute:out:\(pair)", "title": String(localized: "Mute outputs \(label)")])
        }
        for mix in model.inputMixes {
            let name = model.displayName(ofMix: mix.id)
            faders.append(["id": "mix:\(mix.id)", "title": name])
            toggles.append(["id": "mute:mix:\(mix.id)", "title": String(localized: "Mute \(name)")])
            for source in mix.sources {
                let title = "\(name) · \(model.sourceName(source.kind))"
                faders.append(["id": "src:\(mix.id):\(source.id)", "title": title])
                toggles.append(["id": "mute:src:\(mix.id):\(source.id)", "title": String(localized: "Mute \(title)")])
            }
        }
        for group in model.mixerGroups where group.kind == .mute {
            toggles.append(["id": "group:\(group.id)", "title": String(localized: "Mute group \(group.name)")])
        }
        toggles.append(["id": "safety", "title": String(localized: "Safety mute")])
        return ["type": "targets", "faders": faders, "toggles": toggles, "views": views()]
    }

    /// Plugins with graphics, in every chain: outputs', mixes', sources'.
    private func views() -> [[String: String]] {
        #if JSFX && !MINIMAL
            guard let model else { return [] }
            var chains: [(index: Int, owner: String)] = (0 ..< model.pairCount).map { ($0, String(localized: "Outputs \(model.pairLabel($0))")) }
            var seen = Set<Int>()
            for mix in model.inputMixes {
                let name = model.displayName(ofMix: mix.id)
                if let index = model.mixChain(of: mix.id) {
                    chains.append((index, name))
                }
                for source in mix.sources {
                    if let index = model.sourceChain(of: source) {
                        chains.append((index, model.sourceName(source.kind)))
                    }
                }
            }
            var out: [[String: String]] = []
            for (index, owner) in chains where seen.insert(index).inserted {
                for slot in model.chain(for: index) where model.jsfxInfo(slot.id)?.hasGraphics == true {
                    out.append(["slot": slot.id.uuidString, "title": "\(owner) · \(model.slotName(slot))"])
                }
            }
            return out
        #else
            return []
        #endif
    }

    /// The values of every fader and toggle.
    private func values() -> [String: Double] {
        guard let model else { return [:] }
        var out: [String: Double] = [:]
        let volumes = model.pairVolumes
        for pair in 0 ..< model.pairCount {
            let volume = pair < volumes.count ? volumes[pair] : PairVolume()
            out["out:\(pair)"] = volume.level
            out["mute:out:\(pair)"] = volume.muted ? 1 : 0
        }
        for mix in model.inputMixes {
            out["mix:\(mix.id)"] = VerticalFader.position(mix.volumeDB, range: InputMix.volumeRange)
            out["mute:mix:\(mix.id)"] = mix.muted ? 1 : 0
            for source in mix.sources {
                out["src:\(mix.id):\(source.id)"] = VerticalFader.position(source.gainDB, range: MixSource.gainRange)
                out["mute:src:\(mix.id):\(source.id)"] = source.muted ? 1 : 0
            }
        }
        for group in model.mixerGroups where group.kind == .mute {
            out["group:\(group.id)"] = group.muted ? 1 : 0
        }
        out["safety"] = model.safetyMute ? 1 : 0
        return out
    }

    private func set(_ id: String, to value: Double) {
        guard let model else { return }
        let parts = id.split(separator: ":").map(String.init)
        switch parts.first {
        case "out":
            guard parts.count == 2, let pair = Int(parts[1]), pair < model.pairCount else { return }
            model.updateVolume(for: pair) { $0.level = value }
        case "mix":
            guard parts.count == 2, let mix = UUID(uuidString: parts[1]) else { return }
            model.updateMix(mix) { $0.volumeDB = VerticalFader.decibels(at: value, range: InputMix.volumeRange) }
        case "src":
            guard parts.count == 3, let mix = UUID(uuidString: parts[1]), let source = UUID(uuidString: parts[2]) else { return }
            model.updateSource(source, in: mix) { $0.gainDB = VerticalFader.decibels(at: value, range: MixSource.gainRange) }
        default:
            // A toggle moved like a fader: on above the middle.
            if values()[id].map({ ($0 >= 0.5) != (value >= 0.5) }) == true {
                toggle(id)
            }
        }
    }

    private func toggle(_ id: String) {
        guard let model else { return }
        let parts = id.split(separator: ":").map(String.init)
        switch parts.first {
        case "group":
            guard parts.count == 2, let group = UUID(uuidString: parts[1]) else { return }
            model.updateGroup(group) { $0.muted.toggle() }
        case "safety":
            model.safetyMute.toggle()
        case "mute":
            switch parts.dropFirst().first {
            case "out":
                guard parts.count == 3, let pair = Int(parts[2]), pair < model.pairCount else { return }
                model.updateVolume(for: pair) { $0.muted.toggle() }
            case "mix":
                guard parts.count == 3, let mix = UUID(uuidString: parts[2]) else { return }
                model.updateMix(mix) { $0.muted.toggle() }
            case "src":
                guard parts.count == 4, let mix = UUID(uuidString: parts[2]), let source = UUID(uuidString: parts[3]) else { return }
                model.updateSource(source, in: mix) { $0.muted.toggle() }
            default:
                break
            }
        default:
            break
        }
    }

    /// Ten times a second: changed targets and values to every client.
    private func sendState() {
        guard !clients.isEmpty else {
            sentValues = [:]
            sentTargets = nil
            return
        }
        if let targets = targets(), let data = try? JSONSerialization.data(withJSONObject: targets, options: .sortedKeys), data != sentTargets {
            sentTargets = data
            for client in clients.values {
                send(targets, to: client)
            }
        }
        let now = values()
        let changed = now.filter { sentValues[$0.key] != $0.value }
        sentValues = now
        guard !changed.isEmpty else { return }
        for client in clients.values {
            send(["type": "values", "values": changed], to: client)
        }
    }

    // MARK: Plugin views

    private func view(_ message: [String: Any], for client: Client) {
        #if JSFX && !MINIMAL
            guard let model, let slot = (message["slot"] as? String).flatMap(UUID.init(uuidString:)),
                  model.jsfxInfo(slot)?.hasGraphics == true else { return }
            let width = (message["width"] as? NSNumber)?.doubleValue ?? 240
            let height = (message["height"] as? NSNumber)?.doubleValue ?? 234
            let fps = min(max((message["fps"] as? NSNumber)?.doubleValue ?? 15, 1), 30)
            if let view = client.views[slot] {
                view.fps = fps
                view.renderer.resize(to: CGSize(width: width, height: height))
                return
            }
            let renderer = JSFXGraphicsRenderer { [weak model] in model?.effectState.effectNodes[slot] as? JSFXNode }
            renderer.resize(to: CGSize(width: width, height: height))
            let view = View(renderer: renderer, fps: fps)
            client.views[slot] = view
            renderer.attachRemote(slot.uuidString) { [weak self, weak client, weak view] image in
                guard let self, let client, let view else { return }
                self.frame(image, slot: slot, view: view, client: client)
            }
        #endif
    }

    private func frame(_ image: CGImage, slot: UUID, view: View, client: Client) {
        let now = CACurrentMediaTime()
        guard !view.sending, now - view.lastSent >= 1 / view.fps - 0.005, let jpeg = Self.jpeg(image) else { return }
        view.lastSent = now
        view.sending = true
        send(["type": "frame", "slot": slot.uuidString, "image": "data:image/jpeg;base64," + jpeg.base64EncodedString()], to: client) { [weak view] in
            view?.sending = false
        }
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

extension ModueBridge {
    /// Where the bridge's settings are in settings.cson (see `SettingField`).
    static let settingFields: [SettingField] = [
        .at(Keys.modueEnabled, "remote.modue.enabled"),
        .at(Keys.moduePort, "remote.modue.port"),
    ]
}
