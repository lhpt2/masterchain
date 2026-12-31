import Foundation

/// MasterChain's folders in ~/Library/Application Support/MasterChain (lowercase names).
package enum AppFolders {
    package static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MasterChain", isDirectory: true)
    }

    /// The folder `name`.
    package static func folder(_ name: String) -> URL {
        base.appendingPathComponent(name, isDirectory: true)
    }
}
