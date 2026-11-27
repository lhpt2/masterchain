import Foundation

/// MasterChain's folders in ~/Library/Application Support/MasterChain (lowercase names).
enum AppFolders {
    static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MasterChain", isDirectory: true)
    }

    /// The folder `name`; an existing folder with an earlier name (or the same name in other
    /// letter case) is renamed to it. Via a temporary name, because macOS paths usually ignore
    /// letter case.
    static func folder(_ name: String, former: [String] = []) -> URL {
        let target = base.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
        if !entries.contains(name) {
            let names = ([name] + former).map { $0.lowercased() }
            if let existing = entries.first(where: { names.contains($0.lowercased()) }) {
                let temporary = base.appendingPathComponent(".renaming-\(UUID().uuidString)", isDirectory: true)
                if (try? fm.moveItem(at: base.appendingPathComponent(existing, isDirectory: true), to: temporary)) != nil {
                    try? fm.moveItem(at: temporary, to: target)
                }
            }
        }
        return target
    }
}
