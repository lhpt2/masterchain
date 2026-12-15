#if CLAP
    import AppKit
    import Foundation
    import MasterChainCore
    import SwiftUI

    /// Your presets of a CLAP effect, as REAPER keeps them: in its preset file of the plugin
    /// (`presets/clap-<id>.ini`, see `PluginStatePresets`; the plugin's state), and exported as
    /// REAPER does – a `.clappreset` file holding the plugin's state as it is, or a preset
    /// library (`.rpl`). Still read: MasterChain's earlier presets, one CSON file per preset in
    /// ~/Library/Application Support/MasterChain/presets/clap/<plugin ID>/<name>.clappreset, readable
    /// like the chains in the scenes – the values by name (`params`, counting over the state when it
    /// is applied), the plugin's own state in `plugin-states` next to them.
    enum CLAPPresets {
        static let fileExtension = "clappreset"

        static func folder(forPlugin id: String) -> URL {
            let clean = id.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            return AppFolders.folder("presets").appendingPathComponent("clap", isDirectory: true)
                .appendingPathComponent(clean, isDirectory: true)
        }

        /// The preset files of a plugin, by name.
        static func userPresets(forPlugin id: String) -> [URL] {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder(forPlugin: id), includingPropertiesForKeys: nil)) ?? []
            return files.filter { $0.pathExtension == fileExtension }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
        }

        static func url(named name: String, forPlugin id: String) -> URL {
            folder(forPlugin: id).appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + "." + fileExtension)
        }

        /// Writes a preset: the effect's values and state. `selfContained`: the state inside the
        /// file (base64) instead of in `plugin-states` next to it – a file to pass on.
        static func save(name: String, pluginID: String, pluginName: String, params: [Int: Double], state: Data?, to url: URL,
                         selfContained: Bool = false) throws
        {
            var clap: [String: Any] = ["id": pluginID, "name": pluginName,
                                       "params": Dictionary(uniqueKeysWithValues: params.map { (String($0.key), $0.value) })]
            if let state, !state.isEmpty {
                clap["state"] = state.base64EncodedString()
            }
            let object: [String: Any] = ["name": name, "clap": clap]
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let readable = selfContained ? object : ReadableChains.forFile(object, base: folder)
            let json = try JSONSerialization.data(withJSONObject: readable, options: [.sortedKeys])
            let text = try CSON.text(json: String(decoding: json, as: UTF8.self))
            try Data(text.utf8).write(to: url, options: .atomic)
        }

        /// The plugin a preset file is for (its CLAP ID).
        static func pluginID(of url: URL) -> String? {
            guard let data = try? Data(contentsOf: url),
                  let object = CSON.object(from: String(decoding: data, as: UTF8.self)) as? [String: Any] else { return nil }
            return (object["clap"] as? [String: Any])?["id"] as? String
        }

        /// A preset's values and state (nil if the file isn't one).
        static func load(_ url: URL) -> (params: [Int: Double], state: Data?)? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            guard let object = CSON.object(from: String(decoding: data, as: UTF8.self)) as? [String: Any], object["clap"] != nil else {
                // as REAPER exports them: the plugin's state as it is
                return data.isEmpty ? nil : ([:], data)
            }
            guard let decoded = ReadableChains.fromFile(object, base: url.deletingLastPathComponent()) as? [String: Any],
                  let clap = decoded["clap"] as? [String: Any] else { return nil }
            var params: [Int: Double] = [:]
            for (key, value) in clap["params"] as? [String: Any] ?? [:] {
                if let id = Int(key), let number = value as? NSNumber {
                    params[id] = number.doubleValue
                }
            }
            let state = (clap["state"] as? String).flatMap { Data(base64Encoded: $0) }
            return (params, state)
        }

        /// Removes a preset, and its state file unless another preset of the plugin has the same state.
        static func delete(_ url: URL) throws {
            let folder = url.deletingLastPathComponent()
            let stateFile: URL? = {
                guard let data = try? Data(contentsOf: url),
                      let object = CSON.object(from: String(decoding: data, as: UTF8.self)) as? [String: Any],
                      let path = (object["clap"] as? [String: Any])?["state"] as? String else { return nil }
                return folder.appendingPathComponent(path)
            }()
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            guard let stateFile else { return }
            let stillUsed = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == fileExtension }
                .contains { (try? String(contentsOf: $0, encoding: .utf8))?.contains(stateFile.lastPathComponent) == true }
            if !stillUsed {
                try? FileManager.default.removeItem(at: stateFile)
            }
        }
    }

    /// Presets of a CLAP effect: your saved ones.
    struct CLAPPresetsMenu: View {
        @Environment(RouterModel.self) private var model
        let slotID: UUID
        var compact = false

        var body: some View {
            let shared = model.reaperCLAPPresets(slotID)
            let presets = model.clapPresets(slotID).filter { url in !shared.contains { $0.name == url.deletingPathExtension().lastPathComponent } }
            return Menu {
                if presets.isEmpty, shared.isEmpty {
                    Text("No presets yet")
                } else {
                    Section("Your presets") {
                        ForEach(shared, id: \.name) { preset in
                            Button(preset.name) { model.applyCLAPPreset(state: preset.state, named: preset.name, slot: slotID) }
                        }
                        ForEach(presets, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) { model.applyCLAPPreset(file: url, slot: slotID) }
                        }
                    }
                }
                Divider()
                Button("Save preset…") { model.saveCLAPPreset(slot: slotID) }
                Button("Import preset…") { model.importCLAPPreset(slot: slotID) }
                Button("Export preset…") { model.exportCLAPPreset(slot: slotID) }
                Button("Export preset library…") { model.exportCLAPLibrary(slot: slotID) }
                    .disabled(shared.isEmpty)
                if !presets.isEmpty || !shared.isEmpty {
                    Menu("Delete preset") {
                        ForEach(shared, id: \.name) { preset in
                            Button(preset.name) { model.deleteCLAPPreset(named: preset.name, slot: slotID) }
                        }
                        ForEach(presets, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) { model.deleteCLAPPreset(file: url) }
                        }
                    }
                }
                Divider()
                Button("Show presets folder") { model.revealCLAPPresets(slot: slotID) }
            } label: {
                if compact {
                    Image(systemName: "list.bullet.rectangle")
                } else {
                    Text("Presets")
                }
            }
            .fixedSize()
            .disabled(model.clapNode(slotID) == nil)
            .help("Presets")
        }
    }

    extension RouterModel {
        /// MasterChain's earlier preset files of the CLAP effect in a slot.
        func clapPresets(_ slotID: UUID) -> [URL] {
            _ = viewState.fileRevision
            guard let node = clapNode(slotID) else { return [] }
            return CLAPPresets.userPresets(forPlugin: node.pluginID)
        }

        /// Your presets of the effect in REAPER's preset file of the plugin (shared with REAPER).
        func reaperCLAPPresets(_ slotID: UUID) -> [Reaper.StatePreset] {
            _ = viewState.fileRevision
            guard let node = clapNode(slotID) else { return [] }
            return PluginStatePresets.presets(.clap, file: Reaper.presetFileName(clapID: node.pluginID))
        }

        /// Applies a preset file: its state loaded into the running effect, then its values (they
        /// count over the state, as in the scenes); the slot keeps both.
        func applyCLAPPreset(file url: URL, slot slotID: UUID) {
            guard let preset = CLAPPresets.load(url) else {
                audioState.errorMessage = String(localized: "The preset could not be loaded.")
                return
            }
            applyCLAPPreset(state: preset.state, params: preset.params, named: url.deletingPathExtension().lastPathComponent, slot: slotID)
        }

        func applyCLAPPreset(state: Data?, params: [Int: Double] = [:], named name: String, slot slotID: UUID) {
            effectState.lastPresetNames[slotID] = name
            guard let node = clapNode(slotID) else { return }
            if let state, !node.loadState(state), params.isEmpty {
                audioState.errorMessage = String(localized: "“\(node.name)” didn't take the preset's state.")
                return
            }
            for (id, value) in params {
                node.set(UInt32(clamping: id), value)
            }
            captureAudioUnitStates() // the CLAP effects' values and states into their slots
        }

        /// Asks for a name and saves the effect's current state as a preset in REAPER's preset
        /// file of the plugin (REAPER lists it too).
        func saveCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID), let state = node.stateData,
                  let name = Self.askForName(title: String(localized: "Save preset"),
                                             message: String(localized: "Saves the current settings of “\(node.name)”."),
                                             defaultName: effectState.lastPresetNames[slotID] ?? "") else { return }
            if reaperCLAPPresets(slotID).contains(where: { $0.name == name }),
               !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                return
            }
            effectState.lastPresetNames[slotID] = name
            do {
                try PluginStatePresets.save(.clap, [Reaper.StatePreset(name: name, state: state)], file: Reaper.presetFileName(clapID: node.pluginID))
                viewState.fileRevision += 1 // menus list the presets
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }

        /// Saves the effect's current state as a `.clappreset` file anywhere, as REAPER exports
        /// them: the plugin's state as it is.
        func exportCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID), let state = node.stateData else { return }
            let name = effectState.lastPresetNames[slotID] ?? node.name
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset"),
                                             message: String(localized: "Saves the current settings of “\(node.name)” as a preset file."),
                                             name: name.replacingOccurrences(of: "/", with: "-") + "." + CLAPPresets.fileExtension,
                                             types: [CLAPPresets.fileExtension, "CLAPPRESET"]) else { return }
            do { try state.write(to: url, options: .atomic) } catch { audioState.errorMessage = error.localizedDescription }
        }

        /// Exports your presets of the effect as a REAPER preset library (`.rpl`).
        func exportCLAPLibrary(slot slotID: UUID) {
            guard let node = clapNode(slotID) else { return }
            let presets = reaperCLAPPresets(slotID)
            guard !presets.isEmpty else { return }
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset library"),
                                             message: String(localized: "Saves your presets of “\(node.name)” as a REAPER preset library."),
                                             name: node.name.replacingOccurrences(of: "/", with: "-") + ".RPL", types: ["rpl", "RPL"]) else { return }
            let vendor = availableCLAPEffects().first { $0.id == node.pluginID }?.vendor ?? ""
            let title = vendor.isEmpty ? "CLAP: \(node.name)" : "CLAP: \(node.name) (\(vendor))"
            let text = Reaper.library(.clap, named: title, presets: presets)
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { audioState.errorMessage = error.localizedDescription }
        }

        /// Takes a `.clappreset` file (REAPER's: the plugin's state; or MasterChain's earlier
        /// ones) or a REAPER preset library (`.rpl`) from anywhere: into your presets of the effect
        /// (REAPER's preset file); a single preset is applied too. A MasterChain preset of another
        /// plugin is refused (REAPER's files don't say which plugin they are for).
        func importCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID),
                  let url = Dialogs.openFile(title: String(localized: "Import preset"),
                                             types: [CLAPPresets.fileExtension, "CLAPPRESET", "rpl", "RPL"]),
                  let data = try? Data(contentsOf: url) else { return }
            let single = url.pathExtension.lowercased() != "rpl"
            var presets: [Reaper.StatePreset] = []
            var params: [Int: Double] = [:]
            if single {
                if let id = CLAPPresets.pluginID(of: url), id != node.pluginID {
                    audioState.errorMessage = String(localized: "This preset belongs to another plugin.")
                    return
                }
                guard let preset = CLAPPresets.load(url), let state = preset.state else {
                    audioState.errorMessage = String(localized: "The preset could not be loaded.")
                    return
                }
                params = preset.params
                presets = [Reaper.StatePreset(name: url.deletingPathExtension().lastPathComponent, state: state)]
            } else {
                guard let library = Reaper.statePresets(.clap, fromLibrary: String(decoding: data, as: UTF8.self)), !library.presets.isEmpty else {
                    audioState.errorMessage = String(localized: "The preset could not be loaded.")
                    return
                }
                presets = library.presets
            }
            let existing = Set(reaperCLAPPresets(slotID).map(\.name))
            let clashing = presets.filter { existing.contains($0.name) }
            var kept = presets
            if !clashing.isEmpty,
               !Self.confirm(String(localized: "A preset named “\(clashing[0].name)” already exists. Replace it?"))
            {
                kept.removeAll { existing.contains($0.name) }
            }
            do {
                try PluginStatePresets.save(.clap, kept, file: Reaper.presetFileName(clapID: node.pluginID))
                viewState.fileRevision += 1
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
            if single, let preset = presets.first {
                applyCLAPPreset(state: preset.state, params: params, named: preset.name, slot: slotID)
            }
        }

        func deleteCLAPPreset(file url: URL) {
            guard Self.confirm(String(localized: "Delete the preset “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
            try? CLAPPresets.delete(url)
            viewState.fileRevision += 1
        }

        func deleteCLAPPreset(named name: String, slot slotID: UUID) {
            guard let node = clapNode(slotID), Self.confirm(String(localized: "Delete the preset “\(name)”?")) else { return }
            do { try PluginStatePresets.delete(.clap, named: name, file: Reaper.presetFileName(clapID: node.pluginID)) } catch {
                audioState.errorMessage = error.localizedDescription
            }
            viewState.fileRevision += 1
        }

        /// Opens the folder your presets are saved in (REAPER's preset files).
        func revealCLAPPresets(slot _: UUID) {
            let folder = JSFXPresets.folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }
#endif
