import Foundation
import MasterChainCore
import MasterChainRust

/// Reading JSFX preset libraries (`.rpl`: factory presets) via ysfx, with the plugins' own data (not built in the Minimal version).
extension JSFXPresets {
    /// All presets in an RPL file (empty if it doesn't exist or can't be read).
    package static func load(bankPath path: String) -> [JSFXPreset] {
        #if !JSFX
            return []
        #else
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
              let bank = ysfx_load_bank(path) else { return [] }
        defer { ysfx_bank_free(bank) }
        return (0 ..< Int(bank.pointee.preset_count)).compactMap { i in
            let preset = bank.pointee.presets[i]
            guard let namePointer = preset.name else { return nil }
            var sliders: [Int: Double] = [:]
            var data = Data()
            if let state = preset.state {
                for s in 0 ..< Int(state.pointee.slider_count) {
                    let slider = state.pointee.sliders[s]
                    sliders[Int(slider.index)] = slider.value
                }
                if let bytes = state.pointee.data, state.pointee.data_size > 0 {
                    data = Data(bytes: bytes, count: Int(state.pointee.data_size))
                }
            }
            return JSFXPreset(name: String(cString: namePointer), sliders: sliders, data: data)
        }
        #endif
    }
}
