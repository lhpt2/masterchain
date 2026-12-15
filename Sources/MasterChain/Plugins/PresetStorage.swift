import Foundation
import MasterChainCore

/// A JSFX preset: a name, slider values and the plugin's own saved data (`@serialize` – where
/// plugins like ReEQ keep their settings; empty for most).
struct JSFXPreset: Identifiable, Hashable {
    var name: String
    var sliders: [Int: Double]
    var data: Data = .init()
    var id: String {
        name
    }
}

/// Your JSFX and EQ presets, in REAPER's own preset files (`presets/js-<plugin>.ini`, one per
/// plugin; read and written by the Rust foundation): in REAPER's presets folder (Settings →
/// Chains & presets; REAPER and MasterChain then share them) or in MasterChain's own, laid out
/// the same way. Both folders are read. Factory presets are the `.rpl` file next to a plugin,
/// as in REAPER.
enum JSFXPresets {
    /// ~/Library/Application Support/MasterChain/presets
    static var ownFolder: URL {
        AppFolders.folder("presets")
    }

    /// REAPER's presets folder, if REAPER is installed.
    static var reaperFolder: URL? {
        Reaper.folder("presets")
    }

    /// Where your presets are saved.
    static var folder: URL {
        Stored.bool(Keys.presetsInReaper, true) ? reaperFolder ?? ownFolder : ownFolder
    }

    /// The folders presets are read from: the one they are saved in first.
    static var folders: [URL] {
        [folder] + [ownFolder, reaperFolder].compactMap(\.self).filter { $0 != folder }
    }

    /// The built-in EQ's presets belong to its JSFX (`Reaper.eqJSFXPath`), as in REAPER.
    static let eqPluginPath = Reaper.eqJSFXPath

    static func file(forPlugin path: String, in folder: URL) -> URL {
        folder.appendingPathComponent(Reaper.presetFileName(forJSFX: path))
    }

    /// Your presets of a plugin (`path`: the JSFX's file, or `eqPluginPath`), from all folders
    /// (a name once: the folder saved in wins).
    static func userPresets(forPlugin path: String) -> [JSFXPreset] {
        var seen = Set<String>()
        return folders.flatMap { Reaper.loadPresets(file(forPlugin: path, in: $0)) }.compactMap { preset in
            guard seen.insert(preset.name).inserted else { return nil }
            return JSFXPreset(name: preset.name, sliders: preset.sliders, data: preset.data)
        }
    }

    /// Adds or replaces one of your presets (in the folder presets are saved in).
    static func save(_ preset: JSFXPreset, forPlugin path: String) throws {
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
    static func delete(named name: String, forPlugin path: String) throws {
        for folder in folders {
            let url = file(forPlugin: path, in: folder)
            var presets = Reaper.loadPresets(url)
            guard presets.contains(where: { $0.name == name }) else { continue }
            presets.removeAll { $0.name == name }
            do { try Reaper.savePresets(presets, to: url) } catch { throw PresetError.cannotWrite(url.path) }
        }
    }

    enum PresetError: LocalizedError {
        case cannotWrite(String)
        var errorDescription: String? {
            switch self {
            case let .cannotWrite(path): String(localized: "The preset file could not be saved: \(path)")
            }
        }
    }
}

/// Your presets of Audio Units and CLAP effects in REAPER's own preset files
/// (`presets/au-<maker>_<name>.ini`, `presets/clap-<id>.ini`, read and written by the Rust
/// foundation), in the same folders as the JSFX presets: REAPER and MasterChain share them.
enum PluginStatePresets {
    static func file(_ fileName: String, in folder: URL) -> URL {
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

    /// The presets of a plugin from all folders (a name once: the folder saved in wins).
    static func presets(_ kind: Reaper.PluginKind, file fileName: String) -> [Reaper.StatePreset] {
        var seen = Set<String>()
        return JSFXPresets.folders.flatMap { load(kind, file(fileName, in: $0)) }.filter { seen.insert($0.name).inserted }
    }

    /// Adds presets, replacing those of the same names (in the folder presets are saved in).
    static func save(_ kind: Reaper.PluginKind, _ added: [Reaper.StatePreset], file fileName: String) throws {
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

    /// Removes a preset (from every folder that has it).
    static func delete(_ kind: Reaper.PluginKind, named name: String, file fileName: String) throws {
        for folder in JSFXPresets.folders {
            let url = file(fileName, in: folder)
            var presets = load(kind, url)
            guard presets.contains(where: { $0.name == name }) else { continue }
            presets.removeAll { $0.name == name }
            try write(kind, presets, to: url)
        }
    }
}
