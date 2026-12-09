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

        public init(device: String? = nil, index: Int? = nil, name: String? = nil) {
            self.device = device
            self.index = index
            self.name = name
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
            return taken.insert(k).inserted ? channel : Channel(device: nil, index: nil, name: channel.name)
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
            inputChannels = unique
        } else {
            outputChannels = unique
        }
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
