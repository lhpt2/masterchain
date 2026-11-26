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
        var id: String { uid }
    }

    var members: [Member] = []
    /// The interface that gives the clock (nil: the first one there).
    var clockUID: String?
    /// Also an aggregate device for other applications (of the interfaces there, as Core Audio
    /// has them). MasterChain itself plays on the combination as set up, either way: its own
    /// channels (counts, placeholders) don't depend on that device.
    var publishesDevice: Bool?

    var publishes: Bool { publishesDevice ?? true }

    /// One of the combined device's channels: where it plays (an interface and its channel), or
    /// nowhere (a placeholder).
    struct Channel: Codable, Equatable {
        var device: String?
        /// 0-based, on that interface.
        var index: Int?
    }

    /// The combined device's own outputs and inputs (added and removed in Settings, each put on
    /// an interface's channel or left a placeholder). Missing (set up before): the interfaces'
    /// channels in order.
    var outputChannels: [Channel]?
    var inputChannels: [Channel]?

    /// Its channels: its own, or the interfaces' in order.
    func channels(inputs: Bool) -> [Channel] {
        if let own = inputs ? inputChannels : outputChannels { return own }
        return Self.inOrder(members, inputs: inputs)
    }

    /// The interfaces' channels one after the other.
    static func inOrder(_ members: [Member], inputs: Bool) -> [Channel] {
        members.flatMap { member in
            (inputs ? member.inputNames : member.outputNames).indices.map { Channel(device: member.uid, index: $0) }
        }
    }

    mutating func setChannels(_ channels: [Channel], inputs: Bool) {
        if inputs { inputChannels = channels } else { outputChannels = channels }
    }

    /// The name of an interface's channel as last seen.
    func channelName(_ channel: Channel, inputs: Bool) -> String? {
        guard let device = channel.device, let index = channel.index,
              let member = members.first(where: { $0.uid == device }) else { return nil }
        // The interface channel's own name (Settings → Channel names) – one name for both.
        if let own = ChannelNaming.name(device: device, channel: index + 1, inputs: inputs) { return own }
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

    static func isCombined(_ uid: String) -> Bool { uid == Self.uid }

    /// Channels without an interface (placeholders only, until you put an interface there).
    static let placeholderPrefix = "de.masterchain.placeholder."

    static func isPlaceholder(_ uid: String) -> Bool { uid.hasPrefix(placeholderPrefix) }

    /// A member's number of outputs or inputs set anew: names kept, new ones "Output n"/"Input n".
    mutating func setChannelCount(_ count: Int, of uid: String, inputs: Bool) {
        guard let index = members.firstIndex(where: { $0.uid == uid }) else { return }
        var names = inputs ? members[index].inputNames : members[index].outputNames
        let count = min(max(count, 0), 128)
        if count < names.count {
            names.removeLast(names.count - count)
        } else {
            for channel in names.count..<count {
                names.append(inputs ? String(localized: "Input \(channel + 1)") : String(localized: "Output \(channel + 1)"))
            }
        }
        if inputs { members[index].inputNames = names } else { members[index].outputNames = names }
    }

    static func isPresent(_ uid: String) -> Bool { CA.deviceID(forUID: uid) != nil }

    /// The members there now, in order.
    var presentUIDs: [String] { members.map(\.uid).filter(Self.isPresent) }

    /// The interfaces' names and channels as they are now (when there). The combined device's
    /// own channels stay as they are (set up once from the interfaces, then by hand).
    mutating func refreshMembers(from devices: [OutputDevice]) {
        if outputChannels == nil { outputChannels = Self.inOrder(members, inputs: false) }
        if inputChannels == nil { inputChannels = Self.inOrder(members, inputs: true) }
        for index in members.indices {
            guard let device = devices.first(where: { $0.uid == members[index].uid }) else { continue }
            members[index].name = device.name
            members[index].outputNames = device.channelNames
            members[index].inputNames = device.inputNames
        }
    }

    /// A member's channels as the interface has them now (its layout changes: the channels after
    /// it move).
    mutating func takeChannels(of uid: String, from devices: [OutputDevice]) {
        guard let index = members.firstIndex(where: { $0.uid == uid }),
              let device = devices.first(where: { $0.uid == uid }) else { return }
        members[index].outputNames = device.channelNames
        members[index].inputNames = device.inputNames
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
        let clock = clockUID.flatMap { uids.contains($0) ? $0 : nil } ?? uids[0]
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
        if let id = CA.deviceID(forUID: uid) { AudioHardwareDestroyAggregateDevice(id) }
    }
}
