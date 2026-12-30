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
///     masterchain://effects?action=show|hide|toggle[&output=3/4]   (no action: toggle)
///     masterchain://rack?action=show|hide|toggle[&output=3/4]      (no output: 1/2)
///     masterchain://menu?action=show|hide|toggle                   (the menu bar menu)
///     masterchain://overview[?action=show|overlay]                 (no action: the overlay, toggled)
///     masterchain://mixer[?tab=mixer|matrix|effects|graph|rules]  (the mixer window at that tab;
///                                                                 no tab: the mixer)
///     masterchain://matrix   masterchain://rules   masterchain://graph   (the same, at that tab)
///     …&action=toggle  (mixer, matrix, rules, graph, settings): closed if it shows that already
///     masterchain://overview?action=toggle                         (the overview window, open or closed)
///     masterchain://settings                                      (the settings window)
///     masterchain://start   masterchain://stop   masterchain://toggle
///     masterchain://restart-audio                                 (audio set up anew)
///     masterchain://quit                                          (MasterChain quits)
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

    @objc private func handle(_ event: NSAppleEventDescriptor, reply _: NSAppleEventDescriptor) {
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
        func value(_ key: String) -> String? {
            items.first { $0.name.lowercased() == key }?.value
        }
        let command = (url.host ?? url.path).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        switch command {
        case "start": if !audioState.isRunning {
                start()
            }
        case "stop": if audioState.isRunning {
                stop()
            }
        case "toggle": toggleRunning()
        case "restart-audio":
            stop()
            start()
        case "quit": AppDelegate.quit()
        case "scene", "state":
            guard let name = value("name"), let scene = sceneLibrary.scene(named: name) else {
                audioState.errorMessage = String(localized: "No scene named “\(value("name") ?? "")”.")
                return
            }
            loadScene(scene.url)
        case "chain":
            guard let pair = pair(for: value("output")) else {
                audioState.errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                return
            }
            guard let name = value("name"), let chain = savedChains().first(where: { $0.name.lowercased() == name.lowercased() }) else {
                audioState.errorMessage = String(localized: "No chain named “\(value("name") ?? "")”.")
                return
            }
            let append = ["1", "true", "yes"].contains(value("append")?.lowercased() ?? "")
            loadChain(chain.url, into: pair, append: append)
        case "bypass":
            guard let pair = pair(for: value("output")) else {
                audioState.errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                return
            }
            switch value("on")?.lowercased() {
            case "1", "true", "yes", "on": setChainBypassed(true, for: pair)
            case "0", "false", "no", "off": setChainBypassed(false, for: pair)
            default: setChainBypassed(!isChainBypassed(pair), for: pair)
            }
        case "effects":
            let pair = value("output").flatMap { self.pair(for: $0) }
            if value("output") != nil, pair == nil {
                audioState.errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                return
            }
            switch value("action")?.lowercased() {
            case "show": showEffectsEditor(pair: pair)
            case "hide": hideEffectsEditor()
            default:
                // Toggle; with an output, a visible window just switches to that pair.
                if isEffectsEditorVisible, pair == nil {
                    hideEffectsEditor()
                } else {
                    showEffectsEditor(pair: pair)
                }
            }
        case "menu":
            let open = MenuBarMenu.isOpen
            switch value("action")?.lowercased() {
            case "show": if !open {
                    MenuBarMenu.click()
                }
            case "hide": if open {
                    MenuBarMenu.click()
                }
            default: MenuBarMenu.click()
            }
        #if !MINIMAL
            case "overview":
                switch value("action")?.lowercased() {
                case "show": showOverview()
                case "toggle": if overviewWindow.isOpenAsWindow {
                        overviewWindow.close()
                    } else {
                        showOverview()
                    }
                default: toggleOverviewOverlay()
                }
            case "mixer", "matrix", "rules", "graph":
                let name = command == "mixer" ? value("tab")?.lowercased() ?? "mixer" : command
                guard let tab = MixerTab(rawValue: name) else {
                    audioState.errorMessage = String(localized: "No mixer tab “\(value("tab") ?? "")”.")
                    return
                }
                // toggle: closed if it shows that tab already
                if value("action")?.lowercased() == "toggle", mixerWindow.isVisible, mixerState.mixerTab == tab {
                    mixerWindow.hide()
                } else {
                    showMixer(tab)
                }
            case "settings":
                if value("action")?.lowercased() == "toggle", settingsWindow.isVisible {
                    settingsWindow.hide()
                } else {
                    showSettings()
                }
            case "rack":
                // One chain per rack: without an output, 1/2's.
                let pair = value("output").flatMap { self.pair(for: $0) } ?? (value("output") == nil ? 0 : nil)
                if pair == nil {
                    audioState.errorMessage = String(localized: "No output “\(value("output") ?? "")”.")
                    return
                }
                switch value("action")?.lowercased() {
                case "show": showRack(pair: pair)
                case "hide": closeRack(pair: pair)
                default: if isRackOpen(pair: pair) {
                        closeRack(pair: pair)
                    } else {
                        showRack(pair: pair)
                    }
                }
        #endif
        default:
            audioState.errorMessage = String(localized: "Unknown command “\(command)”.")
        }
    }

    /// "3/4" (a pair's label) or "3" (one of its channels, counted from 1).
    private func pair(for output: String?) -> Int? {
        guard let output = output?.trimmingCharacters(in: .whitespaces), !output.isEmpty else { return nil }
        if let pair = (0 ..< pairCount).first(where: { pairLabel($0) == output }) {
            return pair
        }
        guard let channel = Int(output), channel >= 1, (channel - 1) / 2 < pairCount else { return nil }
        return (channel - 1) / 2
    }
}

/// The menu bar menu. macOS offers no call to open a menu bar extra, so this clicks
/// MasterChain's status item (found in the app's status bar window).
@MainActor
enum MenuBarMenu {
    static var isOpen: Bool {
        NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtraWindow") }
    }

    static func click() {
        for window in NSApp.windows where String(describing: type(of: window)).contains("NSStatusBarWindow") {
            if let button = statusButton(in: window.contentView) {
                button.performClick(nil)
                return
            }
        }
    }

    private static func statusButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton {
            return button
        }
        for subview in view.subviews {
            if let button = statusButton(in: subview) {
                return button
            }
        }
        return nil
    }
}
