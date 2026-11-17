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
    /// Sliders MasterChain can show (not hidden with "-", not file sliders).
    public var visibleSliderCount: Int
    /// Has its own graphics (`@gfx`), which MasterChain doesn't show.
    public var hasGraphics: Bool
    /// Processes MIDI only and never touches audio.
    public var isMIDIOnly: Bool
    /// Makes sound without processing incoming audio (synth, sampler, generator).
    public var isInstrument: Bool

    public var id: String { path }

    /// Can only be operated through its own graphics.
    public var needsGraphics: Bool { hasGraphics && visibleSliderCount == 0 }

    /// Processes the incoming audio – the kind of plugin that makes sense in MasterChain.
    public var isAudioEffect: Bool { !isMIDIOnly && !isInstrument }

    /// Tags in lowercase, for grouping (e.g. "Dynamics" and "dynamics" are one category).
    public var categories: [String] { tags.map { $0.lowercased() } }

    public init(path: String, name: String, folder: String, tags: [String] = [],
                visibleSliderCount: Int = 1, hasGraphics: Bool = false, isMIDIOnly: Bool = false,
                isInstrument: Bool = false) {
        self.path = path
        self.name = name
        self.folder = folder
        self.tags = tags
        self.visibleSliderCount = visibleSliderCount
        self.hasGraphics = hasGraphics
        self.isMIDIOnly = isMIDIOnly
        self.isInstrument = isInstrument
    }
}

/// What MasterChain can tell about a JSFX file without compiling it.
public struct JSFXFileInfo: Equatable, Sendable {
    public var name: String
    public var tags: [String]
    public var visibleSliderCount: Int
    public var hasGraphics: Bool
    public var isMIDIOnly: Bool
    public var isInstrument: Bool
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

    /// Only the start of a file is checked for binary content.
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

    /// Header information plus a quick look at the code: graphics, sliders, MIDI.
    /// `nil` if the text is no JSFX plugin.
    public static func analyze(_ text: String) -> JSFXFileInfo? {
        guard let header = parseHeader(text) else { return nil }
        var visibleSliders = 0
        var hasGraphics = false
        var inHeader = true
        var touchesAudio = false
        var readsAudio = false
        var usesMIDI = false
        var noAudioInputs = false

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("@") {
                inHeader = false
                if line.lowercased().hasPrefix("@gfx") { hasGraphics = true }
                continue
            }
            if inHeader {
                if isVisibleSliderDeclaration(line) { visibleSliders += 1 }
                // "in_pin:none" declares that the plugin has no audio inputs.
                if line.lowercased().replacingOccurrences(of: " ", with: "") == "in_pin:none" { noAudioInputs = true }
                continue
            }
            // Ignore line comments ("//"); a single "/" is division.
            let code = line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line
            let lower = code.lowercased()
            if !touchesAudio, containsAudioAccess(lower) { touchesAudio = true }
            if !readsAudio, containsAudioRead(lower) { readsAudio = true }
            if !usesMIDI, lower.contains("midirecv") || lower.contains("midisend") || lower.contains("midisyx") { usesMIDI = true }
        }
        let isMIDIOnly = usesMIDI && !touchesAudio
        let instrumentTags: Set<String> = ["synth", "synthesis", "synthesizer", "instrument", "generator", "sampler"]
        let taggedInstrument = header.tags.contains { instrumentTags.contains($0.lowercased()) }
        // Writes audio but never reads the input (e.g. "spl0 = osc"), or has no inputs at all.
        let isInstrument = !isMIDIOnly && (taggedInstrument || noAudioInputs || (touchesAudio && !readsAudio))
        return JSFXFileInfo(name: header.name, tags: header.tags, visibleSliderCount: visibleSliders,
                            hasGraphics: hasGraphics, isMIDIOnly: isMIDIOnly, isInstrument: isInstrument)
    }

    /// Whether code *reads* an audio sample: `spl0` used in an expression or with a compound
    /// assignment (`spl0 *= g`), not just assigned (`spl0 = osc`).
    static func containsAudioRead(_ code: String) -> Bool {
        let chars = Array(code)
        var i = 0
        while i + 3 <= chars.count {
            defer { i += 1 }
            guard chars[i] == "s", chars[i + 1] == "p", chars[i + 2] == "l" else { continue }
            if i > 0 {
                let b = chars[i - 1]
                if b.isLetter || b.isNumber || b == "_" || b == "." { continue }
            }
            var end = i + 3
            if end < chars.count, chars[end].isNumber {
                while end < chars.count, chars[end].isNumber { end += 1 }
            } else if end < chars.count, chars[end] == "(" {
                var depth = 0
                while end < chars.count {
                    if chars[end] == "(" { depth += 1 }
                    if chars[end] == ")" { depth -= 1; if depth == 0 { end += 1; break } }
                    end += 1
                }
            } else {
                continue // e.g. "splitter"
            }
            var j = end
            while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
            // Plain assignment ("=" but not "==") only writes; anything else reads.
            let isPlainAssignment = j < chars.count && chars[j] == "=" && !(j + 1 < chars.count && chars[j + 1] == "=")
            if !isPlainAssignment { return true }
        }
        return false
    }

    /// `sliderN:…` with a name not starting with "-" and not a file slider (`sliderN:/path:…`).
    static func isVisibleSliderDeclaration(_ line: String) -> Bool {
        let lower = line.lowercased()
        guard lower.hasPrefix("slider"), let colon = line.firstIndex(of: ":") else { return false }
        let number = line[line.index(line.startIndex, offsetBy: 6)..<colon]
        guard !number.isEmpty, number.allSatisfy(\.isNumber) else { return false }
        let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        // Range syntax: "default<min,max,step>Name" (optionally "var=default<…>Name").
        if let close = rest.lastIndex(of: ">"), rest.contains("<") {
            let name = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return !name.hasPrefix("-")
        }
        // Without a range it is a file slider ("/path:default:Name").
        return false
    }

    /// Whether code reads or writes audio samples (`spl0`, `spl12`, `spl(i)`).
    static func containsAudioAccess(_ code: String) -> Bool {
        var search = code[...]
        while let range = search.range(of: "spl") {
            let before = range.lowerBound == code.startIndex ? nil : code[code.index(before: range.lowerBound)]
            let after = range.upperBound < code.endIndex ? code[range.upperBound] : nil
            let startsWord = before.map { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ".") } ?? true
            if startsWord, let after, after.isNumber || after == "(" { return true }
            search = code[range.upperBound...]
        }
        return false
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
                guard !seen.contains(path), let text = readText(resolved), let parsed = analyze(text) else { continue }
                seen.insert(path)
                let parent = resolved.deletingLastPathComponent().path
                let relative = parent.hasPrefix(root.path)
                    ? parent.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    : ""
                result.append(JSFXPluginEntry(path: path, name: parsed.name, folder: relative, tags: parsed.tags,
                                              visibleSliderCount: parsed.visibleSliderCount,
                                              hasGraphics: parsed.hasGraphics, isMIDIOnly: parsed.isMIDIOnly,
                                              isInstrument: parsed.isInstrument))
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

    private static func readText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        // Binary files contain NUL bytes; JSFX sources don't.
        guard !data.prefix(headerBytes).contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// All categories (lowercase tags) with the number of plugins in each, most common first.
    public static func categories(of entries: [JSFXPluginEntry]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in entries {
            for category in Set(entry.categories) { counts[category, default: 0] += 1 }
        }
        return counts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// All folders with the number of plugins in each, alphabetically ("" = top level).
    public static func folders(of entries: [JSFXPluginEntry]) -> [(name: String, count: Int)] {
        Dictionary(grouping: entries, by: \.folder)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
