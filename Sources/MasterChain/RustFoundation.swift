import Foundation
import MasterChainRust

/// The Rust foundation (crate masterchain-ffi): parts of the engine that macOS and Linux share.
/// During the transition it can be switched off (Settings), and the Swift implementation runs.
enum RustFoundation {
    static let defaultsKey = "useRustFoundation"

    /// Whether the shared Rust implementation runs (on by default).
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    static var version: String { String(cString: mc_version()) }
}
