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

/// JSFX presets in REAPER's RPL format (via ysfx).
///
/// Factory presets come from the `.rpl` file next to the plugin, as in REAPER. Your own presets
/// are saved as one `.rpl` file per plugin in MasterChain's folder; REAPER can import them
/// (FX window → Presets → Import preset library).
enum JSFXPresets {
    /// ~/Library/Application Support/MasterChain/jsfx_presets
    static var userFolder: URL {
        AppFolders.folder("jsfx_presets", former: ["jsfx presets", "JSFX Presets"])
    }

    /// The 10-band EQ's own presets: the same RPL format, its settings stored as sliders
    /// (see `EQPresetSliders`). Read and written by `RPL`, so they work in every version.
    static var eqBankURL: URL { userFolder.appendingPathComponent("10-band EQ.rpl") }
    static let eqBankName = "MasterChain 10-band EQ"

    /// The user preset bank of a plugin, named after its file (like REAPER's per-effect presets).
    static func userBankPath(forPlugin pluginPath: String) -> String {
        let name = URL(fileURLWithPath: pluginPath).deletingPathExtension().lastPathComponent
        return userFolder.appendingPathComponent(name + ".rpl").path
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
