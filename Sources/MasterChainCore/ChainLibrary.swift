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

    /// All of them, alphabetically, from all folders. A file name in several folders: once if
    /// the files are the same, else each with its folder's name (`title`) after the first.
    public func chains(title: (URL) -> String = { $0.lastPathComponent }) -> [(name: String, url: URL)] {
        var first: [String: URL] = [:]
        var contents: [String: [Data]] = [:]
        var chains: [(name: String, url: URL)] = []
        for folder in [folder] + otherFolders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == Reaper.chainExtension {
                let key = url.lastPathComponent.lowercased()
                let name = url.deletingPathExtension().lastPathComponent
                guard first[key] != nil else {
                    first[key] = url
                    chains.append((name: name, url: url))
                    continue
                }
                let data = (try? Data(contentsOf: url)) ?? Data()
                if contents[key] == nil, let firstURL = first[key] {
                    contents[key] = [(try? Data(contentsOf: firstURL)) ?? Data()]
                }
                guard contents[key]?.contains(data) == false else { continue }
                contents[key, default: []].append(data)
                chains.append((name: "\(name) — \(title(folder))", url: url))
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
