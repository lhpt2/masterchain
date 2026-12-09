import CoreAudio
import Foundation
import MasterChainCore

/// Several audio interfaces as one output device of MasterChain's own ("MasterChain Combined"),
/// in the order chosen in Settings → Audio – the order its outputs and inputs are numbered in.
/// It is a real aggregate device (other applications see it too). An interface that isn't
/// there keeps its channels: MasterChain counts them as silent placeholders, so the channels
/// after it keep their numbers (routing, chains and scenes stay right).
struct InterfaceCombination: Codable, Equatable {
    struct Member: Codable, Equatable, Identifiable {
        var uid: String
        var name: String
        /// Its channels as last seen (kept for when it isn't there).
        var outputNames: [String]
        var inputNames: [String]
        var id: String {
            uid
        }
    }

    var members: [Member] = []
    /// The interface that gives the clock (nil: the first one there).
    var clockUID: String?
    /// The interfaces in the order they give the clock: the first of them there does (Settings
    /// → Audio). Nil: the clock interface above, then the members in order.
    var clockPriority: [String]?

    /// The members in the order they give the clock (the priority list, then those not in it).
    var clockOrder: [String] {
        let memberUIDs = members.map(\.uid).filter { !Self.isPlaceholder($0) }
        var order = (clockPriority ?? clockUID.map { [$0] } ?? []).filter { memberUIDs.contains($0) }
        for uid in memberUIDs where !order.contains(uid) { order.append(uid) }
        return order
    }

    /// The interface that gives the clock among those there: the first in the priority list.
    func clock(among uids: [String]) -> String {
        clockOrder.first { uids.contains($0) } ?? uids[0]
    }
    /// Also an aggregate device for other applications (of the interfaces there, as Core Audio
    /// has them). MasterChain itself plays on the combination as set up, either way: its own
    /// channels (counts, placeholders) don't depend on that device.
    var publishesDevice: Bool?

    var publishes: Bool {
        publishesDevice ?? true
    }

    /// One of the combined device's channels: where it plays (an interface and its channel), or
    /// nowhere (a placeholder).
    struct Channel: Codable, Equatable {
        var device: String?
        /// 0-based, on that interface.
        var index: Int?
        /// Your name for this channel of MasterChain's: it stays with it whichever interface
        /// (channel) it is put on – and on a placeholder.
        var name: String? = nil
    }

    /// The combined device's own outputs and inputs (added and removed in Settings, each put on
    /// an interface's channel or left a placeholder). Missing (set up before): the interfaces'
    /// channels in order.
    var outputChannels: [Channel]?
    var inputChannels: [Channel]?

    /// Puts an interface's channels (those not on one of MasterChain's yet) at the end of its
    /// outputs or inputs.
    mutating func appendChannels(of member: Member, inputs: Bool) {
        let current = channels(inputs: inputs)
        let new = Self.inOrder([member], inputs: inputs).filter { channel in
            !current.contains { $0.device == channel.device && $0.index == channel.index }
        }
        setChannels(current + new, inputs: inputs)
    }

    /// Its channels: its own, or the interfaces' in order. An interface's channel is on one of
    /// them at most (one that is on several – saved that way before – is on the first).
    func channels(inputs: Bool) -> [Channel] {
        if let own = inputs ? inputChannels : outputChannels {
            return Self.unique(own)
        }
        return Self.inOrder(members, inputs: inputs)
    }

    /// Each interface channel on one of MasterChain's channels only: the others that had it
    /// become placeholders. `keeping`: the one that keeps it (just put there); else the first.
    static func unique(_ channels: [Channel], keeping: Int? = nil) -> [Channel] {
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
    func number(of device: String, index: Int, inputs: Bool) -> Int? {
        channels(inputs: inputs).firstIndex { $0.device == device && $0.index == index }
    }

    /// The interfaces' channels one after the other.
    static func inOrder(_ members: [Member], inputs: Bool) -> [Channel] {
        members.flatMap { member in
            (inputs ? member.inputNames : member.outputNames).indices.map { Channel(device: member.uid, index: $0) }
        }
    }

    /// Input channels (0-based, as MasterChain numbers them) that would feed MasterChain back into
    /// itself: inputs of a loopback device (a virtual one – BlackHole, Loopback, a MasterChain
    /// device – whose inputs carry what is played to it) that MasterChain also plays on.
    func feedbackInputs(isLoopback: (String) -> Bool) -> Set<Int> {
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
    mutating func setChannels(_ channels: [Channel], inputs: Bool, keeping: Int? = nil) {
        let unique = Self.unique(channels, keeping: keeping)
        if inputs {
            inputChannels = unique
        } else {
            outputChannels = unique
        }
    }

    /// The name of an interface's channel as last seen.
    func channelName(_ channel: Channel, inputs: Bool) -> String? {
        // Your name for MasterChain's channel – whatever interface it is on.
        if let own = channel.name, !own.isEmpty {
            return own
        }
        return interfaceChannelName(channel, inputs: inputs)
    }

    /// The name of the interface channel a channel is on (your name for that interface channel,
    /// else the interface's and the driver's), nil for a placeholder.
    func interfaceChannelName(_ channel: Channel, inputs: Bool) -> String? {
        guard let device = channel.device, let index = channel.index,
              let member = members.first(where: { $0.uid == device }) else { return nil }
        // The interface channel's own name (Settings → Channel names) – one name for both.
        if let own = ChannelNaming.name(device: device, channel: index + 1, inputs: inputs) {
            return own
        }
        let names = inputs ? member.inputNames : member.outputNames
        return index < names.count ? "\(member.name): \(names[index])" : "\(member.name): \(index + 1)"
    }

    static let uid = "de.masterchain.combined"
    static let name = "MasterChain Combined"
    private static let defaultsKey = "interfaceCombination"

    static var current: InterfaceCombination? {
        get {
            UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(InterfaceCombination.self, from: $0) }
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }
    }

    static func isCombined(_ uid: String) -> Bool {
        uid == Self.uid
    }

    /// Channels without an interface (placeholders only, until you put an interface there).
    static let placeholderPrefix = "de.masterchain.placeholder."

    static func isPlaceholder(_ uid: String) -> Bool {
        uid.hasPrefix(placeholderPrefix)
    }

    static func isPresent(_ uid: String) -> Bool {
        CA.deviceID(forUID: uid) != nil
    }

    /// A member recognized under another UID (the same interface on another USB port): its
    /// place, channels and names go with it.
    mutating func replaceUID(_ old: String, with new: String) {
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

    /// Names given to MasterChain's channels by their number (as before, under the combined
    /// device's UID) taken onto the channels themselves, so they stay with them whichever
    /// interface they are put on. Returns whether any were.
    mutating func adoptNamesByNumber() -> Bool {
        guard let legacy = ChannelNaming.exported[Self.uid], !legacy.isEmpty else { return false }
        for inputs in [false, true] {
            var list = channels(inputs: inputs)
            for number in list.indices where list[number].name == nil {
                list[number].name = ChannelNaming.name(device: Self.uid, channel: number + 1, inputs: inputs)
            }
            if inputs {
                inputChannels = list
            } else {
                outputChannels = list
            }
        }
        ChannelNaming.removeAll(device: Self.uid)
        return true
    }

    /// The members there now, in order.
    var presentUIDs: [String] {
        members.map(\.uid).filter(Self.isPresent)
    }

    /// The interfaces' names and channels as they are now (when there). The combined device's
    /// own channels stay as they are (set up once from the interfaces, then by hand).
    mutating func refreshMembers(from devices: [OutputDevice]) {
        if outputChannels == nil {
            outputChannels = Self.inOrder(members, inputs: false)
        }
        if inputChannels == nil {
            inputChannels = Self.inOrder(members, inputs: true)
        }
        for index in members.indices {
            guard let device = devices.first(where: { $0.uid == members[index].uid }) else { continue }
            members[index].name = device.name
            members[index].outputNames = device.channelNames
            members[index].inputNames = device.inputNames
        }
    }

    /// How many of a member's channels the interface has now (outputs, inputs); nil: not there.
    func liveChannels(of member: Member) -> (outputs: Int, inputs: Int)? {
        guard let id = CA.deviceID(forUID: member.uid) else { return nil }
        return (CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput), CA.channelCount(id, scope: kAudioObjectPropertyScopeInput))
    }

    /// The combined device's channel names: where each plays; a placeholder, or an interface
    /// (channel) that isn't there now, marked.
    func channelNames(inputs: Bool) -> [String] {
        channels(inputs: inputs).enumerated().map { number, channel in
            guard let name = channelName(channel, inputs: inputs) else {
                return inputs ? String(localized: "Input \(number + 1) (placeholder)") : String(localized: "Output \(number + 1) (placeholder)")
            }
            return physicalIndex(channel, inputs: inputs) == nil ? String(localized: "\(name) (not there)") : name
        }
    }

    /// Where the interfaces there begin in the aggregate MasterChain makes of them (in order).
    private func offsets(inputs: Bool) -> [String: (offset: Int, count: Int)] {
        var result: [String: (Int, Int)] = [:]
        var offset = 0
        for uid in presentUIDs {
            guard let id = CA.deviceID(forUID: uid) else { continue }
            let count = CA.channelCount(id, scope: inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
            result[uid] = (offset, count)
            offset += count
        }
        return result
    }

    private func physicalIndex(_ channel: Channel, inputs: Bool, offsets known: [String: (offset: Int, count: Int)]? = nil) -> Int? {
        guard let device = channel.device, let index = channel.index,
              let place = (known ?? offsets(inputs: inputs))[device], index < place.count else { return nil }
        return place.offset + index
    }

    /// For each channel of the combined device (outputs or inputs): its channel on the aggregate
    /// made of the interfaces there (in order), or -1 for a placeholder or one not there now.
    func channelMap(inputs: Bool) -> [Int] {
        let known = offsets(inputs: inputs)
        return channels(inputs: inputs).map { physicalIndex($0, inputs: inputs, offsets: known) ?? -1 }
    }

    /// Makes (or makes anew) the aggregate device of the members there. Returns an error text.
    @discardableResult
    func apply() -> String? {
        Self.destroyDevice()
        guard publishes else { return nil }
        let uids = presentUIDs
        // None there: no device for other applications; MasterChain plays on placeholders.
        guard !uids.isEmpty else { return nil }
        let clock = clock(among: uids)
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.name,
            kAudioAggregateDeviceUIDKey: Self.uid,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceIsPrivateKey: false,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: uids.map { uid in
                [kAudioSubDeviceUIDKey: uid, kAudioSubDeviceDriftCompensationKey: uid != clock] as [String: Any]
            },
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        return status == noErr ? nil : String(localized: "The combined device couldn't be made (\(describeOSStatus(status))).")
    }

    /// Whether the aggregate device is made of exactly the members there (else it is made anew).
    var deviceIsCurrent: Bool {
        guard publishes else { return CA.deviceID(forUID: Self.uid) == nil }
        return CA.aggregateSubDevices(ofUID: Self.uid)?.uids == presentUIDs
    }

    static func destroyDevice() {
        if let id = CA.deviceID(forUID: uid) {
            AudioHardwareDestroyAggregateDevice(id)
        }
    }
}
