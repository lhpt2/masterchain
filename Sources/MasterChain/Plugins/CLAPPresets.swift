#if CLAP
    import AppKit
    import Foundation
    import MasterChainCore
    import SwiftUI

    /// Your presets of a CLAP effect. CLAP has no preset file format of its own (plugins may offer
    /// theirs through preset discovery, which MasterChain doesn't read yet), so they are
    /// MasterChain's: one CSON file per preset in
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
            guard let data = try? Data(contentsOf: url),
                  let object = CSON.object(from: String(decoding: data, as: UTF8.self)),
                  let decoded = ReadableChains.fromFile(object, base: url.deletingLastPathComponent()) as? [String: Any],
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
            let presets = model.clapPresets(slotID)
            return Menu {
                if presets.isEmpty {
                    Text("No presets yet")
                } else {
                    Section("Your presets") {
                        ForEach(presets, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) { model.applyCLAPPreset(file: url, slot: slotID) }
                        }
                    }
                }
                Divider()
                Button("Save preset…") { model.saveCLAPPreset(slot: slotID) }
                Button("Import preset…") { model.importCLAPPreset(slot: slotID) }
                Button("Export preset…") { model.exportCLAPPreset(slot: slotID) }
                if !presets.isEmpty {
                    Menu("Delete preset") {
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
        /// Your presets of the CLAP effect in a slot.
        func clapPresets(_ slotID: UUID) -> [URL] {
            _ = viewState.fileRevision
            guard let node = clapNode(slotID) else { return [] }
            return CLAPPresets.userPresets(forPlugin: node.pluginID)
        }

        /// Applies a preset: its state loaded into the running effect, then its values (they count
        /// over the state, as in the scenes); the slot keeps both.
        func applyCLAPPreset(file url: URL, slot slotID: UUID) {
            effectState.lastPresetNames[slotID] = url.deletingPathExtension().lastPathComponent
            guard let node = clapNode(slotID) else { return }
            guard let preset = CLAPPresets.load(url) else {
                audioState.errorMessage = String(localized: "The preset could not be loaded.")
                return
            }
            if let state = preset.state, !node.loadState(state), preset.params.isEmpty {
                audioState.errorMessage = String(localized: "“\(node.name)” didn't take the preset's state.")
                return
            }
            for (id, value) in preset.params {
                node.set(UInt32(clamping: id), value)
            }
            captureAudioUnitStates() // the CLAP effects' values and states into their slots
        }

        /// Asks for a name and saves the effect's current settings as a preset.
        func saveCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID), let name = Self.askForName(title: String(localized: "Save preset"),
                                                                          message: String(localized: "Saves the current settings of “\(node.name)”."),
                                                                          defaultName: effectState.lastPresetNames[slotID] ?? "") else { return }
            effectState.lastPresetNames[slotID] = name
            let url = CLAPPresets.url(named: name, forPlugin: node.pluginID)
            if FileManager.default.fileExists(atPath: url.path),
               !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                return
            }
            do {
                try CLAPPresets.save(name: name, pluginID: node.pluginID, pluginName: node.name,
                                     params: node.values, state: node.stateData, to: url)
                viewState.fileRevision += 1 // menus list the presets
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }

        /// Saves the effect's current settings as one preset file anywhere (its state inside).
        func exportCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID) else { return }
            let name = effectState.lastPresetNames[slotID] ?? node.name
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset"),
                                             message: String(localized: "Saves the current settings of “\(node.name)” as a preset file."),
                                             name: name.replacingOccurrences(of: "/", with: "-") + "." + CLAPPresets.fileExtension,
                                             types: [CLAPPresets.fileExtension]) else { return }
            do {
                try CLAPPresets.save(name: url.deletingPathExtension().lastPathComponent, pluginID: node.pluginID, pluginName: node.name,
                                     params: node.values, state: node.stateData, to: url, selfContained: true)
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }

        /// Takes a preset file from anywhere: into your presets of the effect, and applied. A
        /// preset of another plugin is refused.
        func importCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID),
                  let url = Dialogs.openFile(title: String(localized: "Import preset"), types: [CLAPPresets.fileExtension]) else { return }
            guard let preset = CLAPPresets.load(url) else {
                audioState.errorMessage = String(localized: "The preset could not be loaded.")
                return
            }
            if let id = CLAPPresets.pluginID(of: url), id != node.pluginID {
                audioState.errorMessage = String(localized: "This preset belongs to another plugin.")
                return
            }
            let name = url.deletingPathExtension().lastPathComponent
            let target = CLAPPresets.url(named: name, forPlugin: node.pluginID)
            if target.standardizedFileURL != url.standardizedFileURL,
               !FileManager.default.fileExists(atPath: target.path)
               || Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                do {
                    try CLAPPresets.save(name: name, pluginID: node.pluginID, pluginName: node.name,
                                         params: preset.params, state: preset.state, to: target)
                    viewState.fileRevision += 1
                } catch {
                    audioState.errorMessage = error.localizedDescription
                }
            }
            applyCLAPPreset(file: url, slot: slotID)
            effectState.lastPresetNames[slotID] = name
        }

        func deleteCLAPPreset(file url: URL) {
            guard Self.confirm(String(localized: "Delete the preset “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
            try? CLAPPresets.delete(url)
            viewState.fileRevision += 1
        }

        func revealCLAPPresets(slot slotID: UUID) {
            guard let node = clapNode(slotID) else { return }
            let folder = CLAPPresets.folder(forPlugin: node.pluginID)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }
#endif
