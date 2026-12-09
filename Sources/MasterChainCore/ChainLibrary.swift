import Foundation

/// The saved chains (REAPER FX chains): in the folder they are saved in, and in others read too
/// (MasterChain's own and REAPER's). A name counts once; the saving folder wins.
public struct ChainLibrary: Sendable {
    /// Where chains are saved.
    public let folder: URL
    /// Read as well, after `folder`.
    public let otherFolders: [URL]

    public init(folder: URL, otherFolders: [URL] = []) {
        self.folder = folder
        self.otherFolders = otherFolders.filter { $0 != folder }
    }

    /// All of them, alphabetically.
    public func chains() -> [(name: String, url: URL)] {
        var seen = Set<String>()
        var chains: [(name: String, url: URL)] = []
        for folder in [folder] + otherFolders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == Reaper.chainExtension && seen.insert(url.lastPathComponent.lowercased()).inserted {
                chains.append((name: url.deletingPathExtension().lastPathComponent, url: url))
            }
        }
        chains.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return chains
    }

    /// A chain by its file name (as launch settings and rules name it), in any of the folders.
    public func chain(fileName: String) -> URL? {
        chains().first { $0.url.lastPathComponent == fileName }?.url
    }

    /// Where a chain of this name is saved.
    public func url(forName name: String) -> URL {
        folder.appendingPathComponent(Reaper.chainFileName(for: name))
    }

    /// The saving folder, made if missing.
    @discardableResult
    public func ensureFolder() -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
