import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Scenes: saving and loading the whole setup (or parts), settings as a scene, the scene loaded at
/// launch.
extension RouterModel {
    // MARK: MasterChain scenes (everything in one preset)

    /// ~/Library/Application Support/MasterChain/scenes (earlier "Scenes" or "States" folders
    /// are renamed on first use).
    var scenesFolder: URL {
        AppFolders.folder("scenes", former: ["Scenes", "States"])
    }

    /// Name of the state last loaded or saved (shown in the menu).
    var currentScene: String? {
        _ = viewState.fileRevision
        return stored(Keys.currentStates)
    }

    func setCurrentScene(_ name: String?) {
        store(name, Keys.currentStates, whenAbsent: true)
        store(name == nil ? nil : sceneFingerprint(), Keys.sceneFingerprints, whenAbsent: true)
        viewState.fileRevision += 1
    }

    /// Whether a scene file holds only settings (see `exportSettings`).
    func isSettingsScene(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        // Written with sorted keys and pretty-printed; cheaper than decoding the whole scene.
        return String(decoding: data, as: UTF8.self).contains("\"settingsOnly\" : true")
    }

    func savedScenes() -> [(name: String, url: URL)] {
        _ = viewState.fileRevision
        let files = (try? FileManager.default.contentsOfDirectory(at: scenesFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == MasterChainScene.fileExtension }
            .map { (name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Settings as a scene

    /// Takes the settings from a scene file: all its settings (`allSettings`), display settings
    /// and colors – nothing of its routing, volumes, chains or mixes.
    /// What a scene keeps of the display: the window looks and the menu's effects view.
    func sceneDisplay() -> MasterChainScene.Display {
        var display = MasterChainScene.Display(glassWindows: viewState.glassWindows, minimalTitleBars: minimalTitleBars,
                                               reduceGraphics: viewState.reduceGraphics,
                                               showGainStaging: effectState.showGainStaging, menuEffectsMode: viewState.menuEffectsMode.rawValue)
        display.menuSelectedEffects = viewState.menuSelectedSlots
        display.menuHiddenOutputs = defaults.string(forKey: Keys.menuHiddenEffectPairs) ?? ""
        display.menuEffectsModes = viewState.menuEffectsModes
        return display
    }

    func applySettings(from scene: MasterChainScene) {
        if let display = scene.display {
            viewState.glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            viewState.reduceGraphics = display.reduceGraphics
            effectState.showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) {
                viewState.menuEffectsMode = mode
            }
            if let selected = display.menuSelectedEffects {
                viewState.menuSelectedSlots = selected
            }
            viewState.menuEffectsModes = display.menuEffectsModes ?? [:]
            if let hidden = display.menuHiddenOutputs {
                defaults.set(hidden, forKey: Keys.menuHiddenEffectPairs)
            }
        }
        audioState.colorCodePairs = scene.colorCoding
        audioState.pairColors = scene.pairColors
        if let settings = scene.allSettings {
            SettingsFile.apply(sceneSettings: settings)
        }
    }

    /// Saves MasterChain's settings as a settings scene (in the scenes folder, or where you
    /// choose): only the settings, display settings and colors – no routing, volumes, chains or
    /// mixes. Loading it (Scene menu, or "Import settings") changes only the settings.
    func exportSettings() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export settings")
        panel.message = String(localized: "Only MasterChain's settings go into this scene file – no routing, volumes, chains or mixes.")
        panel.nameFieldStringValue = MasterChainScene.fileName(for: String(localized: "MasterChain settings"))
        try? FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
        panel.directoryURL = scenesFolder
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var scene = MasterChainScene(name: url.deletingPathExtension().lastPathComponent, deviceName: "",
                                     routes: [], volumes: [], chains: [], chainBypassed: [], autoGain: [],
                                     colorCoding: audioState.colorCodePairs, pairColors: audioState.pairColors,
                                     display: sceneDisplay())
        scene.allSettings = SettingsFile.sceneSettings()
        scene.channelNames = ChannelNaming.exported
        scene.settingsOnly = true
        do {
            try scene.readableFileData(updating: try? String(contentsOf: url, encoding: .utf8)).write(to: url, options: .atomic)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// Takes only the settings from a scene file (a settings scene, or any scene: its display
    /// settings and colors); the routing, volumes, chains and mixes stay as they are.
    func importSettings() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import settings")
        panel.message = String(localized: "Only the settings are taken from the scene file – your routing, volumes, chains and mixes stay as they are.")
        panel.allowedContentTypes = [UTType(filenameExtension: MasterChainScene.fileExtension)].compactMap(\.self)
        panel.directoryURL = scenesFolder
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try applySettings(from: MasterChainScene.readable(Data(contentsOf: url)))
        } catch {
            audioState.errorMessage = String(localized: "The settings could not be imported: \(error.localizedDescription)")
        }
    }

    /// Asks for a name and saves the whole setup of the selected interface.
    func saveScene() {
        guard let device = selectedDevice else { return }
        // What to save: as chosen last time (at first: all, the windows and display as set).
        let last = (defaults.stringArray(forKey: Keys.sceneSaveParts)).map { Set($0.compactMap(ScenePart.init(rawValue:))) }
            ?? Set(ScenePart.allCases.filter {
                ($0 != .windows || viewState.sceneIncludesWindows) && ($0 != .display || viewState.sceneIncludesDisplay) && $0 != .launch
            })
        guard let choice = Self.askForSceneParts(title: String(localized: "Save MasterChain scene"),
                                                 message: String(localized: "Saves the setup of “\(device.name)” – the parts chosen below."),
                                                 name: currentScene ?? "", parts: ScenePart.allCases, selected: last,
                                                 button: String(localized: "Save")),
            let name = choice.name else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: Keys.sceneSaveParts)
        let url = scenesFolder.appendingPathComponent(MasterChainScene.fileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A scene named “\(name)” already exists. Replace it?"))
        {
            return
        }
        captureAudioUnitStates()
        captureJSFXStates()
        var state = sceneSnapshot(name: name, deviceName: device.name, withWindows: choice.parts.contains(.windows))
        if !choice.parts.contains(.display) {
            state.display = nil
        }
        if !choice.parts.contains(.mixer) {
            state.mixer = nil
        }
        if !choice.parts.contains(.capture) {
            state.capture = nil
        }
        if choice.parts.contains(.channelNames) {
            state.channelNames = ChannelNaming.exported
        }
        if choice.parts.contains(.overview) {
            state.overview = currentOverviewData()
        }
        // what MasterChain starts with (optional)
        if choice.parts.contains(.launch) {
            state.launch = MasterChainScene.Launch(scene: startupScene, chains: effectState.startupChains)
        }
        // where its outputs play, so other hardware finds them
        if choice.parts.contains(.outputs) {
            state.outputs = outputHints()
        }
        // the mixer's layout with the windows
        if choice.parts.contains(.windows) {
            state.state = SettingsFile.stateValues(layoutOnly: true)
        }
        // every other setting: with all parts, the scene is MasterChain's whole state
        if choice.parts.contains(.settings) {
            state.allSettings = SettingsFile.sceneSettings()
        }
        state.parts = ScenePart.allCases.filter { choice.parts.contains($0) }.map(\.rawValue)
        do {
            try FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
            try state.readableFileData(updating: try? String(contentsOf: url, encoding: .utf8)).write(to: url, options: .atomic)
            setCurrentScene(name)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// The current setup as a scene.
    func sceneSnapshot(name: String, deviceName: String, withWindows: Bool) -> MasterChainScene {
        let windows = withWindows ? viewState.jsfxGraphicsWindows : [:]
        return MasterChainScene(
            name: name, deviceName: deviceName,
            routes: routes.map { Int($0.rawValue) },
            volumes: (0 ..< pairCount).map { volume(for: $0) },
            chains: (0 ..< pairCount).map { pair in
                ChainPreset(name: pairLabel(pair), chain: chain(for: pair), profiles: eqProfiles,
                            window: { windows[$0]?.windowState })
            },
            chainBypassed: (0 ..< pairCount).map { isChainBypassed($0) },
            autoGain: (0 ..< pairCount).map { isAutoGainOn($0) },
            colorCoding: audioState.colorCodePairs, pairColors: audioState.pairColors,
            racks: withWindows ? openRackStates() : nil,
            display: viewState.sceneIncludesDisplay
                ? sceneDisplay()
                : nil,
            capture: MasterChainScene.Capture(uid: captureUID,
                                              name: captureUID.isEmpty ? "" : (audioState.devices.first { $0.uid == captureUID }?.name ?? "")),
            mixer: mixerSnapshot(windows: windows),
        )
    }

    /// The input mixer for a scene: the mixes, the stereo mix, the chains their sources use.
    func mixerSnapshot(windows: [UUID: any EffectWindow]) -> MasterChainScene.Mixer {
        // The sources' chains and the mixes' own.
        let keys = Set(inputMixes.flatMap(\.sources).map(\.chainKey))
            .union(inputMixes.map { Self.mixChainKey($0.id) })
            .union(inputMixes.map { Self.mixPostChainKey($0.id) })
            .union(postChainIndices.compactMap { chainKey(ofChain: $0) })
        let chains = sourceChains.filter { keys.contains($0.key) }.sorted { $0.key < $1.key }.map { chain in
            MasterChainScene.SourceChainPreset(
                key: chain.key,
                chain: ChainPreset(name: chain.key, chain: chain.effects, profiles: eqProfiles,
                                   window: { windows[$0]?.windowState }),
                bypassed: chain.bypassed, autoGain: chain.autoGain,
            )
        }
        var mixer = MasterChainScene.Mixer(mixes: inputMixes, chains: chains,
                                           inputGains: sourceInputGains.filter { keys.contains($0.key) })
        mixer.newApplicationsTo = mixerState.newAppMixIDs
        mixer.dockedMix = mixerState.dockedMixID?.uuidString ?? ""
        mixer.invertedSources = invertedSources.filter { keys.contains($0) }.sorted()
        mixer.outputDefaultChains = newItemDefaults.table
        return mixer
    }

    /// Takes the input mixer of a scene: its mixes and stereo mix, its sources' chains (fresh
    /// slots; the chains it doesn't have stay for sources added later). Returns the new slots.
    func applyMixer(_ mixer: MasterChainScene.Mixer) -> [EffectSlot] {
        // Recall Safe mixes stay as they are, with the chains they use.
        let safeMixes = inputMixes.filter { isRecallSafe(mix: $0.id) }
        let safeKeys = Set(safeMixes.flatMap(\.sources).map(\.chainKey)).union(safeMixes.map { Self.mixChainKey($0.id) })
        for source in mixSources where !safeKeys.contains(source.chainKey) {
            for slot in sourceChainEntry(source.chainKey).effects {
                forgetOpenWindow(slot.id)
            }
        }
        var chains = sourceChains
        var slots: [EffectSlot] = []
        for saved in mixer.chains where !safeKeys.contains(saved.key) {
            let result = saved.chain.instantiate()
            if !result.newProfiles.isEmpty {
                eqProfiles += result.newProfiles
            }
            slots += result.slots
            chains.removeAll { $0.key == saved.key }
            chains.append(SourceChain(key: saved.key, effects: result.slots, bypassed: saved.bypassed, autoGain: saved.autoGain))
        }
        changeMixes {
            sourceChains = chains
            // The scene's mixes, the safe ones in their place (or added where the scene lacks them).
            var mixes = mixer.mixes.map { mix in safeMixes.first { $0.id == mix.id } ?? mix }
            for mix in safeMixes where !mixes.contains(where: { $0.id == mix.id }) {
                mixes.append(mix)
            }
            inputMixes = Array(mixes.prefix(InputMix.maxMixes))
        }
        // The scene's sources' input gains (the others' stay).
        let keys = Set(mixer.chains.map(\.key)).union(mixer.mixes.flatMap(\.sources).map(\.chainKey)).subtracting(safeKeys)
        var all = sourceInputGains.filter { !keys.contains($0.key) }
        for (key, db) in mixer.inputGains where abs(db) >= 0.05 {
            all[key] = db
        }
        sourceInputGains = all
        // Where new applications go, the docked mix, the sources' polarity (the others' stay).
        let mixIDs = Set(inputMixes.map(\.id))
        if let ids = mixer.newApplicationsTo {
            mixerState.newAppMixIDs = ids.filter { mixIDs.contains($0) }
        }
        if let docked = mixer.dockedMix {
            mixerState.dockedMixID = UUID(uuidString: docked).flatMap { mixIDs.contains($0) ? $0 : nil }
        }
        if let inverted = mixer.invertedSources {
            invertedSources = invertedSources.subtracting(keys).union(inverted)
        }
        // The default chains for new mixes and outputs (Rules).
        if let chains = mixer.outputDefaultChains {
            newItemDefaults = NewItemDefaults(table: chains)
            mixerState.outputDefaultChainsVersion += 1
        }
        return slots
    }

    /// A fingerprint of what a scene holds, to see whether the setup changed since the scene was
    /// loaded or saved. Without window positions (they move all the time).
    func sceneFingerprint() -> String {
        var scene = sceneSnapshot(name: "", deviceName: "", withWindows: false)
        // Without Audio Units' internal state: it is copied in now and then and may differ in
        // its bytes without a change.
        func withoutUnitStates(_ chain: ChainPreset) -> ChainPreset {
            var chain = chain
            chain.slots = chain.slots.map { slot in
                var slot = slot
                if case let .audioUnit(component, _) = slot.effect {
                    slot.effect = .audioUnit(component, state: nil)
                }
                return slot
            }
            return chain
        }
        scene.chains = scene.chains.map(withoutUnitStates)
        if var mixer = scene.mixer {
            mixer.chains = mixer.chains.map { var c = $0; c.chain = withoutUnitStates(c.chain); return c }
            scene.mixer = mixer
        }
        guard let data = try? scene.encoded() else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the setup changed since the current scene was loaded or saved (shown as ✱).
    var isCurrentSceneModified: Bool {
        guard currentScene != nil,
              let saved: String = stored(Keys.sceneFingerprints) else { return false }
        return saved != sceneFingerprint()
    }

    /// A note when a scene or chain was made with a bigger version of MasterChain: effects this
    /// version doesn't run (they pass audio through) or doesn't know (left out). `nil` if none.
    func versionNotice(kind: String, slots: [EffectSlot], skipped: Int) -> String? {
        let audioUnits = Features.audioUnits ? 0 : slots.filter { $0.audioUnit != nil }.count
        let jsfx = Features.jsfx ? 0 : slots.filter { $0.jsfxPath != nil }.count
        let claps = Features.clap ? 0 : slots.filter { $0.clapID != nil }.count
        var parts: [String] = []
        if audioUnits > 0 {
            parts.append(String(localized: "\(audioUnits) Audio Unit(s)"))
        }
        if claps > 0 {
            parts.append(String(localized: "\(claps) CLAP effect(s)"))
        }
        if jsfx > 0 {
            parts.append(String(localized: "\(jsfx) JSFX plugin(s)"))
        }
        var notes: [String] = []
        if !parts.isEmpty {
            notes.append(String(localized: "This \(kind) was made with a bigger version of MasterChain: \(parts.joined(separator: ", ")) aren't available here – audio passes through them unchanged."))
        }
        if skipped > 0 {
            notes.append(String(localized: "\(skipped) effect(s) of a kind this version doesn't know were left out."))
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Applies a saved scene to the selected interface (what it doesn't have is left out):
    /// all its parts, or only `parts` (then it doesn't become the current scene).
    /// `withoutRestart`: only what needs no audio set up anew (nor MasterChain started again):
    /// no other capture, no outputs put on other interfaces, none of the other settings.
    func loadScene(_ url: URL, parts chosen: Set<ScenePart>? = nil, withoutRestart: Bool = false) {
        let state: MasterChainScene
        do {
            state = try MasterChainScene.readable(Data(contentsOf: url))
        } catch {
            audioState.errorMessage = String(localized: "The scene could not be loaded: \(error.localizedDescription)")
            return
        }
        // A settings scene: only the settings (the setup stays as it is).
        if state.settingsOnly == true {
            applySettings(from: state)
            if let names = state.channelNames {
                ChannelNaming.imported(names)
                refreshDevices()
            }
            return
        }
        var parts = state.savedParts.intersection(chosen ?? Set(ScenePart.allCases))
        // All of it: the windows and display as set in the settings.
        if chosen == nil {
            if !viewState.sceneIncludesDisplay {
                parts.remove(.display)
            }
            if !viewState.sceneIncludesWindows {
                parts.remove(.windows)
            }
        }
        if withoutRestart {
            parts.remove(.settings)
            if let capture = state.capture, capture.uid != captureUID, audioState.isRunning {
                parts.remove(.capture)
            }
        }
        // Its outputs on this hardware first (more channels may come of it; not without a
        // restart: the combined interfaces would change).
        let outputNote = parts.contains(.outputs) && !withoutRestart ? state.outputs.flatMap { applyOutputHints($0) } : nil
        ensureRoutes()
        let count = pairCount
        if parts.contains(.outputs) {
            // Recall Safe outputs keep their routing and volume.
            let current = routes
            routes = (0 ..< channelCount).map { i in
                if isRecallSafe(pair: i / 2), i < current.count { return current[i] }
                return i < state.routes.count ? ChannelSource(rawValue: UInt8(clamping: state.routes[i])) ?? .off : .off
            }
            pairVolumes = (0 ..< count).map {
                isRecallSafe(pair: $0) ? volume(for: $0) : ($0 < state.volumes.count ? state.volumes[$0] : PairVolume())
            }
        }
        // Chains: the old effects' windows close, each EQ gets its own copy of the settings.
        var chains: [[EffectSlot]] = []
        if parts.contains(.chains) {
            for pair in 0 ..< count where !isRecallSafe(pair: pair) {
                for slot in chain(for: pair) {
                    forgetOpenWindow(slot.id)
                }
            }
            for pair in 0 ..< count {
                // Recall Safe: its chain stays (running as it is).
                if isRecallSafe(pair: pair) {
                    chains.append(chain(for: pair))
                    continue
                }
                guard pair < state.chains.count else { chains.append([]); continue }
                let preset = state.chains[pair]
                let result = preset.instantiate()
                if !result.newProfiles.isEmpty {
                    eqProfiles += result.newProfiles
                }
                chains.append(result.slots)
                // The pairs no longer show a saved chain's name.
                loadedChains[String(pair)] = nil
            }
            pairEffects = chains
            chainBypassed = (0 ..< count).map { isRecallSafe(pair: $0) ? isChainBypassed($0) : ($0 < state.chainBypassed.count && state.chainBypassed[$0]) }
            chainAutoGain = (0 ..< count).map { isRecallSafe(pair: $0) ? isAutoGainOn($0) : ($0 < state.autoGain.count && state.autoGain[$0]) }
        }
        if parts.contains(.colors) {
            audioState.colorCodePairs = state.colorCoding
            audioState.pairColors = state.pairColors
        }
        // The one part that sets audio up anew: another capture. Said, so a gap isn't a surprise.
        var restartNote: String?
        if parts.contains(.capture), let capture = state.capture {
            if capture.uid != captureUID, audioState.isRunning {
                restartNote = String(localized: "This scene captures from another device: audio was set up anew (a short gap).")
            }
            captureUID = capture.uid
        }
        let mixerSlots = parts.contains(.mixer) ? (state.mixer.map(applyMixer) ?? []) : []
        // After the scene's mixes: its inputs played on channels go through mixes.
        if parts.contains(.display), let display = state.display {
            viewState.glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            viewState.reduceGraphics = display.reduceGraphics
            effectState.showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) {
                viewState.menuEffectsMode = mode
            }
            if let selected = display.menuSelectedEffects {
                viewState.menuSelectedSlots = selected
            }
            viewState.menuEffectsModes = display.menuEffectsModes ?? [:]
            if let hidden = display.menuHiddenOutputs {
                defaults.set(hidden, forKey: Keys.menuHiddenEffectPairs)
            }
        }
        if parts.contains(.overview), let data = state.overview {
            loadOverviewData(data)
        }
        if parts.contains(.channelNames), let names = state.channelNames {
            ChannelNaming.imported(names)
            refreshDevices()
        }
        if parts.contains(.windows), let notes = state.state {
            SettingsFile.apply(state: notes)
        }
        // What it starts with, only when chosen (a scene loaded from the menu leaves the Mac's launch choice alone).
        if chosen != nil, parts.contains(.launch), let launch = state.launch {
            setStartupScene(launch.scene)
            effectState.startupChains = launch.chains
        }
        if parts.contains(.windows) {
            // The effects' windows where they were (Audio Units only once they're loaded).
            for (pair, preset) in state.chains.prefix(chains.count).enumerated() where !isRecallSafe(pair: pair) {
                for (saved, slot) in zip(preset.slots, chains[pair]) {
                    if let window = saved.window, canOpenWindow(slot.id) {
                        restorePluginWindow(slot.id, window)
                    }
                }
            }
            // Exactly the scene's rack windows.
            if let racks = state.racks {
                closeRacks(except: Set(racks.keys))
                for (key, rack) in racks {
                    restoreRack(key: key, rack)
                }
            }
        }
        if chosen == nil {
            setCurrentScene(url.deletingPathExtension().lastPathComponent)
        }
        // Every other setting: into the settings file. Much of it is read at launch, so
        // MasterChain offers to start again.
        if parts.contains(.settings), let settings = state.allSettings, SettingsFile.apply(sceneSettings: settings) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Restart MasterChain to take all settings of the scene?")
            alert.informativeText = String(localized: "The scene's routing, chains and mixes are in place; some of its other settings take effect when MasterChain starts again.")
            alert.addButton(withTitle: String(localized: "Restart"))
            alert.addButton(withTitle: String(localized: "Later"))
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn {
                saveMixesNow()
                relaunch()
            }
        }
        if let notice = versionNotice(kind: String(localized: "scene"), slots: chains.flatMap(\.self) + mixerSlots,
                                      skipped: (parts.contains(.chains) ? state.chains.reduce(0) { $0 + $1.skippedSlots } : 0)
                                          + (parts.contains(.mixer) ? (state.mixer?.chains.reduce(0) { $0 + $1.chain.skippedSlots } ?? 0) : 0))
        {
            audioState.errorMessage = notice
        }
        if let restartNote {
            audioState.errorMessage = [audioState.errorMessage, restartNote].compactMap(\.self).joined(separator: " ")
        }
        if let outputNote {
            audioState.errorMessage = [audioState.errorMessage, outputNote].compactMap(\.self).joined(separator: " ")
        }
    }

    /// Asks which of a scene's parts to load, then loads them.
    func loadSceneParts(_ url: URL) {
        guard let state = try? MasterChainScene.readable(Data(contentsOf: url)), state.settingsOnly != true else {
            loadScene(url)
            return
        }
        let available = ScenePart.allCases.filter { state.savedParts.contains($0) }
        let last = (defaults.stringArray(forKey: Keys.sceneLoadParts)).map { Set($0.compactMap(ScenePart.init(rawValue:))) } ?? Set(available).subtracting([.launch])
        guard let choice = Self.askForSceneParts(title: String(localized: "Load parts of “\(state.name)”"),
                                                 message: String(localized: "Only the parts chosen below change; the rest stays as it is."),
                                                 name: nil, parts: available, selected: last,
                                                 button: String(localized: "Load"),
                                                 noRestart: defaults.bool(forKey: Keys.sceneLoadWithoutRestart)) else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: Keys.sceneLoadParts)
        defaults.set(choice.noRestart, forKey: Keys.sceneLoadWithoutRestart)
        loadScene(url, parts: choice.parts, withoutRestart: choice.noRestart)
    }

    /// A scene part's name in the dialogs.
    static func title(of part: ScenePart) -> String {
        switch part {
        case .outputs: String(localized: "Output routing and volumes")
        case .chains: String(localized: "Output effect chains (with bypass and auto gain)")
        case .mixer: String(localized: "Input mixer (mixes, the sources' chains and input gains)")
        case .capture: String(localized: "Where new applications come from")
        case .colors: String(localized: "Colors")
        case .display: String(localized: "Display settings")
        case .windows: String(localized: "Window positions (plugin and rack windows)")
        case .overview: String(localized: "Overview (columns, rows and mixer)")
        case .channelNames: String(localized: "Channel names")
        case .settings: String(localized: "All other settings (rules, audio, remote control …)")
        case .launch: String(localized: "What MasterChain starts with (the scene and chains loaded at launch)")
        }
    }

    /// Asks for a scene's parts (a checkbox each) and – with `name` – its name. Nil if cancelled
    /// or nothing chosen.
    static func askForSceneParts(title: String, message: String, name: String?, parts: [ScenePart],
                                 selected: Set<ScenePart>, button: String,
                                 noRestart: Bool? = nil) -> (name: String?, parts: Set<ScenePart>, noRestart: Bool)?
    {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: String(localized: "Cancel"))
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        var field: NSTextField?
        if let name {
            let nameField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            nameField.stringValue = name
            nameField.translatesAutoresizingMaskIntoConstraints = false
            nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(nameField)
            field = nameField
        }
        let boxes = parts.map { part -> (ScenePart, NSButton) in
            let box = NSButton(checkboxWithTitle: Self.title(of: part), target: nil, action: nil)
            box.state = selected.contains(part) ? .on : .off
            stack.addArrangedSubview(box)
            return (part, box)
        }
        // Loading: leave out what would set audio up anew (a box of its own, below the parts).
        var restartBox: NSButton?
        if let noRestart {
            let box = NSButton(checkboxWithTitle: String(localized: "Only what needs no audio restart"), target: nil, action: nil)
            box.state = noRestart ? .on : .off
            box.toolTip = String(localized: "Leaves out another capture, outputs put on other interfaces and the other settings")
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            line.widthAnchor.constraint(equalToConstant: 300).isActive = true
            stack.addArrangedSubview(line)
            stack.addArrangedSubview(box)
            restartBox = box
        }
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: NSSize(width: max(300, stack.fittingSize.width), height: stack.fittingSize.height))
        alert.accessoryView = stack
        if let field {
            alert.window.initialFirstResponder = field
        }
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let chosen = Set(boxes.filter { $0.1.state == .on }.map(\.0))
        guard !chosen.isEmpty else { return nil }
        if let field {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, chosen, false)
        }
        return (nil, chosen, restartBox?.state == .on)
    }

    /// File name of the scene MasterChain loads at launch, or `nil` for the last
    /// state (then the pairs' launch chains apply).
    var startupScene: String? {
        _ = viewState.fileRevision
        return stored(Keys.startupStates)
    }

    func setStartupScene(_ fileName: String?) {
        store(fileName, Keys.startupStates, whenAbsent: true)
        viewState.fileRevision += 1
    }

    /// Loads the launch state, if one is set and found. Returns whether it did.
    func applyStartupScene() -> Bool {
        guard let fileName = startupScene else { return false }
        let url = scenesFolder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            audioState.errorMessage = String(localized: "The scene “\(URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent)” set for launch was not found; the last state was kept.")
            return false
        }
        loadScene(url)
        return true
    }

    func deleteScene(_ url: URL) {
        guard Self.confirm(String(localized: "Delete the scene “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        viewState.fileRevision += 1
    }

    func revealScenesFolder() {
        try? FileManager.default.createDirectory(at: scenesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(scenesFolder)
    }
}
