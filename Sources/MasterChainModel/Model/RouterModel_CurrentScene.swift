import AppKit
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation

/// What plays now as a scene: ~/Library/Application Support/MasterChain/current.mcscene – the
/// outputs' routing and volumes, the chains, the mixer, the colors, windows, overview and channel
/// names, like a scene saved with those parts (the settings are settings.cson's, the display
/// settings too). Written sparingly (at most every `delay` seconds while things change, at once at quit and when MasterChain goes to the background); read at launch and when it is changed from
/// outside (an editor) – then loaded like a scene. A double-click in the Finder opens it in
/// MasterChain like any scene.
///
/// It names no hardware: the routing, volumes and chains are MasterChain's own outputs; which
/// interface each of them plays on is this Mac's (Settings → Audio, settings.cson). The scene
/// notes where its outputs played (`outputs`), so on other hardware they find interfaces of the
/// same name (`applyOutputHints`).
@MainActor
package enum CurrentSceneFile {
    package static var url: URL {
        AppFolders.base.appendingPathComponent("current." + MasterChainScene.fileExtension)
    }

    /// The parts it holds.
    package static let parts: Set<ScenePart> = Set(ScenePart.allCases).subtracting([.settings, .display, .launch])

    package fileprivate(set) weak static var model: RouterModel?
    fileprivate static var lastWritten = ""
    /// A digest of the scene as last written (before it is turned into text).
    fileprivate static var lastSnapshot: String?
    fileprivate static var pending: DispatchWorkItem?
    fileprivate static var watcher: DispatchSourceFileSystemObject?
    /// Loading it: what that changes isn't written back meanwhile.
    fileprivate static var loading = false
    fileprivate static var stopped = false
    /// The working copy has none of the setup yet (MasterChain's first launch with this file, or
    /// the preferences were cleared): it comes from current.mcscene. Noted at the start of
    /// `init`, before anything stores a default.
    package static var needsLoad = false

    /// A digest of a text (noted with the state: a file changed while MasterChain wasn't running
    /// is loaded at launch).
    fileprivate static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// How long changes are collected before the setup is written: the file isn't rewritten at every
    /// step (a fader drag, a plugin's state), and the disk is spared. What is pending is written at
    /// once when MasterChain quits or goes to the background (`flush`).
    package static let delay: TimeInterval = 30

    /// Notes that the setup changed: written after `delay` (not postponed by further changes – a
    /// steady stream of them still gets written every `delay`).
    package static func scheduleWrite() {
        guard !loading, !stopped, model != nil, pending == nil else { return }
        let item = DispatchWorkItem {
            MainActor.assumeIsolated {
                pending = nil
                model?.writeCurrentScene()
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Writes what is pending now.
    package static func flush() {
        guard let item = pending else { return }
        item.cancel()
        pending = nil
        model?.writeCurrentScene()
    }

    /// From now on nothing is written (a backup restored: MasterChain restarts with its files).
    package static func stop() {
        stopped = true
        pending?.cancel()
        pending = nil
        watcher?.cancel()
    }

    fileprivate static func watch() {
        watcher?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { watch() } }
                    return
                }
                if text != lastWritten, !stopped {
                    model?.loadCurrentScene()
                }
                if source.data.contains(.rename) || source.data.contains(.delete) {
                    watch()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}

extension RouterModel {
    /// At launch, once the state is loaded: current.mcscene loaded if it changed since MasterChain
    /// last wrote it (by hand, restored from a backup), else written from the state; then kept.
    package func startCurrentScene() {
        CurrentSceneFile.model = self
        if let text = try? String(contentsOf: CurrentSceneFile.url, encoding: .utf8),
           CurrentSceneFile.needsLoad || CurrentSceneFile.digest(text) != defaults.string(forKey: Keys.currentSceneDigest)
        {
            loadCurrentScene()
        } else {
            writeCurrentScene()
        }
        CurrentSceneFile.watch()
        // What changes the state is kept in the settings' working copy: every change there
        // schedules a write (debounced).
        SettingsFile.onChange = { CurrentSceneFile.scheduleWrite() }
        // Quitting, or going to the background: what is pending is written now.
        for name in [NSApplication.willTerminateNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    SettingsFile.flush()
                    CurrentSceneFile.flush()
                }
            }
        }
    }

    /// Writes current.mcscene (only what changed; comments and layout stay).
    package func writeCurrentScene() {
        guard !CurrentSceneFile.stopped, let device = selectedDevice else { return }
        var state = sceneSnapshot(name: String(localized: "Current"), deviceName: device.name, withWindows: true)
        state.display = nil
        state.channelNames = ChannelNaming.exported
        state.overview = currentOverviewData()
        state.outputs = outputHints()
        state.state = SettingsFile.stateValues(layoutOnly: false)
        state.parts = ScenePart.allCases.filter { CurrentSceneFile.parts.contains($0) }.map(\.rawValue)
        let url = CurrentSceneFile.url
        // Nothing changed since the last write (the setup is written some time after each change
        // of any setting, most of them don't touch it): no file work at all.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let snapshot = (try? encoder.encode(state)).map { CurrentSceneFile.digest(String(decoding: $0, as: UTF8.self)) }
        if let snapshot, snapshot == CurrentSceneFile.lastSnapshot, FileManager.default.fileExists(atPath: url.path) {
            return
        }
        CurrentSceneFile.lastSnapshot = snapshot
        let original = try? String(contentsOf: url, encoding: .utf8)
        guard let data = try? state.readableFileData(updating: original) else { return }
        let text = String(decoding: data, as: UTF8.self)
        CurrentSceneFile.lastWritten = text
        defaults.set(CurrentSceneFile.digest(text), forKey: Keys.currentSceneDigest)
        guard text != original else { return }
        try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        CurrentSceneFile.watch()
    }

    /// Loads current.mcscene like a scene (its parts), after it changed outside MasterChain.
    package func loadCurrentScene() {
        let url = CurrentSceneFile.url
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        CurrentSceneFile.loading = true
        loadScene(url, parts: CurrentSceneFile.parts)
        CurrentSceneFile.loading = false
        CurrentSceneFile.lastWritten = text
        // As loaded: written anew from the state (what didn't apply here goes)
        writeCurrentScene()
    }

    // MARK: Where the outputs play

    /// Per output pair: the interface and channel it plays on now (from the combination of
    /// interfaces, Settings → Audio).
    package func outputHints() -> [MasterChainScene.OutputHint]? {
        guard let combination = InterfaceCombination.current else { return nil }
        let channels = combination.channels(inputs: false)
        return (0 ..< pairCount).map { pair in
            let index = pair * 2
            guard index < channels.count, let uid = channels[index].device, let channel = channels[index].index,
                  !InterfaceCombination.isPlaceholder(uid)
            else {
                return MasterChainScene.OutputHint(device: "", channel: 0)
            }
            let name = combination.members.first { $0.uid == uid }?.name ?? uid
            return MasterChainScene.OutputHint(device: name, channel: channel, uid: uid)
        }
    }

    /// A scene's output hints on this hardware: outputs that play on no interface here (a
    /// placeholder, or beyond MasterChain's channels) are put on the interface the scene names –
    /// by its ID, else its name – when it is connected and has the channels. Outputs already on
    /// an interface stay (this Mac's choice). Returns a note on the outputs it couldn't place.
    @discardableResult
    package func applyOutputHints(_ hints: [MasterChainScene.OutputHint]) -> String? {
        var combination = InterfaceCombination.current ?? InterfaceCombination()
        var channels = combination.channels(inputs: false)
        var changed = false
        var missing: [String] = []
        for (pair, hint) in hints.enumerated() where !hint.device.isEmpty {
            let index = pair * 2
            let current = index < channels.count ? channels[index].device : nil
            if let current, !InterfaceCombination.isPlaceholder(current) {
                continue
            }
            guard let device = audioState.devices.first(where: { $0.uid == hint.uid && !InterfaceCombination.isCombined($0.uid) })
                ?? audioState.devices.first(where: { $0.name == hint.device && !InterfaceCombination.isCombined($0.uid) }),
                hint.channel + 1 < device.outputChannels,
                // each interface channel on one of MasterChain's outputs only
                !channels.contains(where: { $0.device == device.uid && ($0.index == hint.channel || $0.index == hint.channel + 1) })
            else {
                missing.append("\(pairLabel(pair)) → \(hint.device) \(hint.channel + 1)/\(hint.channel + 2)")
                continue
            }
            while channels.count < index + 2 {
                channels.append(InterfaceCombination.Channel(device: nil, index: nil))
            }
            channels[index] = InterfaceCombination.Channel(device: device.uid, index: hint.channel, name: channels[index].name)
            channels[index + 1] = InterfaceCombination.Channel(device: device.uid, index: hint.channel + 1, name: channels[index + 1].name)
            if !combination.members.contains(where: { $0.uid == device.uid }) {
                combination.members.append(.init(uid: device.uid, name: device.name,
                                                 outputNames: device.channelNames, inputNames: device.inputNames))
            }
            changed = true
        }
        if changed {
            combination.setChannels(channels, inputs: false)
            setInterfaceCombination(combination)
        }
        guard !missing.isEmpty else { return nil }
        return String(localized: "Outputs of the scene without their interface here: \(missing.joined(separator: ", ")). Put them on an interface in Settings → Audio.")
    }
}
