import Foundation

/// REAPER's preset library format (`.rpl`), for presets that are just slider values – like the
/// built-in EQ's. Written the way ysfx (and REAPER) write it, so REAPER can import the files
/// and the JSFX preset code reads them too.
///
///     <REAPER_PRESET_LIBRARY `JS: name`
///       <PRESET `Preset name`
///         base64( "v0 v1 - v3 … (64 values) name (192 more values)" NUL serialized-data )
///       >
///     >
public enum RPL {
    public struct Preset: Equatable, Sendable {
        public var name: String
        /// Slider index (0-based) → value.
        public var sliders: [Int: Double]

        public init(name: String, sliders: [Int: Double]) {
            self.name = name
            self.sliders = sliders
        }
    }

    public struct Bank: Equatable, Sendable {
        public var name: String
        public var presets: [Preset]

        public init(name: String, presets: [Preset] = []) {
            self.name = name
            self.presets = presets
        }

        /// Adds a preset, or replaces the one with the same name (keeping its place).
        public mutating func set(_ preset: Preset) {
            if let index = presets.firstIndex(where: { $0.name == preset.name }) {
                presets[index] = preset
            } else {
                presets.append(preset)
            }
        }

        public mutating func remove(named name: String) {
            presets.removeAll { $0.name == name }
        }
    }

    static let maxSliders = 256

    // MARK: Reading

    /// Parses a preset library; `nil` if the text isn't one.
    public static func parse(_ text: String) -> Bank? {
        let tokens = tokenize(text)
        guard tokens.first == "<REAPER_PRESET_LIBRARY", tokens.count >= 2 else { return nil }
        var bank = Bank(name: tokens[1])
        var i = 2
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            guard token == "<PRESET", i < tokens.count else { continue }
            let name = tokens[i]
            i += 1
            var base64 = ""
            while i < tokens.count, tokens[i] != ">" {
                base64 += tokens[i]
                i += 1
            }
            i += 1 // ">"
            bank.presets.append(Preset(name: name, sliders: sliders(fromBlob: decodeBase64(base64))))
        }
        return bank
    }

    /// Slider values from a preset's data: the text before the first NUL byte.
    static func sliders(fromBlob blob: [UInt8]) -> [Int: Double] {
        let textBytes = blob.prefix { $0 != 0 }
        let fields = tokenize(String(decoding: textBytes, as: UTF8.self))
        var sliders: [Int: Double] = [:]
        // Fields 0–63: sliders 1–64; field 64: the name again; then sliders 65–256.
        for (position, field) in fields.enumerated() where position != 64 {
            let index = position < 64 ? position : position - 1
            guard index < maxSliders, field != "-", let value = Double(field) else { continue }
            sliders[index] = value
        }
        return sliders
    }

    /// Splits like WDL's LineParser: whitespace separates, and a token may be quoted with
    /// `"`, `'` or `` ` `` to contain spaces.
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var inToken = false
        for c in text {
            if let q = quote {
                if c == q {
                    quote = nil
                    tokens.append(current)
                    current = ""
                    inToken = false
                } else {
                    current.append(c)
                }
            } else if c.isWhitespace {
                if inToken {
                    tokens.append(current)
                    current = ""
                    inToken = false
                }
            } else if !inToken, c == "\"" || c == "'" || c == "`" {
                quote = c
                inToken = true
            } else {
                current.append(c)
                inToken = true
            }
        }
        if inToken { tokens.append(current) }
        return tokens
    }

    private static func decodeBase64(_ text: String) -> [UInt8] {
        var padded = text
        while padded.count % 4 != 0 { padded += "=" }
        return Data(base64Encoded: padded).map { [UInt8]($0) } ?? []
    }

    // MARK: Writing

    public static func serialize(_ bank: Bank) -> String {
        var text = "<REAPER_PRESET_LIBRARY \(escape(bank.name))\n"
        for preset in bank.presets {
            text += "  <PRESET `\(preset.name.replacingOccurrences(of: "`", with: "'"))`\n"
            let encoded = Data(blob(for: preset)).base64EncodedString()
            var start = encoded.startIndex
            while start < encoded.endIndex {
                let end = encoded.index(start, offsetBy: 128, limitedBy: encoded.endIndex) ?? encoded.endIndex
                text += "    " + encoded[start..<end] + "\n"
                start = end
            }
            text += "  >\n"
        }
        return text + ">\n"
    }

    static func blob(for preset: Preset) -> [UInt8] {
        var fields: [String] = []
        for index in 0..<maxSliders {
            if index == 64 { fields.append(escape(preset.name)) }
            fields.append(preset.sliders[index].map(number) ?? "-")
        }
        return Array(fields.joined(separator: " ").utf8) + [0]
    }

    /// A number the way ysfx writes it: plain decimal, trailing zeros removed.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// Quotes a token if it contains spaces or quotes, like ysfx's `escapeString`.
    static func escape(_ text: String) -> String {
        let hasDouble = text.contains("\""), hasSingle = text.contains("'")
        let hasBacktick = text.contains("`"), hasSpace = text.contains(" ")
        if !hasDouble && !hasSingle && !hasBacktick && !hasSpace && !text.isEmpty { return text }
        if !hasDouble { return "\"\(text)\"" }
        if !hasSingle { return "'\(text)'" }
        if !hasBacktick { return "`\(text)`" }
        return "`" + text.replacingOccurrences(of: "`", with: "'") + "`"
    }

    // MARK: Files

    /// Reads a preset library file; `nil` if it doesn't exist or isn't one.
    public static func load(_ url: URL) -> Bank? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(String(decoding: data, as: UTF8.self))
    }

    public static func save(_ bank: Bank, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(serialize(bank).utf8).write(to: url, options: .atomic)
    }
}
