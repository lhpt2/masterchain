import Foundation
import MasterChainCore

/// A JSFX preset: a name, slider values and the plugin's own saved data (`@serialize` – where
/// plugins like ReEQ keep their settings; empty for most).
package struct JSFXPreset: Identifiable, Hashable {
    package var name: String
    package var sliders: [Int: Double]
    package var data: Data = .init()
    package var id: String {
        name
    }
}

/// Your JSFX and EQ presets, in REAPER's own preset files (`presets/js-<plugin>.ini`, one per
/// plugin; read and written by the Rust foundation), in the folders set in Settings → Chains &
/// presets (`FolderOrder`): REAPER's presets folder first if REAPER is installed (REAPER and
/// MasterChain then share them), MasterChain's own laid out the same way, folders you added. Factory presets are the `.rpl` file next to a plugin,
/// as in REAPER.
package enum JSFXPresets {
    /// ~/Library/Application Support/MasterChain/presets
    package static var ownFolder: URL {
        FolderOrder.presets.ownFolder
    }

    /// REAPER's presets folder, if REAPER is installed.
    package static var reaperFolder: URL? {
        FolderOrder.presets.reaperFolder
    }

    /// Where your presets are saved: the first usable folder of the order set in Settings
    /// (REAPER's presets folder first unless changed).
    package static var folder: URL {
        FolderOrder.presets.saveFolder
    }

    /// The folders presets are read from, in order.
    package static var folders: [URL] {
        FolderOrder.presets.folders
    }

    /// The built-in EQ's presets belong to its JSFX (`Reaper.eqJSFXPath`), as in REAPER.
    package static let eqPluginPath = Reaper.eqJSFXPath

    package static func file(forPlugin path: String, in folder: URL) -> URL {
        folder.appendingPathComponent(Reaper.presetFileName(forJSFX: path))
    }

    /// Your presets of a plugin (`path`: the JSFX's file, or `eqPluginPath`), from all folders
    /// (a name once: the folder saved in wins).
    package static func userPresets(forPlugin path: String) -> [JSFXPreset] {
        var result: [JSFXPreset] = []
        var seen: [String: [Reaper.Preset]] = [:]
        for folder in folders {
            for preset in Reaper.loadPresets(file(forPlugin: path, in: folder)) {
                let name = preset.name
                if seen[name] == nil {
                    seen[name] = [preset]
                    result.append(JSFXPreset(name: name, sliders: preset.sliders, data: preset.data))
                } else if seen[name]?.contains(where: { $0.sliders == preset.sliders && $0.data == preset.data }) == false {
                    seen[name]?.append(preset)
                    result.append(JSFXPreset(name: FolderOrder.distinguished(name, FolderOrder.presets.title(of: folder)),
                                             sliders: preset.sliders, data: preset.data))
                }
            }
        }
        return result
    }

    /// Adds or replaces one of your presets (in the folder presets are saved in).
    package static func save(_ preset: JSFXPreset, forPlugin path: String) throws {
        let url = file(forPlugin: path, in: folder)
        var presets = Reaper.loadPresets(url)
        let saved = Reaper.Preset(name: preset.name, sliders: preset.sliders, data: preset.data)
        if let index = presets.firstIndex(where: { $0.name == preset.name }) {
            presets[index] = saved
        } else {
            presets.append(saved)
        }
        do { try Reaper.savePresets(presets, to: url) } catch { throw PresetError.cannotWrite(url.path) }
    }

    /// Removes one of your presets (from every folder that has it).
    package static func delete(named listed: String, forPlugin path: String) throws {
        var folders = folders
        var name = listed
        if let folder = folders.first(where: { listed.hasSuffix(" — " + FolderOrder.presets.title(of: $0)) }) {
            name = String(listed.dropLast((" — " + FolderOrder.presets.title(of: folder)).count))
            folders = [folder]
        }
        for folder in folders {
            let url = file(forPlugin: path, in: folder)
            var presets = Reaper.loadPresets(url)
            guard presets.contains(where: { $0.name == name }) else { continue }
            presets.removeAll { $0.name == name }
            do { try Reaper.savePresets(presets, to: url) } catch { throw PresetError.cannotWrite(url.path) }
        }
    }

    package enum PresetError: LocalizedError {
        case cannotWrite(String)
        package var errorDescription: String? {
            switch self {
            case let .cannotWrite(path): String(localized: "The preset file could not be saved: \(path)")
            }
        }
    }
}

/// Your presets of Audio Units and CLAP effects in REAPER's own preset files
/// (`presets/au-<maker>_<name>.ini`, `presets/clap-<id>.ini`, read and written by the Rust
/// foundation), in the same folders as the JSFX presets: REAPER and MasterChain share them.
package enum PluginStatePresets {
    package static func file(_ fileName: String, in folder: URL) -> URL {
        folder.appendingPathComponent(fileName)
    }

    private static func load(_ kind: Reaper.PluginKind, _ url: URL) -> [Reaper.StatePreset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return Reaper.statePresets(kind, fromINI: String(decoding: data, as: UTF8.self))
    }

    private static func write(_ kind: Reaper.PluginKind, _ presets: [Reaper.StatePreset], to url: URL) throws {
        do {
            if presets.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(Reaper.ini(kind, for: presets).utf8).write(to: url, options: .atomic)
        } catch {
            throw JSFXPresets.PresetError.cannotWrite(url.path)
        }
    }

    /// The presets of a plugin from all folders. A name in several folders: once if the presets
    /// are the same, else each with its folder's name after the first ("Name — REAPER").
    package static func presets(_ kind: Reaper.PluginKind, file fileName: String) -> [Reaper.StatePreset] {
        var result: [Reaper.StatePreset] = []
        var states: [String: [Data]] = [:]
        for folder in JSFXPresets.folders {
            for preset in load(kind, file(fileName, in: folder)) {
                if states[preset.name] == nil {
                    states[preset.name] = [preset.state]
                    result.append(preset)
                } else if states[preset.name]?.contains(preset.state) == false {
                    states[preset.name]?.append(preset.state)
                    result.append(Reaper.StatePreset(name: FolderOrder.distinguished(preset.name, FolderOrder.presets.title(of: folder)), state: preset.state))
                }
            }
        }
        return result
    }

    /// Adds presets, replacing those of the same names (in the folder presets are saved in).
    package static func save(_ kind: Reaper.PluginKind, _ added: [Reaper.StatePreset], file fileName: String) throws {
        let url = file(fileName, in: JSFXPresets.folder)
        var presets = load(kind, url)
        for preset in added {
            if let index = presets.firstIndex(where: { $0.name == preset.name }) {
                presets[index] = preset
            } else {
                presets.append(preset)
            }
        }
        try write(kind, presets, to: url)
    }

    /// Removes a preset: a name as listed with its folder's name from that folder only, else
    /// from every folder that has it.
    package static func delete(_ kind: Reaper.PluginKind, named listed: String, file fileName: String) throws {
        var folders = JSFXPresets.folders
        var name = listed
        if let folder = folders.first(where: { listed.hasSuffix(" — " + FolderOrder.presets.title(of: $0)) }) {
            name = String(listed.dropLast((" — " + FolderOrder.presets.title(of: folder)).count))
            folders = [folder]
        }
        for folder in folders {
            let url = file(fileName, in: folder)
            var presets = load(kind, url)
            guard presets.contains(where: { $0.name == name }) else { continue }
            presets.removeAll { $0.name == name }
            try write(kind, presets, to: url)
        }
    }
}
