import Foundation
import MasterChainCore
import MasterChainRust

extension JSFXScanner {
    /// Finds the JSFX plugins in the folders (recursive; missing folders skipped) – the Rust
    /// foundation's scan, the same as on Linux. Any thread.
    static func scan(folders: [String], maxFiles: Int = 20_000) -> [JSFXPluginEntry] {
        let list = folders.map { ($0 as NSString).expandingTildeInPath }.joined(separator: "\n")
        guard let text = mc_jsfx_scan(list, maxFiles) else { return [] }
        defer { mc_string_free(text) }
        return entries(fromScan: String(cString: text))
    }
}
