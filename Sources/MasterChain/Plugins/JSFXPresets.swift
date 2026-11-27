import MasterChainRust
import Foundation
import MasterChainCore

/// Reading and writing JSFX preset banks via ysfx (not built in the Minimal version).
extension JSFXPresets {
    /// All presets in an RPL file (empty if it doesn't exist or can't be read).
    static func load(bankPath path: String) -> [JSFXPreset] {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
              let bank = ysfx_load_bank(path) else { return [] }
        defer { ysfx_bank_free(bank) }
        return (0..<Int(bank.pointee.preset_count)).compactMap { i in
            let preset = bank.pointee.presets[i]
            guard let namePointer = preset.name else { return nil }
            var sliders: [Int: Double] = [:]
            var data = Data()
            if let state = preset.state {
                for s in 0..<Int(state.pointee.slider_count) {
                    let slider = state.pointee.sliders[s]
                    sliders[Int(slider.index)] = slider.value
                }
                if let bytes = state.pointee.data, state.pointee.data_size > 0 {
                    data = Data(bytes: bytes, count: Int(state.pointee.data_size))
                }
            }
            return JSFXPreset(name: String(cString: namePointer), sliders: sliders, data: data)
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
        // With the plugin's own data (`@serialize`), if it has any.
        var bytes = [UInt8](preset.data)
        let state: UnsafeMutablePointer<ysfx_state_t>? = entries.withUnsafeBufferPointer { buffer in
            bytes.withUnsafeMutableBufferPointer { data in
                var temp = ysfx_state_t(sliders: UnsafeMutablePointer(mutating: buffer.baseAddress),
                                        slider_count: UInt32(buffer.count),
                                        data: data.isEmpty ? nil : data.baseAddress, data_size: data.count)
                return ysfx_state_dup(&temp)
            }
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
}
