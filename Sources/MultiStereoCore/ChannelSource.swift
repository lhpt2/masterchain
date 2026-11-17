import Foundation

/// What gets played on an output channel.
public enum ChannelSource: UInt8, CaseIterable, Identifiable, Sendable {
    case off = 0, left = 1, right = 2, mono = 3

    public var id: UInt8 { rawValue }

    public var label: String {
        switch self {
        case .off: "Off"
        case .left: "L"
        case .right: "R"
        case .mono: "L+R"
        }
    }
}

/// Routing presets and (de)serialization. Pure functions so they are testable.
public enum RoutingPreset: CaseIterable, Sendable {
    /// L/R on all pairs: 1=L, 2=R, 3=L, 4=R, …
    case stereoAllPairs
    /// Only 1/2, everything else off.
    case firstPairOnly
    /// Mono sum (L+R) on all outputs.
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

    /// Adapts saved routing to the current channel count.
    /// Missing or invalid entries become `.off`, surplus entries are dropped.
    /// Without saved routing, `stereoAllPairs` is used.
    public static func decode(_ saved: [Int]?, channelCount: Int) -> [ChannelSource] {
        guard let saved else { return RoutingPreset.stereoAllPairs.routes(channelCount: channelCount) }
        return (0..<max(0, channelCount)).map { i in
            guard i < saved.count, let value = UInt8(exactly: saved[i]) else { return .off }
            return ChannelSource(rawValue: value) ?? .off
        }
    }
}

/// Display name of an output channel (1-based).
/// `fallback` produces the name when the driver reports none (the app passes a localized one).
public func channelDisplayName(channel: Int,
                               driverName: String?,
                               fallback: (Int) -> String = { "Output \($0)" }) -> String {
    let trimmed = driverName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? fallback(channel) : "\(channel): \(trimmed)"
}
