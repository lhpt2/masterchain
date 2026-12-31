#if CLAP
    import AppKit
    import Foundation
    import MasterChainCore
    import SwiftUI

    /// Your presets of a CLAP effect, as REAPER keeps them: in its preset file of the plugin
    /// (`presets/clap-<id>.ini`, see `PluginStatePresets`; the plugin's state), and exported as
    /// REAPER does – a `.clappreset` file holding the plugin's state as it is, or a preset
    /// library (`.rpl`).
    package enum CLAPPresets {
        package static let fileExtension = "clappreset"
    }

    extension RouterModel {
        /// Your presets of the effect in REAPER's preset file of the plugin (shared with REAPER).
        package func reaperCLAPPresets(_ slotID: UUID) -> [Reaper.StatePreset] {
            _ = viewState.fileRevision
            guard let node = clapNode(slotID) else { return [] }
            return PluginStatePresets.presets(.clap, file: Reaper.presetFileName(clapID: node.pluginID))
        }

        package func applyCLAPPreset(state: Data, named name: String, slot slotID: UUID) {
            effectState.lastPresetNames[slotID] = name
            guard let node = clapNode(slotID) else { return }
            guard node.loadState(state) else {
                audioState.errorMessage = String(localized: "“\(node.name)” didn't take the preset's state.")
                return
            }
            captureAudioUnitStates() // the CLAP effects' values and states into their slots
        }

        /// Asks for a name and saves the effect's current state as a preset in REAPER's preset
        /// file of the plugin (REAPER lists it too).
        package func saveCLAPPreset(slot slotID: UUID) {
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
        package func exportCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID), let state = node.stateData else { return }
            let name = effectState.lastPresetNames[slotID] ?? node.name
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset"),
                                             message: String(localized: "Saves the current settings of “\(node.name)” as a preset file."),
                                             name: name.replacingOccurrences(of: "/", with: "-") + "." + CLAPPresets.fileExtension,
                                             types: [CLAPPresets.fileExtension, "CLAPPRESET"]) else { return }
            do { try state.write(to: url, options: .atomic) } catch { audioState.errorMessage = error.localizedDescription }
        }

        /// Exports your presets of the effect as a REAPER preset library (`.rpl`).
        package func exportCLAPLibrary(slot slotID: UUID) {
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

        /// Takes a `.clappreset` file (the plugin's state, as REAPER exports it) or a REAPER preset
        /// library (`.rpl`) from anywhere: into your presets of the effect (REAPER's preset file);
        /// a single preset is applied too. (REAPER's files don't say which plugin they are for.)
        package func importCLAPPreset(slot slotID: UUID) {
            guard let node = clapNode(slotID),
                  let url = Dialogs.openFile(title: String(localized: "Import preset"),
                                             types: [CLAPPresets.fileExtension, "CLAPPRESET", "rpl", "RPL"]),
                  let data = try? Data(contentsOf: url) else { return }
            let single = url.pathExtension.lowercased() != "rpl"
            var presets: [Reaper.StatePreset] = []
            if single {
                guard !data.isEmpty else {
                    audioState.errorMessage = String(localized: "The preset could not be loaded.")
                    return
                }
                presets = [Reaper.StatePreset(name: url.deletingPathExtension().lastPathComponent, state: data)]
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
                applyCLAPPreset(state: preset.state, named: preset.name, slot: slotID)
            }
        }

        package func deleteCLAPPreset(named name: String, slot slotID: UUID) {
            guard let node = clapNode(slotID), Self.confirm(String(localized: "Delete the preset “\(name)”?")) else { return }
            do { try PluginStatePresets.delete(.clap, named: name, file: Reaper.presetFileName(clapID: node.pluginID)) } catch {
                audioState.errorMessage = error.localizedDescription
            }
            viewState.fileRevision += 1
        }

        /// Opens the folder your presets are saved in (REAPER's preset files).
        package func revealCLAPPresets(slot _: UUID) {
            let folder = JSFXPresets.folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    }
#endif
