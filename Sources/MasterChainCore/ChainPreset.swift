import Foundation

/// A saved effect chain, self-contained so it can be loaded on any pair, device or Mac: EQ
/// settings are stored with it instead of referring to a profile. Chain files are REAPER FX
/// chains (`Reaper.rfx(for:)`, `Reaper.chain(fromRfx:name:)`); scenes hold chains in this form.
public struct ChainPreset: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var name: String
    public var slots: [Slot]
    /// Effects left out when reading the file because this version doesn't know their kind
    /// (not saved; see `LossyArray`).
    public var skippedSlots = 0
    /// The chain's own rack window, if it was open and rack windows were saved with the chain.
    public var rack: RackWindowState?

    public struct Slot: Codable, Equatable, Sendable {
        public var effect: Effect
        public var bypassed: Bool
        public var inputGain: Double
        public var outputGain: Double
        /// Dry/wet (missing: fully wet).
        public var wet: Double?
        /// The effect's own window, if it was open and windows were saved with the chain.
        /// (Files without it – older ones, or saved without windows – load fine.)
        public var window: WindowState?

        public init(effect: Effect, bypassed: Bool = false, inputGain: Double = 0, outputGain: Double = 0,
                    window: WindowState? = nil) {
            self.effect = effect
            self.bypassed = bypassed
            self.inputGain = inputGain
            self.outputGain = outputGain
            self.window = window
        }
    }

    /// Position, size and placement of a chain's rack window (screen coordinates, points).
    public struct RackWindowState: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        /// Raw value of the window placement (window / always on top / on desktop).
        public var placement: String

        public init(x: Double, y: Double, width: Double, height: Double, placement: String) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.placement = placement
        }
    }

    /// Position, size and options of an effect's own window (screen coordinates, points).
    public struct WindowState: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        /// Raw value of the window placement (window / always on top / on desktop).
        public var placement: String
        public var showsGainStaging: Bool

        public init(x: Double, y: Double, width: Double, height: Double, placement: String, showsGainStaging: Bool) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.placement = placement
            self.showsGainStaging = showsGainStaging
        }
    }

    public enum Effect: Codable, Equatable, Sendable {
        case eq(EQProfile)
        case jsfx(path: String, sliders: [Int: Double])
        case audioUnit(AUComponent, state: Data?)
        case clap(id: String, name: String, params: [Int: Double], state: Data?)
    }

    private enum CodingKeys: String, CodingKey { case version, name, slots, rack }

    /// Effects of a kind this version doesn't know are left out (see `LossyArray`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        name = try c.decode(String.self, forKey: .name)
        let lossy = try c.decode(LossyArray<Slot>.self, forKey: .slots)
        slots = lossy.elements
        skippedSlots = lossy.skipped
        rack = try c.decodeIfPresent(RackWindowState.self, forKey: .rack)
    }

    public init(name: String, slots: [Slot], rack: RackWindowState? = nil) {
        version = Self.currentVersion
        self.name = name
        self.slots = slots
        self.rack = rack
    }

    /// Captures a chain; EQ slots take a copy of their profile. Slots with missing profiles are left out.
    /// `window` returns the state of an effect's open window (by slot ID) to store with it.
    public init(name: String, chain: [EffectSlot], profiles: [EQProfile],
                window: (UUID) -> WindowState? = { _ in nil },
                rack: RackWindowState? = nil) {
        let byID = Dictionary(profiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.init(name: name, slots: chain.compactMap { slot in
            let effect: Effect
            switch slot.kind {
            case .eq(let id):
                guard let profile = byID[id] else { return nil }
                effect = .eq(profile)
            case .jsfx(let path, let sliders):
                effect = .jsfx(path: path, sliders: sliders)
            case .audioUnit(let component, let state):
                effect = .audioUnit(component, state: state)
            case .clap(let id, let name, let params, let state):
                effect = .clap(id: id, name: name, params: params, state: state)
            }
            var saved = Slot(effect: effect, bypassed: slot.bypassed, inputGain: slot.inputGain, outputGain: slot.outputGain,
                             window: window(slot.id))
            saved.wet = slot.wet < 1 ? slot.wet : nil
            return saved
        }, rack: rack)
    }

    /// Turns the saved chain into slots for a pair, with fresh slot IDs (so a chain can be
    /// loaded twice). Each EQ gets its own copy of the saved settings in `newProfiles`, under
    /// its slot's ID.
    public func instantiate() -> (slots: [EffectSlot], newProfiles: [EQProfile]) {
        var newProfiles: [EQProfile] = []
        let slots = self.slots.prefix(EffectChain.maxSlotsPerPair).map { saved -> EffectSlot in
            let id = UUID()
            let kind: EffectKind
            switch saved.effect {
            case .eq(let profile):
                var copy = profile
                copy.id = id
                newProfiles.append(copy)
                kind = .eq(profileID: id)
            case .jsfx(let path, let sliders):
                kind = .jsfx(path: path, sliders: sliders)
            case .audioUnit(let component, let state):
                kind = .audioUnit(component, state: state)
            case .clap(let id, let name, let params, let state):
                kind = .clap(id: id, name: name, params: params, state: state)
            }
            return EffectSlot(id: id, kind: kind, bypassed: saved.bypassed,
                              inputGain: saved.inputGain, outputGain: saved.outputGain,
                              wet: min(max(saved.wet ?? 1, 0), 1))
        }
        return (slots, newProfiles)
    }
}
