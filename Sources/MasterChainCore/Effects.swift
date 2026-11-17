import Foundation

/// What an effect slot does.
///
/// New effect types (e.g. JSFX plugins) are added as further cases.
public enum EffectKind: Codable, Equatable, Sendable {
    /// The built-in 10-band graphic EQ with the settings of an `EQProfile`.
    case eq(profileID: UUID)
}

/// One effect in a pair's chain. Effects run in chain order, after routing.
public struct EffectSlot: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: EffectKind
    /// A bypassed effect stays in the chain but is skipped.
    public var bypassed: Bool
    /// Gain staging: gain in dB before the effect …
    public var inputGain: Double
    /// … and after it.
    public var outputGain: Double

    public static let gainRange: ClosedRange<Double> = -24...24

    public init(id: UUID = UUID(), kind: EffectKind, bypassed: Bool = false,
                inputGain: Double = 0, outputGain: Double = 0) {
        self.id = id
        self.kind = kind
        self.bypassed = bypassed
        self.inputGain = inputGain
        self.outputGain = outputGain
    }

    private enum CodingKeys: String, CodingKey { case id, kind, bypassed, inputGain, outputGain }

    /// Slots saved before gain staging existed load with 0 dB.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(EffectKind.self, forKey: .kind)
        bypassed = try c.decodeIfPresent(Bool.self, forKey: .bypassed) ?? false
        inputGain = try c.decodeIfPresent(Double.self, forKey: .inputGain) ?? 0
        outputGain = try c.decodeIfPresent(Double.self, forKey: .outputGain) ?? 0
    }

    public var eqProfileID: UUID? {
        if case .eq(let id) = kind { return id }
        return nil
    }
}

public enum EffectChain {
    public static let maxSlotsPerPair = 8

    /// Moves the slot at `index` one position up (`-1`) or down (`+1`). Out-of-range moves do nothing.
    public static func move(_ chain: [EffectSlot], index: Int, by offset: Int) -> [EffectSlot] {
        let target = index + offset
        guard chain.indices.contains(index), chain.indices.contains(target) else { return chain }
        var result = chain
        result.swapAt(index, target)
        return result
    }

    /// Removes EQ slots whose profile no longer exists and limits the chain length.
    public static func sanitize(_ chain: [EffectSlot], validProfileIDs: Set<UUID>) -> [EffectSlot] {
        Array(chain.filter { slot in
            switch slot.kind {
            case .eq(let id): return validProfileIDs.contains(id)
            }
        }.prefix(maxSlotsPerPair))
    }
}

public enum EffectStorage {
    public static func encode(_ chains: [[EffectSlot]]) -> Data? {
        try? JSONEncoder().encode(chains)
    }

    /// Chains per output pair, resized to `pairCount` and sanitized.
    public static func decode(_ data: Data?, pairCount: Int, validProfileIDs: Set<UUID>) -> [[EffectSlot]]? {
        guard let data, let lossy = try? JSONDecoder().decode([[LossySlot]].self, from: data) else { return nil }
        let saved = lossy.map { $0.compactMap(\.slot) }
        return (0..<max(0, pairCount)).map { pair in
            pair < saved.count ? EffectChain.sanitize(saved[pair], validProfileIDs: validProfileIDs) : []
        }
    }

    /// Converts the older "one EQ profile per pair" setting into chains with a single EQ slot.
    public static func migrate(eqAssignments: [String]?, pairCount: Int, validProfileIDs: Set<UUID>) -> [[EffectSlot]] {
        EQStorage.decodeAssignments(eqAssignments, pairCount: pairCount, validIDs: validProfileIDs)
            .map { id in id.map { [EffectSlot(kind: .eq(profileID: $0))] } ?? [] }
    }
}

/// Decodes a slot, or `nil` for effect types this version doesn't know (e.g. chains saved
/// by a build with JSFX support), so one unknown slot doesn't discard the whole chain.
private struct LossySlot: Decodable {
    let slot: EffectSlot?

    init(from decoder: Decoder) throws {
        slot = try? EffectSlot(from: decoder)
    }
}

/// Level meter math (peak meters with a smooth fall).
public enum LevelMeter {
    /// Peak of a block of samples.
    public static func peak(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        var p: Float = 0
        for i in 0..<count { p = Swift.max(p, abs(samples[i])) }
        return p
    }

    /// Holds the new peak, or lets the old one fall by 20 dB per second (`seconds` = block length).
    public static func decayed(previous: Float, newPeak: Float, seconds: Double) -> Float {
        let fall = Float(pow(10, -20 * seconds / 20)) // -20 dB/s
        return Swift.max(newPeak, previous * fall)
    }

    /// dBFS of a linear level, limited to `floor`.
    public static func decibels(_ level: Float, floor: Double = -60) -> Double {
        level > 0 ? Swift.max(20 * log10(Double(level)), floor) : floor
    }

    /// Position 0…1 on a meter from `floor` dB to `ceiling` dB.
    public static func meterPosition(_ level: Float, floor: Double = -60, ceiling: Double = 6) -> Double {
        let db = decibels(level, floor: floor)
        return Swift.min(Swift.max((db - floor) / (ceiling - floor), 0), 1)
    }
}
