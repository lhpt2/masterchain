import Foundation
import MasterChainCore

/// A JSFX preset: a name, slider values and the plugin's own saved data (`@serialize` – where
/// plugins like ReEQ keep their settings; empty for most).
struct JSFXPreset: Identifiable, Hashable {
    var name: String
    var sliders: [Int: Double]
    var data: Data = Data()
    var id: String { name }
}

/// Your JSFX and EQ presets, in REAPER's own preset files (`presets/js-<plugin>.ini`, one per
/// plugin; read and written by the Rust foundation): in REAPER's presets folder (Settings →
/// Chains & presets; REAPER and MasterChain then share them) or in MasterChain's own, laid out
/// the same way. Both folders are read. Factory presets are the `.rpl` file next to a plugin,
/// as in REAPER.
enum JSFXPresets {
    /// ~/Library/Application Support/MasterChain/presets
    static var ownFolder: URL { AppFolders.folder("presets") }

    /// REAPER's presets folder, if REAPER is installed.
    static var reaperFolder: URL? {
        let reaper = RouterModel.reaperFolder
        guard FileManager.default.fileExists(atPath: reaper.path) else { return nil }
        return reaper.appendingPathComponent("presets", isDirectory: true)
    }

    /// Where your presets are saved.
    static var folder: URL {
        Stored.bool(Keys.presetsInReaper, true) ? reaperFolder ?? ownFolder : ownFolder
    }

    /// The folders presets are read from: the one they are saved in first.
    static var folders: [URL] {
        [folder] + [ownFolder, reaperFolder].compactMap { $0 }.filter { $0 != folder }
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
        if let index = presets.firstIndex(where: { $0.name == preset.name }) { presets[index] = saved } else { presets.append(saved) }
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
            case .cannotWrite(let path): return String(localized: "The preset file could not be saved: \(path)")
            }
        }
    }
}
