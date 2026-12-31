import Foundation

/// A strip in the mixer: a source's (or one channel column of a multichannel source's), a mix's
/// or an output pair's.
public enum StripRef: Hashable, Sendable {
    case source(mix: UUID, source: UUID, strip: Int?)
    case mix(UUID)
    case output(Int)

    /// Its ID in mixer groups (`MixerGroup.members`); nil for a channel column.
    public var groupMember: UUID? {
        switch self {
        case let .source(_, source, strip): strip == nil ? source : nil
        case let .mix(id): id
        case let .output(pair): OutputStripID.id(pair)
        }
    }

    /// Every strip in the mixer's order (for ⇧-click ranges): each mix's sources (a multichannel
    /// one's columns each), the mix, then the outputs.
    public static func order(mixes: [InputMix], outputs: [Int]) -> [StripRef] {
        mixes.flatMap { mix in
            mix.sources.filter { $0.kind != .others }.flatMap { source in
                source.strips == 1 ? [StripRef.source(mix: mix.id, source: source.id, strip: nil)]
                    : (0 ..< source.strips).map { StripRef.source(mix: mix.id, source: source.id, strip: $0) }
            } + [.mix(mix.id)]
        } + outputs.map { .output($0) }
    }
}

/// Strips marked by clicking them (⌘: add or take out, ⇧: a range from the last one clicked).
public struct StripSelection: Equatable, Sendable {
    public var strips: Set<StripRef> = []
    /// Where a ⇧-click's range starts: the strip clicked last.
    public var anchor: StripRef?

    public init(strips: Set<StripRef> = [], anchor: StripRef? = nil) {
        self.strips = strips
        self.anchor = anchor
    }

    /// Shown marked: only with others (a plain click marks just the one clicked, unseen).
    public func shows(_ ref: StripRef) -> Bool {
        strips.count > 1 && strips.contains(ref)
    }

    /// A click on strips (one, or a multichannel source's head: all its columns): `command`
    /// adds them or, all marked already, takes them out; `shift` marks the range from the anchor
    /// to the last of them in `order` (the anchor stays); a plain click marks only them.
    public mutating func click(_ refs: [StripRef], command: Bool, shift: Bool, order: [StripRef]) {
        guard let last = refs.last else { return }
        if command {
            if refs.allSatisfy(strips.contains) {
                strips.subtract(refs)
            } else {
                strips.formUnion(refs)
            }
        } else if shift, let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: last) {
            strips.formUnion(order[min(from, to) ... max(from, to)])
            strips.formUnion(refs)
            return
        } else {
            strips = Set(refs)
        }
        anchor = last
    }

    /// The marked strips in `order` (e.g. as a group's members).
    public func ordered(_ order: [StripRef]) -> [StripRef] {
        order.filter(strips.contains)
    }
}

/// What a control did on one strip, to do on the other marked ones: the level by the same dB,
/// the rest to the same state.
public struct StripChange: Equatable, Sendable {
    public var db: Double?
    public var mute: Bool?
    public var solo: Bool?
    public var pan: Double?
    public var mono: Bool?

    public init(db: Double? = nil, mute: Bool? = nil, solo: Bool? = nil, pan: Double? = nil, mono: Bool? = nil) {
        self.db = db
        self.mute = mute
        self.solo = solo
        self.pan = pan
        self.mono = mono
    }

    /// Whether it changes anything.
    public var isEmpty: Bool {
        db == nil && mute == nil && solo == nil && pan == nil && mono == nil
    }

    private static func changed<T: Equatable>(_ before: T, _ after: T) -> T? {
        after != before ? after : nil
    }

    /// What changed on a source (nil: nothing to spread).
    public static func between(_ before: MixSource, _ after: MixSource) -> StripChange? {
        let change = StripChange(db: after.gainDB != before.gainDB ? after.gainDB - before.gainDB : nil,
                                 mute: changed(before.muted, after.muted), solo: changed(before.solo, after.solo),
                                 pan: changed(before.pan, after.pan))
        return change.isEmpty ? nil : change
    }

    /// What changed on a mix (nil: nothing to spread).
    public static func between(_ before: InputMix, _ after: InputMix) -> StripChange? {
        let change = StripChange(db: after.volumeDB != before.volumeDB ? after.volumeDB - before.volumeDB : nil,
                                 mute: changed(before.muted, after.muted), solo: changed(before.solo, after.solo),
                                 pan: changed(before.pan, after.pan))
        return change.isEmpty ? nil : change
    }

    /// What changed on an output pair (nil: nothing to spread); its level as dB on its fader.
    public static func between(_ before: PairVolume, _ after: PairVolume) -> StripChange? {
        let db = after.level != before.level ? Volume.decibels(forLevel: after.level) - Volume.decibels(forLevel: before.level) : nil
        let change = StripChange(db: db, mute: changed(before.muted, after.muted), mono: changed(before.mono, after.mono))
        return change.isEmpty ? nil : change
    }

    private static func clamped(_ db: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(db, range.lowerBound), range.upperBound)
    }

    /// What changed on a multichannel source's column (nil: nothing to spread): its fader, its
    /// mute.
    public static func between(_ before: MixSource, _ after: MixSource, strip: Int) -> StripChange? {
        let db = after.stripGainDB(strip) - before.stripGainDB(strip)
        let change = StripChange(db: db != 0 ? db : nil,
                                 mute: changed(before.mutedStrips.contains(strip), after.mutedStrips.contains(strip)))
        return change.isEmpty ? nil : change
    }

    /// Does it on a multichannel source's column (its fader and mute; the rest is the source's).
    public func apply(to source: inout MixSource, strip: Int) {
        if let db { source.setStripGainDB(strip, Self.clamped(source.stripGainDB(strip) + db, MixSource.gainRange)) }
        if let mute, source.mutedStrips.contains(strip) != mute { source.toggleStripMute(strip) }
    }

    /// Does it on a source (mono isn't one of a source's).
    public func apply(to source: inout MixSource) {
        if let db { source.gainDB = Self.clamped(source.gainDB + db, MixSource.gainRange) }
        if let mute { source.muted = mute }
        if let solo { source.solo = solo }
        if let pan { source.pan = pan }
    }

    /// Does it on a mix (mono isn't one of a mix's).
    public func apply(to mix: inout InputMix) {
        if let db { mix.volumeDB = Self.clamped(mix.volumeDB + db, InputMix.volumeRange) }
        if let mute { mix.muted = mute }
        if let solo { mix.solo = solo }
        if let pan { mix.pan = pan }
    }

    /// Does it on an output pair (no solo or pan there).
    public func apply(to volume: inout PairVolume) {
        if let db {
            volume.level = Volume.level(forDecibels: Self.clamped(Volume.decibels(forLevel: volume.level) + db, Volume.decibelRange))
        }
        if let mute { volume.muted = mute }
        if let mono { volume.mono = mono }
    }
}
