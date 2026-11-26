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
    /// An Audio Unit effect (AUv2 or AUv3). `state` is its full state (a property list), as
    /// last saved; `nil` for the plugin's defaults.
    case audioUnit(AUComponent, state: Data?)
    /// A CLAP effect, by its plugin ID (`name` for display). `params` holds parameter values by
    /// parameter ID, `state` its whole state (CLAP state extension) as last saved. The same
    /// format as the Linux version's (`{"clap": {"id", "name", "params", "state"}}`).
    case clap(id: String, name: String, params: [Int: Double], state: Data?)
}

/// Identifies an Audio Unit: its component description and, for display, its names.
public struct AUComponent: Codable, Equatable, Hashable, Sendable {
    public var type: UInt32
    public var subtype: UInt32
    public var manufacturer: UInt32
    public var name: String
    public var manufacturerName: String

    public init(type: UInt32, subtype: UInt32, manufacturer: UInt32, name: String, manufacturerName: String) {
        self.type = type
        self.subtype = subtype
        self.manufacturer = manufacturer
        self.name = name
        self.manufacturerName = manufacturerName
    }

    /// Same plugin, whatever the names say.
    public func isSamePlugin(as other: AUComponent) -> Bool {
        type == other.type && subtype == other.subtype && manufacturer == other.manufacturer
    }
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
    /// Dry/wet: how much of the effect is in the result, 0 (only the dry input) … 1 (only the
    /// effect), before the output gain.
    public var wet: Double
    /// A JSFX plugin's own saved data (`@serialize`, where plugins like ReEQ keep their settings);
    /// nil for others and for plugins without any.
    public var jsfxData: Data?

    public static let gainRange: ClosedRange<Double> = -24...24

    public init(id: UUID = UUID(), kind: EffectKind, bypassed: Bool = false,
                inputGain: Double = 0, outputGain: Double = 0, wet: Double = 1) {
        self.id = id
        self.kind = kind
        self.bypassed = bypassed
        self.inputGain = inputGain
        self.outputGain = outputGain
        self.wet = wet
    }

    private enum CodingKeys: String, CodingKey { case id, kind, bypassed, inputGain, outputGain, wet, jsfxData }

    /// Slots saved before gain staging existed load with 0 dB.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(EffectKind.self, forKey: .kind)
        bypassed = try c.decodeIfPresent(Bool.self, forKey: .bypassed) ?? false
        inputGain = try c.decodeIfPresent(Double.self, forKey: .inputGain) ?? 0
        outputGain = try c.decodeIfPresent(Double.self, forKey: .outputGain) ?? 0
        wet = min(max(try c.decodeIfPresent(Double.self, forKey: .wet) ?? 1, 0), 1)
        jsfxData = try c.decodeIfPresent(Data.self, forKey: .jsfxData)
    }

    public var eqProfileID: UUID? {
        if case .eq(let id) = kind { return id }
        return nil
    }

    public var audioUnit: AUComponent? {
        if case .audioUnit(let component, _) = kind { return component }
        return nil
    }

    public var jsfxPath: String? {
        if case .jsfx(let path, _) = kind { return path }
        return nil
    }

    /// The CLAP plugin ID of a CLAP effect.
    public var clapID: String? {
        if case .clap(let id, _, _, _) = kind { return id }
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

    /// Every EQ has its own settings, stored as the profile with the slot's own ID. Older
    /// versions let EQs share named profiles: an EQ slot pointing at another profile gets a copy
    /// of it under its own ID. Returns the updated chains and the profiles to add.
    public static func ownEQSettings(_ chains: [[EffectSlot]], profiles: [EQProfile]) -> (chains: [[EffectSlot]], added: [EQProfile]) {
        let byID = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var added: [EQProfile] = []
        let updated = chains.map { chain in
            chain.map { slot -> EffectSlot in
                guard case .eq(let profileID) = slot.kind, profileID != slot.id,
                      var copy = byID[profileID] else { return slot }
                var owned = slot
                if byID[slot.id] == nil {
                    copy.id = slot.id
                    added.append(copy)
                }
                owned.kind = .eq(profileID: slot.id)
                return owned
            }
        }
        return (updated, added)
    }

    /// Removes EQ slots whose profile no longer exists and limits the chain length.
    public static func sanitize(_ chain: [EffectSlot], validProfileIDs: Set<UUID>) -> [EffectSlot] {
        Array(chain.filter { slot in
            switch slot.kind {
            case .eq(let id): return validProfileIDs.contains(id)
            // Kept even if the file is missing right now (e.g. external drive not mounted);
            // the app shows an error and passes the audio through.
            case .jsfx, .audioUnit, .clap: return true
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
        // Slots of a kind this version doesn't know are left out (see `LossyArray`).
        guard let data, let lossy = try? JSONDecoder().decode([LossyArray<EffectSlot>].self, from: data) else { return nil }
        let saved = lossy.map(\.elements)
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

/// Level meter math (peak meters with a smooth fall).
public enum LevelMeter {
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
