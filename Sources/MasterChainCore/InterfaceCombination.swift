import Foundation

/// Several audio interfaces as one output device of MasterChain's own ("MasterChain Combined"),
/// in the order chosen in Settings → Audio – the order its outputs and inputs are numbered in.
/// It is a real aggregate device (other applications see it too). An interface that isn't
/// there keeps its channels: MasterChain counts them as silent placeholders, so the channels
/// after it keep their numbers (routing, chains and scenes stay right).
public struct InterfaceCombination: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Identifiable, Sendable {
        public var uid: String
        public var name: String
        /// Its channels as last seen (kept for when it isn't there).
        public var outputNames: [String]
        public var inputNames: [String]
        public var id: String {
            uid
        }

        public init(uid: String, name: String, outputNames: [String], inputNames: [String]) {
            self.uid = uid
            self.name = name
            self.outputNames = outputNames
            self.inputNames = inputNames
        }
    }

    public var members: [Member] = []

    public init() {}
    /// The interface that gives the clock (nil: the first one there).
    public var clockUID: String?
    /// The interfaces in the order they give the clock: the first of them there does (Settings
    /// → Audio). Nil: the clock interface above, then the members in order.
    public var clockPriority: [String]?

    /// The members in the order they give the clock (the priority list, then those not in it).
    public var clockOrder: [String] {
        let memberUIDs = members.map(\.uid).filter { !Self.isPlaceholder($0) }
        var order = (clockPriority ?? clockUID.map { [$0] } ?? []).filter { memberUIDs.contains($0) }
        for uid in memberUIDs where !order.contains(uid) { order.append(uid) }
        return order
    }

    /// The interface that gives the clock among those there: the first in the priority list.
    public func clock(among uids: [String]) -> String {
        clockOrder.first { uids.contains($0) } ?? uids[0]
    }
    /// Also an aggregate device for other applications (of the interfaces there, as Core Audio
    /// has them). MasterChain itself plays on the combination as set up, either way: its own
    /// channels (counts, placeholders) don't depend on that device.
    public var publishesDevice: Bool?

    public var publishes: Bool {
        publishesDevice ?? true
    }

    /// One of the combined device's channels: where it plays (an interface and its channel), or
    /// nowhere (a placeholder).
    public struct Channel: Codable, Equatable, Sendable {
        public var device: String?
        /// 0-based, on that interface.
        public var index: Int?
        /// Your name for this channel of MasterChain's: it stays with it whichever interface
        /// (channel) it is put on – and on a placeholder.
        public var name: String? = nil
        /// An output channel at an odd number (1, 3, …: the left of MasterChain's output pair)
        /// that is a mono output of its own: the pair plays in mono ((L + R) / 2) and only here;
        /// the pair's other channel is a placeholder (plays nowhere).
        public var mono: Bool? = nil

        public init(device: String? = nil, index: Int? = nil, name: String? = nil, mono: Bool? = nil) {
            self.device = device
            self.index = index
            self.name = name
            self.mono = mono
        }
    }

    /// The combined device's own outputs and inputs (added and removed in Settings, each put on
    /// an interface's channel or left a placeholder). Missing (set up before): the interfaces'
    /// channels in order.
    public var outputChannels: [Channel]?
    public var inputChannels: [Channel]?

    /// Puts an interface's channels (those not on one of MasterChain's yet) at the end of its
    /// outputs or inputs.
    public mutating func appendChannels(of member: Member, inputs: Bool) {
        let current = channels(inputs: inputs)
        let new = Self.inOrder([member], inputs: inputs).filter { channel in
            !current.contains { $0.device == channel.device && $0.index == channel.index }
        }
        setChannels(current + new, inputs: inputs)
    }

    /// Its channels: its own, or the interfaces' in order. An interface's channel is on one of
    /// them at most (one that is on several – saved that way before – is on the first).
    public func channels(inputs: Bool) -> [Channel] {
        if let own = inputs ? inputChannels : outputChannels {
            return Self.unique(own)
        }
        return Self.inOrder(members, inputs: inputs)
    }

    /// Each interface channel on one of MasterChain's channels only: the others that had it
    /// become placeholders. `keeping`: the one that keeps it (just put there); else the first.
    public static func unique(_ channels: [Channel], keeping: Int? = nil) -> [Channel] {
        var taken = Set<String>()
        func key(_ channel: Channel) -> String? {
            guard let device = channel.device, let index = channel.index, !isPlaceholder(device) else { return nil }
            return "\(device)|\(index)"
        }
        if let keeping, keeping < channels.count, let kept = key(channels[keeping]) {
            taken.insert(kept)
        }
        return channels.enumerated().map { number, channel in
            guard number != keeping, let k = key(channel) else { return channel }
            return taken.insert(k).inserted ? channel : Channel(device: nil, index: nil, name: channel.name, mono: channel.mono)
        }
    }

    /// The MasterChain channel (0-based) an interface's channel is on, if any.
    public func number(of device: String, index: Int, inputs: Bool) -> Int? {
        channels(inputs: inputs).firstIndex { $0.device == device && $0.index == index }
    }

    /// The interfaces' channels one after the other.
    public static func inOrder(_ members: [Member], inputs: Bool) -> [Channel] {
        members.flatMap { member in
            (inputs ? member.inputNames : member.outputNames).indices.map { Channel(device: member.uid, index: $0) }
        }
    }

    /// Input channels (0-based, as MasterChain numbers them) that would feed MasterChain back into
    /// itself: inputs of a loopback device (a virtual one – BlackHole, Loopback, a MasterChain
    /// device – whose inputs carry what is played to it) that MasterChain also plays on.
    public func feedbackInputs(isLoopback: (String) -> Bool) -> Set<Int> {
        let playedOn = Set(channels(inputs: false).compactMap(\.device))
        var result = Set<Int>()
        for (index, channel) in channels(inputs: true).enumerated() {
            if let device = channel.device, playedOn.contains(device), isLoopback(device) {
                result.insert(index)
            }
        }
        return result
    }

    /// Sets its channels, each interface channel on one of them only (`keeping`: the one that
    /// keeps an interface channel that is on several – the one just changed).
    public mutating func setChannels(_ channels: [Channel], inputs: Bool, keeping: Int? = nil) {
        let unique = Self.unique(channels, keeping: keeping)
        if inputs {
            inputChannels = unique.map { var c = $0; c.mono = nil; return c }
        } else {
            outputChannels = Self.withMonoOutputs(unique)
        }
    }

    // MARK: Outputs: stereo (a pair of channels) or mono (one)

    /// MasterChain's outputs are its pairs of channels (1/2, 3/4, …): a pair is a stereo output,
    /// or a mono one – its first channel marked `mono`, its second a placeholder. So an output's
    /// number, and what hangs on it (chain, volume, name, OSC address), never changes with this.
    /// Kept so: `mono` only on a pair's first channel, the channel after it a placeholder.
    public static func withMonoOutputs(_ channels: [Channel]) -> [Channel] {
        var result = channels
        for number in result.indices {
            let first = number % 2 == 0
            if !first || result[number].mono != true {
                result[number].mono = nil
            }
            if first, result[number].mono == true, number + 1 < result.count {
                result[number + 1] = Channel(name: result[number + 1].name)
            }
        }
        return result
    }

    /// Whether output pair `pair` (0 = 1/2) is a mono output.
    public func isMonoOutput(_ pair: Int) -> Bool {
        let channels = channels(inputs: false)
        return 2 * pair < channels.count && channels[2 * pair].mono == true
    }

    /// The mono outputs as a bit mask (pairs from 64 on can't be).
    public var monoOutputMask: UInt64 {
        let channels = channels(inputs: false)
        var mask: UInt64 = 0
        for pair in 0 ..< min((channels.count + 1) / 2, 64) where channels[2 * pair].mono == true {
            mask |= 1 << UInt64(pair)
        }
        return mask
    }

    /// Output pair `pair` made a mono output (its second channel then plays nowhere: its
    /// interface channel is free) or a stereo one again (its second channel a placeholder to
    /// put on an interface channel).
    public mutating func setMonoOutput(_ on: Bool, pair: Int) {
        var channels = channels(inputs: false)
        guard pair >= 0 else { return }
        while channels.count < 2 * pair + 2 {
            channels.append(Channel())
        }
        channels[2 * pair].mono = on ? true : nil
        setChannels(channels, inputs: false)
    }

    /// An output added at the end: stereo (two placeholders) or mono (one, and the pair's
    /// second channel). A last single channel is made a pair first (its own output stays).
    public mutating func appendOutput(mono: Bool) {
        var channels = channels(inputs: false)
        if channels.count % 2 == 1 {
            channels.append(Channel())
        }
        channels.append(Channel(mono: mono ? true : nil))
        channels.append(Channel())
        setChannels(channels, inputs: false)
    }

    /// Output pair `pair` taken out (both its channels; the outputs after it move up one).
    public mutating func removeOutput(_ pair: Int) {
        var channels = channels(inputs: false)
        let range = (2 * pair) ..< min(2 * pair + 2, channels.count)
        guard !range.isEmpty else { return }
        channels.removeSubrange(range)
        setChannels(channels, inputs: false)
    }

    public static let uid = "de.masterchain.combined"
    public static let name = "MasterChain Combined"
    public static func isCombined(_ uid: String) -> Bool {
        uid == Self.uid
    }

    /// Channels without an interface (placeholders only, until you put an interface there).
    public static let placeholderPrefix = "de.masterchain.placeholder."

    public static func isPlaceholder(_ uid: String) -> Bool {
        uid.hasPrefix(placeholderPrefix)
    }

    /// A member recognized under another UID (the same interface on another USB port): its
    /// place, channels and names go with it.
    public mutating func replaceUID(_ old: String, with new: String) {
        for index in members.indices where members[index].uid == old {
            members[index].uid = new
        }
        func moved(_ channels: [Channel]?) -> [Channel]? {
            channels?.map { channel in
                var moved = channel
                if channel.device == old {
                    moved.device = new
                }
                return moved
            }
        }
        outputChannels = moved(outputChannels)
        inputChannels = moved(inputChannels)
        if clockUID == old {
            clockUID = new
        }
        clockPriority = clockPriority?.map { $0 == old ? new : $0 }
    }
}
