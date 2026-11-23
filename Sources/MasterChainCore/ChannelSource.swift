import Foundation

/// What gets played on an output channel: a side of the Mac's stereo mix (or both), or one
/// input channel of the audio device (mono).
///
/// Stored as a number (in settings and scenes): 0 off, 1 L, 2 R, 3 L+R, and from 64 on the
/// device's inputs (64 = input 1). Versions that don't know a number play nothing there.
public struct ChannelSource: RawRepresentable, Hashable, Identifiable, Sendable {
    public let rawValue: UInt8

    public init?(rawValue: UInt8) {
        guard rawValue <= 3 || rawValue >= Self.firstInput else { return nil }
        self.rawValue = rawValue
    }

    private init(raw: UInt8) { rawValue = raw }

    public static let off = ChannelSource(raw: 0)
    public static let left = ChannelSource(raw: 1)
    public static let right = ChannelSource(raw: 2)
    public static let mono = ChannelSource(raw: 3)

    /// The sources from the Mac's stereo mix (the segmented choice in the routing).
    public static let allCases: [ChannelSource] = [.off, .left, .right, .mono]

    static let firstInput: UInt8 = 64
    /// How many input channels can be chosen.
    public static let maxInputs = Int(UInt8.max - firstInput) + 1

    /// Input channel `index` of the audio device (0-based), as a mono source.
    public static func input(_ index: Int) -> ChannelSource {
        ChannelSource(raw: firstInput + UInt8(clamping: max(0, min(index, maxInputs - 1))))
    }

    /// The input channel (0-based), if this is one.
    public var inputIndex: Int? {
        rawValue >= Self.firstInput ? Int(rawValue - Self.firstInput) : nil
    }

    public var id: UInt8 { rawValue }

    public var label: String {
        if let inputIndex { return "In \(inputIndex + 1)" }
        switch rawValue {
        case 1: return "L"
        case 2: return "R"
        case 3: return "L+R"
        default: return "Off"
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
