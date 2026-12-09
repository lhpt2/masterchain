import Foundation

/// Any JSON value, for parts of files whose content the app doesn't type (a scene's settings).
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = try .object(c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case let .bool(b): try c.encode(b)
        case let .number(n): try c.encode(n)
        case let .string(s): try c.encode(s)
        case let .array(a): try c.encode(a)
        case let .object(o): try c.encode(o)
        }
    }

    /// From plain values (as JSONSerialization makes them); nil if one isn't JSON.
    public init?(plain value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let array = try? JSONDecoder().decode([JSONValue].self, from: data), let first = array.first else { return nil }
        self = first
    }

    /// As plain values (dictionaries, arrays, strings, numbers, booleans, NSNull).
    public var plain: Any {
        switch self {
        case .null: NSNull()
        case let .bool(b): b
        case let .number(n): n == n.rounded() && abs(n) < 1e15 ? Int(n) as Any : n
        case let .string(s): s
        case let .array(a): a.map(\.plain)
        case let .object(o): o.mapValues(\.plain)
        }
    }
}
