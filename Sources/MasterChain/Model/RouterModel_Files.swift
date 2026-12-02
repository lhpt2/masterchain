import AppKit
import Carbon.HIToolbox
@preconcurrency import AudioToolbox
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import Observation
import MasterChainCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {

    // MARK: Saved chains (like REAPER's FX chains)

    // MARK: MasterChain scenes (everything in one preset)

    /// ~/Library/Application Support/MasterChain/scenes (earlier "Scenes" or "States" folders
    /// are renamed on first use).
    var scenesFolder: URL {
        AppFolders.folder("scenes", former: ["Scenes", "States"])
    }

    /// Name of the state last loaded or saved on the selected interface (shown in the menu).
    var currentScene: String? {
        _ = viewState.fileRevision
        return storedForInterface(Keys.currentStates)
    }

    func setCurrentScene(_ name: String?) {
        storeForInterface(name, Keys.currentStates, whenAbsent: true)
        storeForInterface(name == nil ? nil : sceneFingerprint(), Keys.sceneFingerprints, whenAbsent: true)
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

    /// MasterChain's settings now (the settings window's).
    func currentSettings() -> MasterChainScene.Settings {
        var settings = MasterChainScene.Settings()
        settings.volumeKeys = volumeKeysEnabled
        settings.distinctColors = audioState.distinctColors
        settings.showsAllOutputs = defaults.bool(forKey: Keys.routingShowsAllOutputs)
        settings.unlinkStereoPairs = defaults.bool(forKey: Keys.routingMatrixSinglePoints)
        settings.mixerFaderShare = mixerState.mixerFaderShare
        settings.mixerShowsIdleDevices = defaults.bool(forKey: Keys.mixerShowsIdleDevices)
        settings.hideNonAudioJSFX = effectState.hideNonAudioJSFX
        settings.hideGraphicsOnlyJSFX = effectState.hideGraphicsOnlyJSFX
        settings.hideAppleAudioUnits = defaults.bool(forKey: Keys.hideAppleAudioUnits)
        settings.effectsWindowCurveHeight = defaults.object(forKey: Keys.effectsWindowCurveHeight) as? Double
        settings.jsfxFolders = jsfxFolders
        settings.saveWindowsWithChains = effectState.saveWindowsWithChains
        settings.restoreWindowsWithChains = effectState.restoreWindowsWithChains
        settings.rackWindowsWithChains = effectState.rackWindowsWithChains
        settings.chainsInReaper = effectState.chainsInReaper
        settings.presetsInReaper = effectState.presetsInReaper
        settings.sceneIncludesWindows = viewState.sceneIncludesWindows
        settings.sceneIncludesDisplay = viewState.sceneIncludesDisplay
        settings.language = AppLanguage.current == .system ? "" : AppLanguage.current.rawValue
        return settings
    }

    /// Takes the settings from a scene file: its settings, display settings and colors – nothing
    /// of its routing, volumes, chains or mixes.
    func applySettings(from scene: MasterChainScene) {
        if let display = scene.display {
            viewState.glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            viewState.reduceGraphics = display.reduceGraphics
            effectState.showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) { viewState.menuEffectsMode = mode }
        }
        audioState.colorCodePairs = scene.colorCoding
        audioState.pairColors = scene.pairColors
        guard let settings = scene.settings else { return }
        if let value = settings.volumeKeys { volumeKeysEnabled = value }
        if let value = settings.distinctColors { audioState.distinctColors = value }
        if let value = settings.showsAllOutputs { defaults.set(value, forKey: Keys.routingShowsAllOutputs) }
        if let value = settings.unlinkStereoPairs { defaults.set(value, forKey: Keys.routingMatrixSinglePoints) }
        if let value = settings.mixerFaderShare { mixerState.mixerFaderShare = value }
        if let value = settings.mixerShowsIdleDevices { defaults.set(value, forKey: Keys.mixerShowsIdleDevices) }
        if let value = settings.hideNonAudioJSFX { effectState.hideNonAudioJSFX = value }
        if let value = settings.hideGraphicsOnlyJSFX { effectState.hideGraphicsOnlyJSFX = value }
        if let value = settings.hideAppleAudioUnits { defaults.set(value, forKey: Keys.hideAppleAudioUnits) }
        if let value = settings.effectsWindowCurveHeight { defaults.set(value, forKey: Keys.effectsWindowCurveHeight) }
        if let value = settings.jsfxFolders, value != jsfxFolders { jsfxFolders = value }
        if let value = settings.saveWindowsWithChains { effectState.saveWindowsWithChains = value }
        if let value = settings.restoreWindowsWithChains { effectState.restoreWindowsWithChains = value }
        if let value = settings.rackWindowsWithChains { effectState.rackWindowsWithChains = value }
        if let value = settings.chainsInReaper { effectState.chainsInReaper = value }
        if let value = settings.presetsInReaper { effectState.presetsInReaper = value }
        if let value = settings.sceneIncludesWindows { viewState.sceneIncludesWindows = value }
        if let value = settings.sceneIncludesDisplay { viewState.sceneIncludesDisplay = value }
        if let value = settings.language { (AppLanguage(rawValue: value) ?? .system).choose() }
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
                                     display: MasterChainScene.Display(glassWindows: viewState.glassWindows, minimalTitleBars: minimalTitleBars,
                                                                       reduceGraphics: viewState.reduceGraphics,
                                                                       showGainStaging: effectState.showGainStaging, menuEffectsMode: viewState.menuEffectsMode.rawValue))
        scene.settings = currentSettings()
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
        panel.allowedContentTypes = [UTType(filenameExtension: MasterChainScene.fileExtension)].compactMap { $0 }
        panel.directoryURL = scenesFolder
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            applySettings(from: try MasterChainScene.readable(Data(contentsOf: url)))
        } catch {
            audioState.errorMessage = String(localized: "The settings could not be imported: \(error.localizedDescription)")
        }
    }

    /// Asks for a name and saves the whole setup of the selected interface.
    func saveScene() {
        guard let device = selectedDevice else { return }
        // What to save: as chosen last time (at first: all, the windows and display as set).
        let last = (defaults.stringArray(forKey: Keys.sceneSaveParts)).map { Set($0.compactMap(ScenePart.init(rawValue:))) }
            ?? Set(ScenePart.allCases.filter { ($0 != .windows || viewState.sceneIncludesWindows) && ($0 != .display || viewState.sceneIncludesDisplay) })
        guard let choice = Self.askForSceneParts(title: String(localized: "Save MasterChain scene"),
                                                 message: String(localized: "Saves the setup of “\(device.name)” – the parts chosen below."),
                                                 name: currentScene ?? "", parts: ScenePart.allCases, selected: last,
                                                 button: String(localized: "Save")),
              let name = choice.name else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: Keys.sceneSaveParts)
        let url = scenesFolder.appendingPathComponent(MasterChainScene.fileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A scene named “\(name)” already exists. Replace it?")) { return }
        captureAudioUnitStates()
        captureJSFXStates()
        var state = sceneSnapshot(name: name, deviceName: device.name, withWindows: choice.parts.contains(.windows))
        if !choice.parts.contains(.display) { state.display = nil }
        if !choice.parts.contains(.mixer) { state.mixer = nil }
        if !choice.parts.contains(.capture) { state.capture = nil }
        if choice.parts.contains(.channelNames) { state.channelNames = ChannelNaming.exported }
        if choice.parts.contains(.overview) { state.overview = currentOverviewData() }
        // where its outputs play, so other hardware finds them
        if choice.parts.contains(.outputs) { state.outputs = outputHints() }
        // the mixer's layout with the windows
        if choice.parts.contains(.windows) { state.state = SettingsFile.stateValues(layoutOnly: true) }
        // every other setting: with all parts, the scene is MasterChain's whole state
        if choice.parts.contains(.settings) { state.allSettings = SettingsFile.sceneSettings() }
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
            volumes: (0..<pairCount).map { volume(for: $0) },
            chains: (0..<pairCount).map { pair in
                ChainPreset(name: pairLabel(pair), chain: chain(for: pair), profiles: eqProfiles,
                            window: { windows[$0]?.windowState })
            },
            chainBypassed: (0..<pairCount).map { isChainBypassed($0) },
            autoGain: (0..<pairCount).map { isAutoGainOn($0) },
            colorCoding: audioState.colorCodePairs, pairColors: audioState.pairColors,
            racks: withWindows ? openRackStates() : nil,
            display: viewState.sceneIncludesDisplay
                ? MasterChainScene.Display(glassWindows: viewState.glassWindows, minimalTitleBars: minimalTitleBars,
                                           reduceGraphics: viewState.reduceGraphics,
                                           showGainStaging: effectState.showGainStaging, menuEffectsMode: viewState.menuEffectsMode.rawValue)
                : nil,
            capture: MasterChainScene.Capture(uid: captureUID,
                                              name: captureUID.isEmpty ? "" : (audioState.devices.first { $0.uid == captureUID }?.name ?? "")),
            mixer: mixerSnapshot(windows: windows))
    }

    /// The input mixer for a scene: the mixes, the stereo mix, the chains their sources use.
    func mixerSnapshot(windows: [UUID: any EffectWindow]) -> MasterChainScene.Mixer {
        // The sources' chains and the mixes' own.
        let keys = Set(inputMixes.flatMap(\.sources).map(\.chainKey))
            .union(inputMixes.map { Self.mixChainKey($0.id) })
        let chains = sourceChains.filter { keys.contains($0.key) }.sorted { $0.key < $1.key }.map { chain in
            MasterChainScene.SourceChainPreset(
                key: chain.key,
                chain: ChainPreset(name: chain.key, chain: chain.effects, profiles: eqProfiles,
                                   window: { windows[$0]?.windowState }),
                bypassed: chain.bypassed, autoGain: chain.autoGain)
        }
        var mixer = MasterChainScene.Mixer(mixes: inputMixes, chains: chains,
                                           inputGains: sourceInputGains.filter { keys.contains($0.key) })
        mixer.newApplicationsTo = mixerState.newAppMixIDs
        mixer.dockedMix = mixerState.dockedMixID?.uuidString ?? ""
        mixer.invertedSources = invertedSources.filter { keys.contains($0) }.sorted()
        return mixer
    }

    /// Takes the input mixer of a scene: its mixes and stereo mix, its sources' chains (fresh
    /// slots; the chains it doesn't have stay for sources added later). Returns the new slots.
    func applyMixer(_ mixer: MasterChainScene.Mixer) -> [EffectSlot] {
        for source in mixSources { for slot in sourceChainEntry(source.chainKey).effects { forgetOpenWindow(slot.id) } }
        var chains = sourceChains
        var slots: [EffectSlot] = []
        for saved in mixer.chains {
            let result = saved.chain.instantiate()
            if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
            slots += result.slots
            chains.removeAll { $0.key == saved.key }
            chains.append(SourceChain(key: saved.key, effects: result.slots, bypassed: saved.bypassed, autoGain: saved.autoGain))
        }
        changeMixes {
            sourceChains = chains
            inputMixes = Array(mixer.mixes.prefix(InputMix.maxMixes))
        }
        // The scene's sources' input gains (the others' stay).
        let keys = Set(mixer.chains.map(\.key)).union(mixer.mixes.flatMap(\.sources).map(\.chainKey))
        var all = sourceInputGains.filter { !keys.contains($0.key) }
        for (key, db) in mixer.inputGains where abs(db) >= 0.05 { all[key] = db }
        sourceInputGains = all
        // Where new applications go, the docked mix, the sources' polarity (the others' stay).
        let mixIDs = Set(inputMixes.map(\.id))
        if let ids = mixer.newApplicationsTo { mixerState.newAppMixIDs = ids.filter { mixIDs.contains($0) } }
        if let docked = mixer.dockedMix { mixerState.dockedMixID = UUID(uuidString: docked).flatMap { mixIDs.contains($0) ? $0 : nil } }
        if let inverted = mixer.invertedSources { invertedSources = invertedSources.subtracting(keys).union(inverted) }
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
                if case .audioUnit(let component, _) = slot.effect { slot.effect = .audioUnit(component, state: nil) }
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
              let saved: String = storedForInterface(Keys.sceneFingerprints) else { return false }
        return saved != sceneFingerprint()
    }

    /// A note when a scene or chain was made with a bigger version of MasterChain: effects this
    /// version doesn't run (they pass audio through) or doesn't know (left out). `nil` if none.
    func versionNotice(kind: String, slots: [EffectSlot], skipped: Int) -> String? {
        let audioUnits = Features.audioUnits ? 0 : slots.filter { $0.audioUnit != nil }.count
        let jsfx = Features.jsfx ? 0 : slots.filter { $0.jsfxPath != nil }.count
        let claps = Features.clap ? 0 : slots.filter { $0.clapID != nil }.count
        var parts: [String] = []
        if audioUnits > 0 { parts.append(String(localized: "\(audioUnits) Audio Unit(s)")) }
        if claps > 0 { parts.append(String(localized: "\(claps) CLAP effect(s)")) }
        if jsfx > 0 { parts.append(String(localized: "\(jsfx) JSFX plugin(s)")) }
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
    func loadScene(_ url: URL, parts chosen: Set<ScenePart>? = nil) {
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
            if !viewState.sceneIncludesDisplay { parts.remove(.display) }
            if !viewState.sceneIncludesWindows { parts.remove(.windows) }
        }
        // Its outputs on this hardware first (more channels may come of it).
        let outputNote = parts.contains(.outputs) ? state.outputs.flatMap { applyOutputHints($0) } : nil
        ensureRoutes()
        let count = pairCount
        if parts.contains(.outputs) {
            routes = (0..<channelCount).map { i in
                i < state.routes.count ? ChannelSource(rawValue: UInt8(clamping: state.routes[i])) ?? .off : .off
            }
            pairVolumes = (0..<count).map { $0 < state.volumes.count ? state.volumes[$0] : PairVolume() }
        }
        // Chains: the old effects' windows close, each EQ gets its own copy of the settings.
        var chains: [[EffectSlot]] = []
        if parts.contains(.chains) {
            for pair in 0..<count { for slot in chain(for: pair) { forgetOpenWindow(slot.id) } }
            for pair in 0..<count {
                guard pair < state.chains.count else { chains.append([]); continue }
                let preset = state.chains[pair]
                let result = preset.instantiate()
                if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
                chains.append(result.slots)
                // The pairs no longer show a saved chain's name.
                loadedChains[selectedUID]?[String(pair)] = nil
            }
            pairEffects = chains
            chainBypassed = (0..<count).map { $0 < state.chainBypassed.count && state.chainBypassed[$0] }
            chainAutoGain = (0..<count).map { $0 < state.autoGain.count && state.autoGain[$0] }
        }
        if parts.contains(.colors) {
            audioState.colorCodePairs = state.colorCoding
            audioState.pairColors = state.pairColors
        }
        if parts.contains(.capture), let capture = state.capture { captureUID = capture.uid }
        let mixerSlots = parts.contains(.mixer) ? (state.mixer.map(applyMixer) ?? []) : []
        // After the scene's mixes: its inputs played on channels go through mixes.
        if parts.contains(.display), let display = state.display {
            viewState.glassWindows = display.glassWindows
            minimalTitleBars = display.minimalTitleBars
            viewState.reduceGraphics = display.reduceGraphics
            effectState.showGainStaging = display.showGainStaging
            if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) { viewState.menuEffectsMode = mode }
        }
        if parts.contains(.overview), let data = state.overview { loadOverviewData(data) }
        if parts.contains(.channelNames), let names = state.channelNames {
            ChannelNaming.imported(names)
            refreshDevices()
        }
        if parts.contains(.windows), let notes = state.state { SettingsFile.apply(state: notes) }
        if parts.contains(.windows) {
            // The effects' windows where they were (Audio Units only once they're loaded).
            for (pair, preset) in state.chains.prefix(chains.count).enumerated() {
                for (saved, slot) in zip(preset.slots, chains[pair]) {
                    if let window = saved.window, canOpenWindow(slot.id) { restorePluginWindow(slot.id, window) }
                }
            }
            // Exactly the scene's rack windows.
            if let racks = state.racks {
                closeRacks(except: Set(racks.keys))
                for (key, rack) in racks { restoreRack(key: key, rack) }
            }
        }
        if chosen == nil { setCurrentScene(url.deletingPathExtension().lastPathComponent) }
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
        if let notice = versionNotice(kind: String(localized: "scene"), slots: chains.flatMap { $0 } + mixerSlots,
                                      skipped: (parts.contains(.chains) ? state.chains.reduce(0) { $0 + $1.skippedSlots } : 0)
                                          + (parts.contains(.mixer) ? (state.mixer?.chains.reduce(0) { $0 + $1.chain.skippedSlots } ?? 0) : 0)) {
            audioState.errorMessage = notice
        }
        if let outputNote { audioState.errorMessage = [audioState.errorMessage, outputNote].compactMap { $0 }.joined(separator: " ") }
    }

    /// Asks which of a scene's parts to load, then loads them.
    func loadSceneParts(_ url: URL) {
        guard let state = try? MasterChainScene.readable(Data(contentsOf: url)), state.settingsOnly != true else {
            loadScene(url)
            return
        }
        let available = ScenePart.allCases.filter { state.savedParts.contains($0) }
        let last = (defaults.stringArray(forKey: Keys.sceneLoadParts)).map { Set($0.compactMap(ScenePart.init(rawValue:))) } ?? Set(available)
        guard let choice = Self.askForSceneParts(title: String(localized: "Load parts of “\(state.name)”"),
                                                 message: String(localized: "Only the parts chosen below change; the rest stays as it is."),
                                                 name: nil, parts: available, selected: last,
                                                 button: String(localized: "Load")) else { return }
        defaults.set(choice.parts.map(\.rawValue).sorted(), forKey: Keys.sceneLoadParts)
        loadScene(url, parts: choice.parts)
    }

    /// A scene part's name in the dialogs.
    static func title(of part: ScenePart) -> String {
        switch part {
        case .outputs: return String(localized: "Output routing and volumes")
        case .chains: return String(localized: "Output effect chains (with bypass and auto gain)")
        case .mixer: return String(localized: "Input mixer (mixes, the sources' chains and input gains)")
        case .capture: return String(localized: "Where new applications come from")
        case .colors: return String(localized: "Colors")
        case .display: return String(localized: "Display settings")
        case .windows: return String(localized: "Window positions (plugin and rack windows)")
        case .overview: return String(localized: "Overview (columns, rows and mixer)")
        case .channelNames: return String(localized: "Channel names")
        case .settings: return String(localized: "All other settings (rules, audio, remote control …)")
        }
    }

    /// Asks for a scene's parts (a checkbox each) and – with `name` – its name. Nil if cancelled
    /// or nothing chosen.
    static func askForSceneParts(title: String, message: String, name: String?, parts: [ScenePart],
                                         selected: Set<ScenePart>, button: String) -> (name: String?, parts: Set<ScenePart>)? {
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
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: NSSize(width: max(300, stack.fittingSize.width), height: stack.fittingSize.height))
        alert.accessoryView = stack
        if let field { alert.window.initialFirstResponder = field }
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let chosen = Set(boxes.filter { $0.1.state == .on }.map(\.0))
        guard !chosen.isEmpty else { return nil }
        if let field {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : (name, chosen)
        }
        return (nil, chosen)
    }

    /// File name of the state the selected interface loads at launch, or `nil` for the last
    /// state (then the pairs' launch chains apply).
    var startupScene: String? {
        _ = viewState.fileRevision
        return storedForInterface(Keys.startupStates)
    }

    func setStartupScene(_ fileName: String?) {
        storeForInterface(fileName, Keys.startupStates, whenAbsent: true)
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

    /// MasterChain's own chains folder, named as REAPER's:
    /// ~/Library/Application Support/MasterChain/FXChains
    var ownChainsFolder: URL {
        AppFolders.folder("FXChains")
    }

    /// REAPER's FX chains folder, if REAPER is installed.
    var reaperChainsFolder: URL? { Reaper.folder("FXChains") }

    /// Where chains are saved (Settings → Chains & presets): REAPER's FX chains folder, or
    /// MasterChain's own.
    var chainsFolder: URL {
        effectState.chainsInReaper ? reaperChainsFolder ?? ownChainsFolder : ownChainsFolder
    }

    /// Saved chains (REAPER FX chains) in both folders, alphabetically; a name once (the folder
    /// chains are saved in wins).
    func savedChains() -> [(name: String, url: URL)] {
        _ = viewState.fileRevision
        // in steps with their types: one chained expression took the type checker 150 ms
        var folders: [URL] = [chainsFolder]
        for folder in [ownChainsFolder, reaperChainsFolder] {
            if let folder, folder != chainsFolder { folders.append(folder) }
        }
        var seen = Set<String>()
        var chains: [(name: String, url: URL)] = []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == Reaper.chainExtension && seen.insert(url.lastPathComponent.lowercased()).inserted {
                chains.append((name: url.deletingPathExtension().lastPathComponent, url: url))
            }
        }
        chains.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return chains
    }

    /// A saved chain by its file name (as launch settings and rules name it), in either folder.
    func chainFile(named fileName: String) -> URL? {
        savedChains().first { $0.url.lastPathComponent == fileName }?.url
    }

    /// Reads a chain file (a REAPER FX chain), with how many effects were left out.
    func readChainFile(_ url: URL) throws -> (preset: ChainPreset, skipped: Int) {
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        guard let imported = Reaper.chain(fromRfx: String(decoding: data, as: UTF8.self), name: name) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (fromReaper(imported.chain), imported.skipped)
    }

    /// Asks for a name and saves the pair's chain as a file.
    func saveChain(of pair: Int) {
        guard !chain(for: pair).isEmpty else { return }
        captureAudioUnitStates()
        captureJSFXStates()
        guard let name = Self.askForName(title: String(localized: "Save effect chain"),
                                         message: String(localized: "Saves the chain of \(pairLabel(pair)) so you can load it on any pair later."),
                                         defaultName: chainSummary(for: pair)) else { return }
        let url = chainsFolder.appendingPathComponent(Reaper.chainFileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A chain named “\(name)” already exists. Replace it?")) { return }
        do {
            try FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
            let windows = effectState.saveWindowsWithChains ? viewState.jsfxGraphicsWindows : [:]
            let withRack = effectState.rackWindowsWithChains
            let preset = ChainPreset(name: name, chain: chain(for: pair), profiles: eqProfiles,
                                     window: { windows[$0]?.windowState },
                                     rack: withRack ? openRackStates()[Self.rackKey(pair: pair)] : nil)
            // A REAPER FX chain that holds all of it (REAPER reads it as it is).
            guard let text = Reaper.rfx(for: reaperReady(preset)) else { throw CocoaError(.fileWriteUnknown) }
            try Data(text.utf8).write(to: url, options: .atomic)
            installReaperJSFX(for: [preset])
            viewState.fileRevision += 1
            rememberLoadedChain(name, for: pair)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// Loads a saved chain into a pair, replacing its chain or appending to it.
    /// `restoreWindows` overrides the "restore FX window positions" option (e.g. at launch).
    func loadChain(_ url: URL, into pair: Int, append: Bool, restoreWindows: Bool? = nil, restoreRack: Bool = true) {
        do {
            let (preset, skipped) = try readChainFile(url)
            let result = preset.instantiate()
            if !result.newProfiles.isEmpty { eqProfiles += result.newProfiles }
            updateChain(for: pair) { chain in
                chain = append ? chain + result.slots : result.slots
            }
            // Replacing names the pair's chain; appending leaves it (now shown as modified).
            if !append { rememberLoadedChain(preset.name, for: pair) }
            if let notice = versionNotice(kind: String(localized: "chain"), slots: result.slots, skipped: skipped) {
                audioState.errorMessage = notice
            }
            if restoreWindows ?? effectState.restoreWindowsWithChains {
                // Same order as in the file; slots that didn't fit into the chain are skipped.
                for (saved, slot) in zip(preset.slots, result.slots) {
                    guard let window = saved.window, locateSlot(slot.id) != nil else { continue }
                    restorePluginWindow(slot.id, window)
                }
            }
            if effectState.rackWindowsWithChains, !append, restoreRack, let rack = preset.rack { self.restoreRack(pair: pair, rack) }
        } catch {
            audioState.errorMessage = String(localized: "The chain could not be loaded: \(error.localizedDescription)")
        }
    }

    // MARK: Chain at launch

    /// File name of the saved chain a pair loads at launch (on the selected device), or `nil`
    /// to restore the last state.
    func startupChain(for pair: Int) -> String? {
        effectState.startupChains[selectedUID]?[String(pair)]
    }

    func setStartupChain(_ fileName: String?, for pair: Int) {
        var forDevice = effectState.startupChains[selectedUID] ?? [:]
        forDevice[String(pair)] = fileName
        effectState.startupChains[selectedUID] = forDevice
    }

    /// Display name of a pair's launch setting, for menus.
    func startupChainName(for pair: Int) -> String? {
        startupChain(for: pair).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    func applyStartupChains() {
        for pair in 0..<pairCount {
            guard let fileName = startupChain(for: pair) else { continue }
            guard let url = chainFile(named: fileName) else {
                audioState.errorMessage = String(localized: "The chain “\(URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent)” for \(pairLabel(pair)) was not found; the last state was kept.")
                continue
            }
            // The replaced effects' windows don't reopen.
            for slot in chain(for: pair) { forgetOpenWindow(slot.id) }
            // A rack that was open at quit reopens where it was, not where the file says.
            let rackWasOpen = (defaults.stringArray(forKey: Keys.rackOpen) ?? []).contains(Self.rackKey(pair: pair))
            loadChain(url, into: pair, append: false, restoreWindows: true, restoreRack: !rackWasOpen)
        }
    }

    // MARK: Open FX windows across launches

    /// Remembers an open plugin window (position, size, placement, gain staging), so it reopens
    /// at the next launch.
    func rememberOpenWindow(_ slotID: UUID) {
        guard let state = viewState.jsfxGraphicsWindows[slotID]?.windowState else { return }
        viewState.openWindowStates[slotID] = state
        saveOpenWindowStates()
    }

    func forgetOpenWindow(_ slotID: UUID) {
        guard viewState.openWindowStates.removeValue(forKey: slotID) != nil else { return }
        saveOpenWindowStates()
    }

    func saveOpenWindowStates() {
        let raw = Dictionary(uniqueKeysWithValues: viewState.openWindowStates.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: Keys.openPluginWindows) }
    }

    static func loadOpenWindowStates(_ defaults: UserDefaults) -> [UUID: ChainPreset.WindowState] {
        guard let data = defaults.data(forKey: Keys.openPluginWindows),
              let raw = try? JSONDecoder().decode([String: ChainPreset.WindowState].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    /// Reopens the plugin windows that were open when the app quit (for the selected device's chains).
    func reopenPluginWindows() {
        for (slotID, state) in viewState.openWindowStates {
            guard let found = locateSlot(slotID) else { continue }
            if canOpenWindow(slotID) {
                restorePluginWindow(slotID, state)
            } else if found.slot.audioUnit != nil {
                // Audio Units load in the background: their window opens once the unit runs.
                effectState.pendingAUWindows[slotID] = state
            }
        }
    }

    /// Opens the waiting Audio Unit windows whose units run now (after new chains are built).
    func openPendingAUWindows() {
        #if AUDIO_UNITS
        guard !effectState.pendingAUWindows.isEmpty else { return }
        for (slotID, state) in effectState.pendingAUWindows {
            if locateSlot(slotID) == nil || effectState.failedAUs[slotID] != nil {
                effectState.pendingAUWindows[slotID] = nil
            } else if isRunningAudioUnit(slotID) {
                effectState.pendingAUWindows[slotID] = nil
                restorePluginWindow(slotID, state)
            }
        }
        #endif
    }

    /// Opens a plugin's window at a saved position, with its saved placement and gain staging.
    func restorePluginWindow(_ slotID: UUID, _ state: ChainPreset.WindowState) {
        if let placement = RackPlacement(rawValue: state.placement) { pluginWindowPlacements[slotID] = placement }
        if state.showsGainStaging { viewState.pluginWindowGainStaging.insert(slotID) } else { viewState.pluginWindowGainStaging.remove(slotID) }
        openJSFXGraphics(slotID)
        viewState.jsfxGraphicsWindows[slotID]?.restoreFrame(NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
    }

    func deleteChain(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        guard Self.confirm(String(localized: "Delete the chain “\(name)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func revealChainsFolder() {
        try? FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(chainsFolder)
    }
}
