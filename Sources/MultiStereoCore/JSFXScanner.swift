import Foundation

/// A JSFX plugin found in one of the search folders.
public struct JSFXPluginEntry: Identifiable, Hashable, Sendable {
    public var path: String
    /// From the plugin's `desc:` line.
    public var name: String
    /// Folder relative to the search folder it was found in ("" = top level), e.g. "Saike".
    public var folder: String
    /// From the plugin's `tags:` line.
    public var tags: [String]

    public var id: String { path }

    public init(path: String, name: String, folder: String, tags: [String] = []) {
        self.path = path
        self.name = name
        self.folder = folder
        self.tags = tags
    }
}

/// Finds JSFX plugins in folders, the way REAPER lists its Effects folder.
public enum JSFXScanner {
    /// REAPER's default Effects folder on macOS.
    public static func reaperEffectsFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        home.appendingPathComponent("Library/Application Support/REAPER/Effects").path
    }

    /// Files with these extensions are never plugins (includes, images, data, docs, …).
    public static let ignoredExtensions: Set<String> = [
        "jsfx-inc", "txt", "md", "rtf", "pdf", "html", "htm", "png", "jpg", "jpeg", "gif", "bmp", "svg",
        "ini", "rpl", "rpp", "wav", "flac", "mp3", "ogg", "aif", "aiff", "zip", "gz", "dll", "dylib", "so",
        "json", "xml", "lua", "py", "eel", "c", "h", "cpp", "license", "ds_store",
    ]

    /// Only the start of a file is read to find the header.
    static let headerBytes = 8192
    /// Files larger than this are not JSFX source files.
    static let maxFileSize = 2_000_000

    /// Name and tags from a JSFX header, or `nil` if the text has no `desc:` line.
    public static func parseHeader(_ text: String) -> (name: String, tags: [String])? {
        var name: String?
        var tags: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            // Header lines come before the first code section (@init, @slider, …).
            if line.hasPrefix("@") { break }
            if name == nil, line.lowercased().hasPrefix("desc:") {
                let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { name = value }
            } else if line.lowercased().hasPrefix("tags:") {
                tags = line.dropFirst(5).split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init)
            }
        }
        return name.map { ($0, tags) }
    }

    /// Scans the folders recursively. Missing folders are skipped; each file is listed once.
    public static func scan(folders: [String], maxFiles: Int = 20_000) -> [JSFXPluginEntry] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [JSFXPluginEntry] = []
        var visited = 0

        for folder in folders {
            // Resolve symlinks (e.g. /var → /private/var) so relative folder names come out right.
            let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            guard let enumerator = fm.enumerator(at: root,
                                                 includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                visited += 1
                if visited > maxFiles { break }
                guard !ignoredExtensions.contains(url.pathExtension.lowercased()),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true,
                      (values.fileSize ?? 0) <= maxFileSize else { continue }
                let resolved = url.resolvingSymlinksInPath()
                let path = resolved.path
                guard !seen.contains(path), let header = readHeader(resolved), let parsed = parseHeader(header) else { continue }
                seen.insert(path)
                let parent = resolved.deletingLastPathComponent().path
                let relative = parent.hasPrefix(root.path)
                    ? parent.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    : ""
                result.append(JSFXPluginEntry(path: path, name: parsed.name, folder: relative, tags: parsed.tags))
            }
        }
        return result.sorted {
            ($0.folder.localizedLowercase, $0.name.localizedLowercase) < ($1.folder.localizedLowercase, $1.name.localizedLowercase)
        }
    }

    /// Entries whose name, folder, file name or tags contain every word of `query` (case-insensitive).
    public static func filter(_ entries: [JSFXPluginEntry], query: String) -> [JSFXPluginEntry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let haystack = ([entry.name, entry.folder, (entry.path as NSString).lastPathComponent] + entry.tags)
                .joined(separator: " ").lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    private static func readHeader(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headerBytes), !data.isEmpty else { return nil }
        // Binary files contain NUL bytes; JSFX sources don't.
        guard !data.contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
