import Foundation
import MasterChainRust

/// MasterChain's files are CSON (readable, with comments; the same on Linux). The values keep
/// their `Codable` types: they cross to the Rust foundation as JSON, which writes and reads the
/// CSON (`masterchain_core::json`). Reading takes JSON too (files of earlier versions).
public enum CSON {
    public enum Failure: Error { case notCSON }

    /// A value as a CSON file's text; `updating` the file as it is: its comments and layout
    /// stay, only what differs changes.
    public static func text<T: Encodable>(_ value: T, updating original: String? = nil) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try text(json: String(decoding: try encoder.encode(value), as: UTF8.self), updating: original)
    }

    /// JSON text as a CSON file's text (see `text(_:updating:)`).
    public static func text(json: String, updating original: String? = nil) throws -> String {
        guard let cson = mc_cson_update(original, json) else { throw Failure.notCSON }
        defer { mc_string_free(cson) }
        return String(cString: cson)
    }

    /// A value from a CSON (or JSON) file's text, as plain values (dictionaries, arrays,
    /// strings, numbers, booleans).
    public static func object(from text: String) -> Any? {
        guard let json = mc_cson_to_json(text) else { return nil }
        defer { mc_string_free(json) }
        return try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8), options: [.fragmentsAllowed])
    }

    /// A value from a CSON (or JSON) file's contents.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let json = mc_cson_to_json(String(decoding: data, as: UTF8.self)) else { throw Failure.notCSON }
        defer { mc_string_free(json) }
        return try JSONDecoder().decode(type, from: Data(String(cString: json).utf8))
    }
}
