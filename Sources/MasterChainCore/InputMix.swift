import Foundation

/// An input mix: running applications (captured on their own, taken out of the Mac's normal
/// output) and inputs of the interface, mixed with their own levels, through the mix's own
/// effect chain. A mix plays on output pairs of the interface directly, or as a source in the
/// routing ("Mix 1 L/R"), through a pair's chain like the Mac's stereo mix.
public struct InputMix: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var sources: [MixSource]
    /// Volume after the chain, in dB.
    public var volumeDB: Double
    public var muted: Bool
    /// Output pairs (0 = 1/2) the mix is added to, after their chains.
    public var outputPairs: [Int]
    /// The mix's effect chain (EQ settings by `eqProfileID`, like a pair's chain).
    public var effects: [EffectSlot]
    /// The whole chain bypassed (its effects stay loaded).
    public var bypassed: Bool

    public static let volumeRange: ClosedRange<Double> = -60...12
    /// The most sources per mix and mixes (as the engine runs them).
    public static let maxSources = 32
    public static let maxMixes = 16

    public init(id: UUID = UUID(), name: String, sources: [MixSource] = [], volumeDB: Double = 0, muted: Bool = false,
                outputPairs: [Int] = [], effects: [EffectSlot] = [], bypassed: Bool = false) {
        self.id = id
        self.name = name
        self.sources = sources
        self.volumeDB = volumeDB
        self.muted = muted
        self.outputPairs = outputPairs
        self.effects = effects
        self.bypassed = bypassed
    }

    /// Linear gain of the whole mix.
    public var gain: Float {
        muted ? 0 : GraphicEQ.decibelsToGain(min(max(volumeDB, Self.volumeRange.lowerBound), Self.volumeRange.upperBound))
    }

    /// Output pairs as the engine takes them: bit n for pair n.
    public var outputPairMask: UInt64 {
        outputPairs.filter { (0..<64).contains($0) }.reduce(0) { $0 | (UInt64(1) << UInt64($1)) }
    }

    /// The applications (bundle IDs) the mix takes, in order.
    public var appBundleIDs: [String] {
        sources.compactMap { if case .app(let id, _) = $0.kind { return id } else { return nil } }
    }

    // Fields added later are optional when decoding.
    private enum CodingKeys: String, CodingKey {
        case id, name, sources, volumeDB, muted, outputPairs, effects, bypassed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        sources = try c.decodeIfPresent([MixSource].self, forKey: .sources) ?? []
        volumeDB = try c.decodeIfPresent(Double.self, forKey: .volumeDB) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        outputPairs = try c.decodeIfPresent([Int].self, forKey: .outputPairs) ?? []
        effects = try c.decodeIfPresent([EffectSlot].self, forKey: .effects) ?? []
        bypassed = try c.decodeIfPresent(Bool.self, forKey: .bypassed) ?? false
    }
}

/// A source of an input mix.
public struct MixSource: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Hashable, Sendable {
        /// A running application, by bundle ID (with its helper processes); `name` for display.
        case app(bundleID: String, name: String)
        /// An input channel of the interface (0-based), mono.
        case input(channel: Int)
        /// Two input channels of the interface, from `firstChannel` on (0-based), stereo.
        case inputPair(firstChannel: Int)
    }

    public var id: UUID
    public var kind: Kind
    /// Level in dB.
    public var gainDB: Double
    /// -1 (left) … 1 (right); for stereo sources the balance.
    public var pan: Double
    public var muted: Bool

    public static let gainRange: ClosedRange<Double> = -60...12

    public init(id: UUID = UUID(), kind: Kind, gainDB: Double = 0, pan: Double = 0, muted: Bool = false) {
        self.id = id
        self.kind = kind
        self.gainDB = gainDB
        self.pan = pan
        self.muted = muted
    }

    /// Linear gains to the mix's left and right: the level, and the pan as a balance (the
    /// middle leaves both sides at the level, turning to one side lowers the other).
    public var channelGains: (left: Float, right: Float) {
        guard !muted else { return (0, 0) }
        let level = GraphicEQ.decibelsToGain(min(max(gainDB, Self.gainRange.lowerBound), Self.gainRange.upperBound))
        let pan = Float(min(max(self.pan, -1), 1))
        return (level * min(1, 1 - pan), level * min(1, 1 + pan))
    }

    /// The application's bundle ID, if this is one.
    public var bundleID: String? {
        if case .app(let id, _) = kind { return id }
        return nil
    }
}

public enum InputMixStorage {
    public static func encode(_ mixes: [InputMix]) -> Data? {
        try? JSONEncoder().encode(mixes)
    }

    public static func decode(_ data: Data?) -> [InputMix] {
        guard let data, let mixes = try? JSONDecoder().decode([InputMix].self, from: data) else { return [] }
        return Array(mixes.prefix(InputMix.maxMixes))
    }

    /// The applications all mixes take (each once, in order of first use): the ones captured
    /// on their own. Their index here is the engine's application index.
    public static func capturedApps(_ mixes: [InputMix]) -> [String] {
        var seen = Set<String>()
        return mixes.flatMap(\.appBundleIDs).filter { seen.insert($0).inserted }
    }

    /// Whether a process (its bundle ID) belongs to an application: the app itself or one of
    /// its helpers (bundle IDs below the app's, e.g. com.google.Chrome.helper).
    public static func process(_ processBundleID: String, belongsTo appBundleID: String) -> Bool {
        processBundleID == appBundleID || processBundleID.hasPrefix(appBundleID + ".")
    }
}
