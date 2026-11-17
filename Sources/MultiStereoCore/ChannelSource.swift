import Foundation

/// Was auf einem Ausgangskanal landet.
public enum ChannelSource: UInt8, CaseIterable, Identifiable, Sendable {
    case off = 0, left = 1, right = 2, mono = 3

    public var id: UInt8 { rawValue }

    public var label: String {
        switch self {
        case .off: "Aus"
        case .left: "L"
        case .right: "R"
        case .mono: "L+R"
        }
    }
}

/// Routing-Vorlagen und (De-)Serialisierung. Reine Funktionen, damit sie testbar sind.
public enum RoutingPreset: CaseIterable, Sendable {
    /// L/R auf alle Paare: 1=L, 2=R, 3=L, 4=R, …
    case stereoAllPairs
    /// Nur 1/2, alles andere aus.
    case firstPairOnly
    /// Mono-Summe (L+R) auf alle Ausgänge.
    case monoAll
    case allOff

    public func routes(channelCount: Int) -> [ChannelSource] {
        let count = max(0, channelCount)
        switch self {
        case .stereoAllPairs: return (0..<count).map { $0 % 2 == 0 ? .left : .right }
        case .firstPairOnly: return (0..<count).map { $0 == 0 ? .left : ($0 == 1 ? .right : .off) }
        case .monoAll: return Array(repeating: .mono, count: count)
        case .allOff: return Array(repeating: .off, count: count)
        }
    }
}

public enum RoutingStorage {
    public static func encode(_ routes: [ChannelSource]) -> [Int] {
        routes.map { Int($0.rawValue) }
    }

    /// Passt gespeichertes Routing an die aktuelle Kanalzahl an.
    /// Fehlende oder ungültige Einträge werden zu `.off`, überzählige verworfen.
    /// Ohne gespeichertes Routing gilt `stereoAllPairs`.
    public static func decode(_ saved: [Int]?, channelCount: Int) -> [ChannelSource] {
        guard let saved else { return RoutingPreset.stereoAllPairs.routes(channelCount: channelCount) }
        return (0..<max(0, channelCount)).map { i in
            guard i < saved.count, let value = UInt8(exactly: saved[i]) else { return .off }
            return ChannelSource(rawValue: value) ?? .off
        }
    }
}

/// Anzeigename eines Ausgangskanals (1-basiert).
public func channelDisplayName(channel: Int, driverName: String?) -> String {
    let trimmed = driverName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? "Ausgang \(channel)" : "\(channel): \(trimmed)"
}
