import Foundation
import os

/// MasterChain's messages in the system log (Console: subsystem de.masterchain.app), by subject.
package enum Log {
    package static let audio = Logger(subsystem: "de.masterchain.app", category: "audio")
    package static let plugins = Logger(subsystem: "de.masterchain.app", category: "plugins")
    package static let model = Logger(subsystem: "de.masterchain.app", category: "model")
}

extension Logger {
    /// A message in printf style (`%@`, `%.0f` …), public in the log (no private data in them).
    package func note(_ format: String, _ arguments: CVarArg...) {
        let text = String(format: format, arguments: arguments)
        notice("\(text, privacy: .public)")
    }
}
