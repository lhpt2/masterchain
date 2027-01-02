import Foundation

/// The scene files in a folder: which there are, where one goes, what kind it is.
public struct SceneLibrary: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// The scenes there, by name (case-insensitive order).
    public func scenes() -> [(name: String, url: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == MasterChainScene.fileExtension }
            .map { (name: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A scene by name, regardless of case.
    public func scene(named name: String) -> (name: String, url: URL)? {
        scenes().first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Where a scene of this name is saved.
    public func url(forName name: String) -> URL {
        folder.appendingPathComponent(MasterChainScene.fileName(for: name))
    }

    /// The folder, made if missing.
    @discardableResult
    public func ensureFolder() -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Whether a scene file holds only settings (exported settings).
    /// (Asked by the menus on every redraw: read once per file and change of it.)
    public static func isSettingsOnly(_ url: URL) -> Bool {
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        settingsOnlyRead.lock.lock()
        if let known = settingsOnlyRead.answers[url], known.changed == changed {
            settingsOnlyRead.lock.unlock()
            return known.answer
        }
        settingsOnlyRead.lock.unlock()
        guard let data = try? Data(contentsOf: url) else { return false }
        // Written with sorted keys and pretty-printed; cheaper than decoding the whole scene.
        let answer = String(decoding: data, as: UTF8.self).contains("\"settingsOnly\" : true")
        settingsOnlyRead.lock.lock()
        settingsOnlyRead.answers[url] = (changed, answer)
        settingsOnlyRead.lock.unlock()
        return answer
    }

    private final class SettingsOnlyRead: @unchecked Sendable {
        let lock = NSLock()
        var answers: [URL: (changed: Date?, answer: Bool)] = [:]
    }

    private static let settingsOnlyRead = SettingsOnlyRead()
}
