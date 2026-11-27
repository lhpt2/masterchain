import Foundation

// What the mixer does to the mixes, as values: the app applies the result (and sets up audio,
// saves, makes an undo step). Testable without the app.

extension InputMix {
    /// Adds a source unless the mix has it already (by `MixSource.Kind.key`) or is full;
    /// whether it did.
    @discardableResult
    public mutating func add(_ source: MixSource) -> Bool {
        guard !sources.contains(where: { $0.kind.key == source.kind.key }), sources.count < Self.maxSources else { return false }
        sources.append(source)
        return true
    }

    /// Plays on an output pair or not (off: its points there go too).
    public mutating func setPlaying(onPair pair: Int, _ on: Bool) {
        if on {
            if !outputPairs.contains(pair) { outputPairs = (outputPairs + [pair]).sorted() }
        } else {
            outputPairs.removeAll { $0 == pair }
            pairRoutes[String(pair)] = nil
        }
    }
}

extension Array where Element == InputMix {
    /// A source moved from one mix to another (with its level, pan and chain); into a mix that
    /// has it already, only taken out of the first.
    public func moving(source: UUID, from mix: UUID, to target: UUID) -> [InputMix] {
        guard target != mix,
              let moved = first(where: { $0.id == mix })?.sources.first(where: { $0.id == source }) else { return self }
        var mixes = self
        if let from = mixes.firstIndex(where: { $0.id == mix }) { mixes[from].sources.removeAll { $0.id == source } }
        if let to = mixes.firstIndex(where: { $0.id == target }) { mixes[to].add(moved) }
        return mixes
    }

    /// The mixes in this order (IDs not among them left out; mixes not named left out too).
    public func ordered(_ ids: [UUID]) -> [InputMix] {
        ids.compactMap { id in first { $0.id == id } }
    }

    /// The order with a mix moved one place left (-1) or right (+1).
    public func order(moving id: UUID, by step: Int) -> [UUID]? {
        var ids = map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + step) else { return nil }
        ids.swapAt(index, index + step)
        return ids
    }

    /// The order with a mix put before another (nil: at the end).
    public func order(moving id: UUID, before other: UUID?) -> [UUID]? {
        var ids = map(\.id)
        guard id != other, let index = ids.firstIndex(of: id) else { return nil }
        ids.remove(at: index)
        ids.insert(id, at: other.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex)
        return ids
    }

    /// A linked fader moved: the same source's linked faders in the other mixes take its level.
    public func followingLinkedGain(of changed: MixSource, in mix: UUID) -> [InputMix] {
        guard changed.linkedGain else { return self }
        var mixes = self
        for m in mixes.indices where mixes[m].id != mix {
            for s in mixes[m].sources.indices
            where mixes[m].sources[s].kind.key == changed.kind.key && mixes[m].sources[s].linkedGain {
                mixes[m].sources[s].gainDB = changed.gainDB
            }
        }
        return mixes
    }

    /// The level of a source's linked faders in other mixes (the one a fader takes when linked).
    public func linkedGain(for key: String, except source: UUID) -> Double? {
        flatMap(\.sources).first { $0.kind.key == key && $0.linkedGain && $0.id != source }?.gainDB
    }
}

extension Array where Element == ChannelSource {
    /// The routing once mix `index` is gone: its routes off, the later mixes' one place up.
    public func removingMix(at index: Int) -> [ChannelSource] {
        map { source in
            guard let side = source.mixSide else { return source }
            if side.index == index { return .off }
            return side.index > index ? .mix(side.index - 1, right: side.right) : source
        }
    }
}
