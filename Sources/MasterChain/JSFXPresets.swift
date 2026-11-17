#if canImport(CYSFX)
import CYSFX
#endif
import Foundation
import MasterChainCore

/// A JSFX preset: a name and slider values.
struct JSFXPreset: Identifiable, Hashable {
    var name: String
    var sliders: [Int: Double]
    var id: String { name }
}

/// JSFX presets in REAPER's RPL format (via ysfx).
///
/// Factory presets come from the `.rpl` file next to the plugin, as in REAPER. Your own presets
/// are saved as one `.rpl` file per plugin in MasterChain's folder; REAPER can import them
/// (FX window → Presets → Import preset library).
enum JSFXPresets {
    /// ~/Library/Application Support/MasterChain/JSFX Presets
    static var userFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MasterChain/JSFX Presets", isDirectory: true)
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


#if canImport(CYSFX)
    /// All presets in an RPL file (empty if it doesn't exist or can't be read).
    static func load(bankPath path: String) -> [JSFXPreset] {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
              let bank = ysfx_load_bank(path) else { return [] }
        defer { ysfx_bank_free(bank) }
        return (0..<Int(bank.pointee.preset_count)).compactMap { i in
            let preset = bank.pointee.presets[i]
            guard let namePointer = preset.name else { return nil }
            var sliders: [Int: Double] = [:]
            if let state = preset.state {
                for s in 0..<Int(state.pointee.slider_count) {
                    let slider = state.pointee.sliders[s]
                    sliders[Int(slider.index)] = slider.value
                }
            }
            return JSFXPreset(name: String(cString: namePointer), sliders: sliders)
        }
    }

    /// Adds or replaces a preset in an RPL file (created if needed).
    static func save(_ preset: JSFXPreset, toBank path: String, bankName: String) throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let existing = FileManager.default.fileExists(atPath: path) ? ysfx_load_bank(path) : nil
        guard let bank = existing ?? ysfx_create_empty_bank(bankName) else { throw PresetError.cannotWrite(path) }
        defer { ysfx_bank_free(bank) }

        // ysfx takes ownership of the state it is given, so hand it a copy made by ysfx itself.
        let entries = preset.sliders.sorted { $0.key < $1.key }
            .map { ysfx_state_slider_t(index: UInt32($0.key), value: $0.value) }
        let state: UnsafeMutablePointer<ysfx_state_t>? = entries.withUnsafeBufferPointer { buffer in
            var temp = ysfx_state_t(sliders: UnsafeMutablePointer(mutating: buffer.baseAddress),
                                    slider_count: UInt32(buffer.count), data: nil, data_size: 0)
            return ysfx_state_dup(&temp)
        }
        guard let state, let updated = ysfx_add_preset_to_bank(bank, preset.name, state) else {
            throw PresetError.cannotWrite(path)
        }
        defer { ysfx_bank_free(updated) }
        guard ysfx_save_bank(path, updated) else { throw PresetError.cannotWrite(path) }
    }

    /// Removes a preset from an RPL file.
    static func delete(named name: String, fromBank path: String) throws {
        guard let bank = ysfx_load_bank(path) else { return }
        defer { ysfx_bank_free(bank) }
        guard ysfx_preset_exists(bank, name) > 0, let updated = ysfx_delete_preset_from_bank(bank, name) else { return }
        defer { ysfx_bank_free(updated) }
        guard ysfx_save_bank(path, updated) else { throw PresetError.cannotWrite(path) }
    }

#else
    // Without the JSFX host (minimal version) there are no JSFX plugins, hence no JSFX presets.
    static func load(bankPath path: String) -> [JSFXPreset] { [] }
    static func save(_ preset: JSFXPreset, toBank path: String, bankName: String) throws {
        throw PresetError.cannotWrite(path)
    }
    static func delete(named name: String, fromBank path: String) throws {}
#endif

    enum PresetError: LocalizedError {
        case cannotWrite(String)
        var errorDescription: String? {
            switch self {
            case .cannotWrite(let path): return String(localized: "The preset file could not be saved: \(path)")
            }
        }
    }
}
