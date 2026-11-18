import AppKit
import Foundation
import MasterChainCore

/// Commands from outside MasterChain as `masterchain://` URLs – from Terminal (`open` or the
/// `masterchain` command-line tool), the Shortcuts app, Raycast, Alfred … (hotkeys come from
/// those). Outputs are given as a pair ("3/4") or one of its channels ("3").
///
///     masterchain://scene?name=Live
///     masterchain://chain?output=3/4&name=Vocal[&append=1]
///     masterchain://bypass?output=1/2[&on=1|0]        (no `on`: toggle)
///     masterchain://start   masterchain://stop   masterchain://toggle
@MainActor
final class URLCommandHandler: NSObject {
    private weak var model: RouterModel?

    init(model: RouterModel) {
        self.model = model
        super.init()
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handle(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else { return }
        model?.run(url)
    }
}

extension RouterModel {
    /// Runs a `masterchain://` command (see `URLCommandHandler`).
    func run(_ url: URL) {
        guard url.scheme?.lowercased() == "masterchain" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String? { items.first { $0.name.lowercased() == key }?.value }
        let command = (url.host ?? url.path).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        switch command {
        case "start": if !isRunning { start() }
        case "stop": if isRunning { stop() }
        case "toggle": toggleRunning()
        case "scene", "state":
            guard let name = value("name"), let scene = savedScenes().first(where: { $0.name.lowercased() == name.lowercased() }) else {
                errorMessage = String(localized: "No scene named “\(value("name") ?? "")”.")
                return
            }
            loadScene(scene.url)
        case "chain":
            guard let pair = pair(for: value("output")) else {
                errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                return
            }
            guard let name = value("name"), let chain = savedChains().first(where: { $0.name.lowercased() == name.lowercased() }) else {
                errorMessage = String(localized: "No chain named “\(value("name") ?? "")”.")
                return
            }
            let append = ["1", "true", "yes"].contains(value("append")?.lowercased() ?? "")
            loadChain(chain.url, into: pair, append: append)
        case "bypass":
            guard let pair = pair(for: value("output")) else {
                errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                return
            }
            switch value("on")?.lowercased() {
            case "1", "true", "yes", "on": setChainBypassed(true, for: pair)
            case "0", "false", "no", "off": setChainBypassed(false, for: pair)
            default: setChainBypassed(!isChainBypassed(pair), for: pair)
            }
        default:
            errorMessage = String(localized: "Unknown command “\(command)”.")
        }
    }

    /// "3/4" (a pair's label) or "3" (one of its channels, counted from 1).
    private func pair(for output: String?) -> Int? {
        guard let output = output?.trimmingCharacters(in: .whitespaces), !output.isEmpty else { return nil }
        if let pair = (0..<pairCount).first(where: { pairLabel($0) == output }) { return pair }
        guard let channel = Int(output), channel >= 1, (channel - 1) / 2 < pairCount else { return nil }
        return (channel - 1) / 2
    }
}
