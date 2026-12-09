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

    public var id: String {
        path
    }

    /// Can only be operated through its own graphics.
    public var needsGraphics: Bool {
        hasGraphics && visibleSliderCount == 0
    }

    /// Processes the incoming audio – the kind of plugin that makes sense in MasterChain.
    public var isAudioEffect: Bool {
        !isMIDIOnly && !isInstrument
    }

    /// Tags in lowercase, for grouping (e.g. "Dynamics" and "dynamics" are one category).
    public var categories: [String] {
        tags.map { $0.lowercased() }
    }

    public init(path: String, name: String, folder: String, tags: [String] = [],
                visibleSliderCount: Int = 1, hasGraphics: Bool = false, isMIDIOnly: Bool = false,
                isInstrument: Bool = false)
    {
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

/// JSFX plugins in folders, the way REAPER lists its Effects folder. Finding them (and telling
/// what each is without compiling it) is the Rust foundation's (`mc_jsfx_scan`, shared with the
/// Linux app); here: its result read, and the lists the browser shows.
public enum JSFXScanner {
    /// REAPER's default Effects folder on macOS.
    public static func reaperEffectsFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        home.appendingPathComponent("Library/Application Support/REAPER/Effects").path
    }

    /// The Rust foundation's scan result (`mc_jsfx_scan`): one line per plugin, fields
    /// separated by tabs – path, name, folder, tags (separated by spaces), visible sliders, then
    /// 0/1 for graphics, MIDI only, instrument. Sorted by folder and name.
    public static func entries(fromScan text: String) -> [JSFXPluginEntry] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8, !fields[0].isEmpty else { return nil }
            return JSFXPluginEntry(path: fields[0], name: fields[1], folder: fields[2],
                                   tags: fields[3].split(separator: " ").map(String.init),
                                   visibleSliderCount: Int(fields[4]) ?? 0, hasGraphics: fields[5] == "1",
                                   isMIDIOnly: fields[6] == "1", isInstrument: fields[7] == "1")
        }
        .sorted {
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

    /// All categories (lowercase tags) with the number of plugins in each, most common first.
    public static func categories(of entries: [JSFXPluginEntry]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in entries {
            for category in Set(entry.categories) {
                counts[category, default: 0] += 1
            }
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
