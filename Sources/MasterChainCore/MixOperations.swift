import Foundation
import MasterChainRust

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
        MixerCore.call("moving", mixes: self, ["source": source.uuidString, "from": mix.uuidString, "to": target.uuidString]) ?? self
    }

    /// The mixes in this order (IDs not among them left out; mixes not named left out too).
    public func ordered(_ ids: [UUID]) -> [InputMix] {
        MixerCore.call("ordered", mixes: self, ["ids": ids.map(\.uuidString)]) ?? self
    }

    /// The order with a mix moved one place left (-1) or right (+1).
    public func order(moving id: UUID, by step: Int) -> [UUID]? {
        MixerCore.call("orderBy", mixes: self, ["id": id.uuidString, "step": step], as: [UUID]?.self) ?? nil
    }

    /// The order with a mix put before another (nil: at the end).
    public func order(moving id: UUID, before other: UUID?) -> [UUID]? {
        MixerCore.call("orderBefore", mixes: self, ["id": id.uuidString, "before": other?.uuidString ?? NSNull()], as: [UUID]?.self) ?? nil
    }

    /// A linked fader moved: the same source's linked faders in the other mixes take its level.
    public func followingLinkedGain(of changed: MixSource, in mix: UUID) -> [InputMix] {
        guard changed.linkedGain, let source = MixerCore.object(changed) else { return self }
        return MixerCore.call("followingLinkedGain", mixes: self, ["changed": source, "mix": mix.uuidString]) ?? self
    }

    /// The level of a source's linked faders in other mixes (the one a fader takes when linked).
    public func linkedGain(for key: String, except source: UUID) -> Double? {
        MixerCore.call("linkedGain", mixes: self, ["key": key, "except": source.uuidString], as: Double?.self) ?? nil
    }
}

extension Array where Element == ChannelSource {
    /// The routing once mix `index` is gone: its routes off, the later mixes' one place up.
    public func removingMix(at index: Int) -> [ChannelSource] {
        guard let text = rustString(mc_mixer("removingMix", "{\"routes\":\(map { Int($0.rawValue) }),\"index\":\(index)}")),
              let raws = try? JSONDecoder().decode([UInt8].self, from: Data(text.utf8)) else { return self }
        return raws.compactMap { ChannelSource(rawValue: $0) }
    }
}
