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

    public init(id: UUID = UUID(), kind: EffectKind, bypassed: Bool = false) {
        self.id = id
        self.kind = kind
        self.bypassed = bypassed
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
