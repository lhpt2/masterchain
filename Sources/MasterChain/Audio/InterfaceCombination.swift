import CoreAudio
import Foundation
import MasterChainCore

/// The combination as kept and as Core Audio has it (its data and rules: MasterChainCore).
extension InterfaceCombination {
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

    private static let defaultsKey = "interfaceCombination"

    static var current: InterfaceCombination? {
        get {
            Stored.defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(InterfaceCombination.self, from: $0) }
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                Stored.defaults.set(data, forKey: defaultsKey)
            } else {
                Stored.defaults.removeObject(forKey: defaultsKey)
            }
        }
    }

    static func isPresent(_ uid: String) -> Bool {
        CA.deviceID(forUID: uid) != nil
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
