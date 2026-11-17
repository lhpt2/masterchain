import Foundation

/// What an effect slot does.
///
/// New effect types (e.g. JSFX plugins) are added as further cases.
public enum EffectKind: Codable, Equatable, Sendable {
    /// The built-in 10-band graphic EQ with the settings of an `EQProfile`.
    case eq(profileID: UUID)
    /// A JSFX plugin file. `sliders` holds the values the user changed (slider index → value);
    /// sliders without an entry keep the plugin's default.
    case jsfx(path: String, sliders: [Int: Double])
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

    public var jsfxPath: String? {
        if case .jsfx(let path, _) = kind { return path }
        return nil
    }
}

/// A slider of a JSFX plugin, as declared in its source (`sliderN:default<min,max,step>Name`).
public struct JSFXSlider: Equatable, Sendable, Identifiable {
    public var index: Int
    public var name: String
    public var defaultValue: Double
    public var min: Double
    public var max: Double
    /// Step size; 0 = continuous.
    public var step: Double
    /// Names of the choices for enum sliders (`{A,B,C}`), otherwise empty.
    public var choices: [String]
    /// Sliders whose name starts with "-" are hidden in REAPER's UI.
    public var isVisible: Bool

    public var id: Int { index }

    public init(index: Int, name: String, defaultValue: Double, min: Double, max: Double,
                step: Double, choices: [String] = [], isVisible: Bool = true) {
        self.index = index
        self.name = name
        self.defaultValue = defaultValue
        self.min = min
        self.max = max
        self.step = step
        self.choices = choices
        self.isVisible = isVisible
    }

    /// Clamps to the slider range and snaps to its step (relative to `min`).
    public func constrain(_ value: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        let lo = Swift.min(min, max), hi = Swift.max(min, max)
        var v = Swift.min(Swift.max(value, lo), hi)
        if step > 0 {
            v = lo + ((v - lo) / step).rounded() * step
            v = Swift.min(v, hi)
        }
        return v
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
            // Kept even if the file is missing right now (e.g. external drive not mounted);
            // the app shows an error and passes the audio through.
            case .jsfx: return true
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
        guard let data, let saved = try? JSONDecoder().decode([[EffectSlot]].self, from: data) else { return nil }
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
