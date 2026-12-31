import Foundation
import MasterChainCore
import MasterChainRust

extension JSFXScanner {
    /// Finds the JSFX plugins in the folders (recursive; missing folders skipped) – the Rust
    /// foundation's scan, the same as on Linux. Any thread.
    package static func scan(folders: [String], maxFiles: Int = 20000) -> [JSFXPluginEntry] {
        #if !JSFX
            return []
        #else
        let list = folders.map { ($0 as NSString).expandingTildeInPath }.joined(separator: "\n")
        guard let text = rustString(mc_jsfx_scan(list, maxFiles)) else { return [] }
        return entries(fromScan: text)
        #endif
    }
}
