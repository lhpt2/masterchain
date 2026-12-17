import Foundation

/// A scene recalled softly: levels move from where they were to the scene's over the fade time
/// (Settings → Scenes). Faders in dB, output volumes on their level; a mute fades down and mutes
/// at the end, an unmute unmutes at once and fades up. What isn't a level (chains,
/// routing) switches at once – under a short dip of the outputs (`dipSeconds`).
public enum SceneFade {
    /// The dip that hides a switch of chains or routing.
    public static let dipSeconds = 0.04
    /// Steps per second.
    public static let rate = 60.0
    /// The floor faders fade from and to (−∞ below it).
    public static let floorDB = -60.0

    /// `t` (0…1) eased: slow at both ends.
    public static func eased(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Between two fader values in dB (muted counts as the floor).
    public static func db(_ from: Double, _ to: Double, _ t: Double) -> Double {
        if t >= 1 { return to }
        let a = max(from, floorDB), b = max(to, floorDB)
        return a + (b - a) * t
    }

    /// Between two values on a straight line (pan, a volume's level).
    public static func linear(_ from: Double, _ to: Double, _ t: Double) -> Double {
        t >= 1 ? to : from + (to - from) * t
    }

    /// The output volumes at `t`: each on its way from `from` (where there is one) to `to`.
    public static func volumes(from: [PairVolume], to: [PairVolume], t: Double) -> [PairVolume] {
        to.enumerated().map { pair, target in
            guard pair < from.count else { return target }
            let start = from[pair]
            var volume = target
            let a = start.muted ? 0 : start.level
            let b = target.muted ? 0 : target.level
            if t < 1 {
                volume.level = linear(a, b, t)
                volume.muted = false
            }
            return volume
        }
    }

    /// The mixes at `t`: those in both on their way (their faders, pans and sources'), the rest
    /// as in `to`.
    public static func mixes(from: [InputMix], to: [InputMix], t: Double) -> [InputMix] {
        to.map { target in
            guard let start = from.first(where: { $0.id == target.id }) else { return target }
            var mix = target
            (mix.volumeDB, mix.muted) = fader(start.volumeDB, start.muted, target.volumeDB, target.muted, t)
            mix.pan = linear(start.pan, target.pan, t)
            mix.sources = target.sources.map { goal in
                guard let was = start.sources.first(where: { $0.id == goal.id }) else { return goal }
                var source = goal
                (source.gainDB, source.muted) = fader(was.gainDB, was.muted, goal.gainDB, goal.muted, t)
                source.pan = linear(was.pan, goal.pan, t)
                return source
            }
            return mix
        }
    }

    /// A fader and its mute at `t`: a mute fades down first, an unmute comes up from the floor.
    static func fader(_ fromDB: Double, _ fromMuted: Bool, _ toDB: Double, _ toMuted: Bool, _ t: Double) -> (Double, Bool) {
        if t >= 1 { return (toDB, toMuted) }
        let a = fromMuted ? floorDB : fromDB
        let b = toMuted ? floorDB : toDB
        return (db(a, b, t), false)
    }

    /// The output volumes silenced (for the dip), each keeping its other settings.
    public static func silenced(_ volumes: [PairVolume]) -> [PairVolume] {
        volumes.map { var v = $0; v.level = 0; return v }
    }
}

extension MasterChainScene {
    /// What of `parts` isn't a level: routing, chains and their effects, the mixes' sources and
    /// where they play, the capture. Two scenes with the same structure differ only in levels –
    /// a recall between them needs no dip.
    public struct Structure: Equatable, Sendable {
        var routes: [Int]?
        var chains: [[ChainPreset.Slot]]?
        var mixes: [[String]]?
        var mixChains: [String: [ChainPreset.Slot]]?
        var capture: String?
    }

    public func structure(of parts: Set<ScenePart>) -> Structure {
        func plain(_ slots: [ChainPreset.Slot]) -> [ChainPreset.Slot] {
            slots.map { slot in
                var slot = slot
                slot.window = nil
                if case let .audioUnit(component, _) = slot.effect {
                    slot.effect = .audioUnit(component, state: nil)
                }
                return slot
            }
        }
        var structure = Structure()
        if parts.contains(.outputs) {
            structure.routes = routes
        }
        if parts.contains(.chains) {
            structure.chains = chains.map { plain($0.slots) }
        }
        if parts.contains(.mixer), let mixer {
            structure.mixes = mixer.mixes.map { mix in
                [mix.id.uuidString, mix.outputPairs.description, mix.pairRoutes.sorted { $0.key < $1.key }.description,
                 mix.intoRoutes.sorted { $0.key < $1.key }.description]
                    + mix.sources.map { "\($0.id.uuidString) \($0.kind.key)" }
            }
            structure.mixChains = Dictionary(mixer.chains.map { ($0.key, plain($0.chain.slots)) }, uniquingKeysWith: { first, _ in first })
        }
        if parts.contains(.capture) {
            structure.capture = capture?.uid
        }
        return structure
    }
}
