import Foundation

/// Taking a scene: what of it comes in and what stays (Recall Safe), without storing or playing.
public enum SceneRecall {
    /// A list from a scene, item by item: a safe one keeps what it has now (if it has one),
    /// the others take the scene's – or `fallback` where the scene has fewer.
    public static func merged<T>(count: Int, safe: (Int) -> Bool, current: (Int) -> T?, saved: [T], fallback: T) -> [T] {
        (0 ..< count).map { i in
            if safe(i), let kept = current(i) { return kept }
            return i < saved.count ? saved[i] : fallback
        }
    }

    /// Effects of a chain or scene this version can't run (made with a bigger one): they pass
    /// audio through.
    public struct Unavailable: Equatable, Sendable {
        public var audioUnits = 0
        public var claps = 0
        public var jsfx = 0

        public init(audioUnits: Int = 0, claps: Int = 0, jsfx: Int = 0) {
            self.audioUnits = audioUnits
            self.claps = claps
            self.jsfx = jsfx
        }

        /// Of `slots`, those of the kinds this version doesn't have.
        public init(_ slots: [EffectSlot], audioUnits: Bool, clap: Bool, jsfx: Bool) {
            self.audioUnits = audioUnits ? 0 : slots.filter { $0.audioUnit != nil }.count
            claps = clap ? 0 : slots.filter { $0.clapID != nil }.count
            self.jsfx = jsfx ? 0 : slots.filter { $0.jsfxPath != nil }.count
        }

        public var isEmpty: Bool {
            audioUnits == 0 && claps == 0 && jsfx == 0
        }
    }
}

extension InputMix {
    /// The key of a mix's own chain (before its fader).
    public static func chainKey(_ id: UUID) -> String {
        "mix:" + id.uuidString
    }

    /// The key of a mix's post-fader chain.
    public static func postChainKey(_ id: UUID) -> String {
        "mixpost:" + id.uuidString
    }
}

extension MasterChainScene {
    /// Effects of a kind this version doesn't know, left out when it was read: in its output
    /// chains (`chains`) and its mixer's chains (`mixer`).
    public func skippedSlots(chains: Bool, mixer: Bool) -> Int {
        (chains ? self.chains.reduce(0) { $0 + $1.skippedSlots } : 0)
            + (mixer ? (self.mixer?.chains.reduce(0) { $0 + $1.chain.skippedSlots } ?? 0) : 0)
    }
}

extension MasterChainScene.Mixer {
    /// The chains a scene's mixer takes along: its sources', the mixes' own and post-fader ones,
    /// and `others` (the outputs' post-fader chains).
    public static func chainKeys(of mixes: [InputMix], others: [String]) -> Set<String> {
        Set(mixes.flatMap(\.sources).map(\.chainKey))
            .union(mixes.map { InputMix.chainKey($0.id) })
            .union(mixes.map { InputMix.postChainKey($0.id) })
            .union(others)
    }

    /// Where new applications go, of the mixes there are (`mixes`); nil: the scene doesn't say.
    public func newAppMixes(among mixes: Set<UUID>) -> [UUID]? {
        newApplicationsTo.map { $0.filter(mixes.contains) }
    }

    /// The docked mix, if it is one of `mixes`; nil (outer): the scene doesn't say.
    public func docked(among mixes: Set<UUID>) -> UUID?? {
        dockedMix.map { UUID(uuidString: $0).flatMap { mixes.contains($0) ? $0 : nil } }
    }

    /// The sources whose polarity is inverted: the scene's for the sources it brings
    /// (`replacing`), the others' as they are; nil: the scene doesn't say.
    public func invertedSources(over current: Set<String>, replacing keys: Set<String>) -> Set<String>? {
        invertedSources.map { current.subtracting(keys).union($0) }
    }
}
