import Foundation

/// The strip IDs of output pairs: a mute group or fader link holds outputs by these, mixes and
/// sources by their own IDs.
public enum OutputStripID {
    private static let prefix = "0000FFFF-0000-0000-0000-"

    /// A stable strip ID for an output pair.
    public static func id(_ pair: Int) -> UUID {
        UUID(uuidString: prefix + String(format: "%012d", pair)) ?? UUID()
    }

    /// The output pair a strip ID stands for, nil for a mix or source.
    public static func pair(of id: UUID) -> Int? {
        let text = id.uuidString
        guard text.hasPrefix(prefix) else { return nil }
        return Int(text.dropFirst(prefix.count))
    }
}

/// A fader strip a group can hold, whatever kind it is.
public enum FaderStrip: Equatable, Sendable {
    case mix(Int)
    /// A source's strip in a mix (each has its own ID).
    case source(mix: Int, index: Int)
    /// An output pair, by `OutputStripID.id`.
    case output(Int)
}

/// The faders groups act on: the mixes (their volume, their sources' gain) and the output pairs'
/// volumes. A value: change a copy, then store it back once.
public struct Faders: Equatable, Sendable {
    public var mixes: [InputMix]
    public var volumes: [PairVolume]

    public init(mixes: [InputMix], volumes: [PairVolume]) {
        self.mixes = mixes
        self.volumes = volumes
    }

    /// Where a strip is (nil: gone).
    public func strip(_ id: UUID) -> FaderStrip? {
        if let pair = OutputStripID.pair(of: id) {
            return pair < volumes.count ? .output(pair) : nil
        }
        for (m, mix) in mixes.enumerated() {
            if mix.id == id { return .mix(m) }
            if let s = mix.sources.firstIndex(where: { $0.id == id }) { return .source(mix: m, index: s) }
        }
        return nil
    }

    /// A strip's fader in dB (an output's on its fader's scale).
    public func db(of id: UUID) -> Double? {
        switch strip(id) {
        case let .mix(m): mixes[m].volumeDB
        case let .source(m, s): mixes[m].sources[s].gainDB
        case let .output(pair): Volume.decibels(forLevel: volumes[pair].level)
        case nil: nil
        }
    }

    /// Sets strips' faders to one dB value, each within its own range.
    public mutating func setDB(_ db: Double, of ids: some Sequence<UUID>) {
        func clamp(_ r: ClosedRange<Double>) -> Double { min(max(db, r.lowerBound), r.upperBound) }
        for id in ids {
            switch strip(id) {
            case let .mix(m): mixes[m].volumeDB = clamp(InputMix.volumeRange)
            case let .source(m, s): mixes[m].sources[s].gainDB = clamp(MixSource.gainRange)
            case let .output(pair): volumes[pair].level = Volume.level(forDecibels: db)
            case nil: break
            }
        }
    }

    /// Sets a strip's fader and those linked with it (`groups`' fader links).
    public mutating func setDB(_ db: Double, of id: UUID, linkedBy groups: [MixerGroup]) {
        let before = self.db(of: id)
        setDB(db, of: [id])
        follow(id, from: before, to: db, linkedBy: groups)
    }

    /// After a strip's fader moved (from `before` to `db`): the others of its links follow – by
    /// as many dB where the moved one or the follower is a VCA fader (a VCA fader keeps its
    /// distance, whoever moves), else to the same value; each within its own range.
    public mutating func follow(_ id: UUID, from before: Double?, to db: Double, linkedBy groups: [MixerGroup]) {
        let linked = groups.linkedMixes(of: id)
        guard !linked.isEmpty else { return }
        let delta = before.flatMap { $0.isFinite && db.isFinite ? db - $0 : nil }
        let driverVCA = groups.isVCA(id)
        for other in linked {
            guard let current = self.db(of: other) else { continue }
            if let delta, driverVCA || groups.isVCA(other), current.isFinite {
                setDB(current + delta, of: [other])
            } else {
                setDB(db, of: [other])
            }
        }
    }
}

extension [MixerGroup] {
    /// A mix as the mute groups make it play: muted by any of its mute groups, and so are its
    /// sources' strips in one.
    public func playing(_ mix: InputMix) -> InputMix {
        var mix = mix
        if mutes(mix.id) {
            mix.muted = true
        }
        for i in mix.sources.indices where mutes(mix.sources[i].id) {
            mix.sources[i].muted = true
        }
        return mix
    }

    /// The output pairs' volumes as they play: muted too by any mute group they are in.
    public func playing(_ volumes: [PairVolume]) -> [PairVolume] {
        guard contains(where: { $0.kind == .mute && $0.muted }) else { return volumes }
        var volumes = volumes
        for pair in volumes.indices where mutes(OutputStripID.id(pair)) {
            volumes[pair].muted = true
        }
        return volumes
    }
}
