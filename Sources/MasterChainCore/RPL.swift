import Foundation
import MasterChainRust

/// REAPER's preset library format (`.rpl`), for presets that are just slider values – like the
/// built-in EQ's. Read and written by the Rust foundation (`masterchain_core::rpl`, the same as on
/// Linux), the way ysfx (and REAPER) write it; here are only the values.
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

    /// Parses a preset library; `nil` if the text isn't one.
    public static func parse(_ text: String) -> Bank? {
        guard let values = taken(mc_rpl_parse(text)) else { return nil }
        return decode(values)
    }

    public static func serialize(_ bank: Bank) -> String {
        taken(mc_rpl_serialize(encode(bank))) ?? ""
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

    // MARK: The values as they cross to Rust (see mc_rpl_parse in masterchain.h)

    /// A string the Rust foundation returned, freed.
    private static func taken(_ text: UnsafeMutablePointer<CChar>?) -> String? {
        guard let text else { return nil }
        defer { mc_string_free(text) }
        return String(cString: text)
    }

    /// One line each: the library's name, then per preset its sliders (`index=value`), a tab,
    /// its name.
    static func encode(_ bank: Bank) -> String {
        func oneLine(_ text: String) -> String {
            String(text.map { $0 == "\t" || $0.isNewline ? " " : $0 })
        }
        var lines = [oneLine(bank.name)]
        for preset in bank.presets {
            let sliders = preset.sliders.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            lines.append(sliders.joined(separator: " ") + "\t" + oneLine(preset.name))
        }
        return lines.joined(separator: "\n")
    }

    static func decode(_ text: String) -> Bank? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let name = lines.first else { return nil }
        var bank = Bank(name: String(name))
        for line in lines.dropFirst() {
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            var sliders: [Int: Double] = [:]
            for field in line[..<tab].split(separator: " ") {
                let parts = field.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, let index = Int(parts[0]), let value = Double(parts[1]) else { return nil }
                sliders[index] = value
            }
            bank.presets.append(Preset(name: String(line[line.index(after: tab)...]), sliders: sliders))
        }
        return bank
    }
}
