import Foundation
import MasterChainCore
import MasterChainFoundation

/// Where chains or presets are saved and read from, in an order set in Settings: REAPER's folder
/// (if REAPER is installed), MasterChain's own (always there) and folders you added. Files are
/// saved in the first usable folder; all are read, and a name is taken from the first folder
/// that has it.
package struct FolderOrder {
    /// The two folders that are always in the list.
    package static let reaper = "reaper"
    package static let masterChain = "masterchain"
    package static let defaultEntries = [reaper, masterChain]

    package let key: String
    /// The REAPER folder's name under its resource folder, and MasterChain's own folder's.
    package let reaperName: String
    package let ownName: String

    package static let chains = FolderOrder(key: Keys.chainFolderOrder, reaperName: "FXChains", ownName: "FXChains")
    package static let presets = FolderOrder(key: Keys.presetFolderOrder, reaperName: "presets", ownName: "presets")

    /// The stored order: the two built-in entries always in it (missing ones appended).
    package var entries: [String] {
        get { Self.normalized(Stored.strings(key)) }
        nonmutating set { Stored.defaults.set(Self.normalized(newValue), forKey: key) }
    }

    package static func normalized(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        var result = entries.filter { !$0.isEmpty && seen.insert($0).inserted }
        if result.isEmpty { result = defaultEntries }
        for entry in defaultEntries where !result.contains(entry) {
            result.append(entry)
        }
        return result
    }

    package var ownFolder: URL {
        AppFolders.folder(ownName)
    }

    package var reaperFolder: URL? {
        Reaper.folder(reaperName)
    }

    /// An entry's folder; nil for REAPER's when REAPER isn't installed.
    package func folder(of entry: String) -> URL? {
        switch entry {
        case Self.reaper: reaperFolder
        case Self.masterChain: ownFolder
        default: URL(fileURLWithPath: entry, isDirectory: true)
        }
    }

    /// The usable folders, in order. MasterChain's own is always made.
    package var folders: [URL] {
        makeOwnFolder()
        var seen = Set<String>()
        return entries.compactMap { folder(of: $0) }.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Where files are saved: the first usable folder (MasterChain's own if none else).
    package var saveFolder: URL {
        folders.first ?? ownFolder
    }

    /// MasterChain's own folder, made if it isn't there yet.
    package func makeOwnFolder() {
        try? FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
    }

    /// An entry's name in Settings and next to files of the same name from different folders.
    package static func title(of entry: String) -> String {
        switch entry {
        case reaper: "REAPER"
        case masterChain: "MasterChain"
        default: URL(fileURLWithPath: entry).lastPathComponent
        }
    }

    /// A usable folder's name (as `title(of:)`).
    package func title(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        let entry = entries.first { self.folder(of: $0)?.standardizedFileURL.path == path }
        return entry.map { Self.title(of: $0) } ?? folder.lastPathComponent
    }

    /// The name a file of `folder` is listed under when another folder has a different one of
    /// the same name: "Name — Folder".
    package static func distinguished(_ name: String, _ folderTitle: String) -> String {
        "\(name) — \(folderTitle)"
    }
}
