import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation

/// The combination as kept and as Core Audio has it (its data and rules: MasterChainCore).
extension InterfaceCombination {
    /// The name of an interface's channel as last seen.
    package func channelName(_ channel: Channel, inputs: Bool) -> String? {
        // Your name for MasterChain's channel – whatever interface it is on.
        if let own = channel.name, !own.isEmpty {
            return own
        }
        return interfaceChannelName(channel, inputs: inputs)
    }

    /// The name of the interface channel a channel is on (your name for that interface channel,
    /// else the interface's and the driver's), nil for a placeholder.
    package func interfaceChannelName(_ channel: Channel, inputs: Bool) -> String? {
        guard let device = channel.device, let index = channel.index,
              let member = members.first(where: { $0.uid == device }) else { return nil }
        // The interface channel's own name (Settings → Channel names) – one name for both.
        if let own = ChannelNaming.name(device: device, channel: index + 1, inputs: inputs) {
            return own
        }
        let names = inputs ? member.inputNames : member.outputNames
        // Only numbered by the driver ("Output 3"): the interface's name and the number –
        // "Scarlett 3", not "Scarlett: Output 3".
        guard index < names.count, !Self.isNumbered(names[index], channel: index + 1, inputs: inputs) else {
            return "\(member.name) \(index + 1)"
        }
        return "\(member.name): \(names[index])"
    }

    /// Whether a channel's name is only its number ("Output 3", "Input 3" – in English or as shown).
    private static func isNumbered(_ name: String, channel: Int, inputs: Bool) -> Bool {
        let numbered = inputs ? ["Input \(channel)", String(localized: "Input \(channel)")]
            : ["Output \(channel)", String(localized: "Output \(channel)")]
        return numbered.contains(name) || name == String(channel)
    }

    private static let defaultsKey = "interfaceCombination"

    private static let lastDecoded = LastDecoded()

    package static var current: InterfaceCombination? {
        get {
            // Read by the views: decoded once per change of what is stored.
            let data = Stored.defaults.data(forKey: defaultsKey)
            return lastDecoded.answer(for: data) { data.flatMap { try? JSONDecoder().decode(InterfaceCombination.self, from: $0) } }
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                Stored.defaults.set(data, forKey: defaultsKey)
            } else {
                Stored.defaults.removeObject(forKey: defaultsKey)
            }
        }
    }

    package static func isPresent(_ uid: String) -> Bool {
        CA.deviceID(forUID: uid) != nil
    }

    /// The members there now, in order.
    package var presentUIDs: [String] {
        members.map(\.uid).filter(Self.isPresent)
    }

    /// The interfaces' names and channels as they are now (when there). The combined device's
    /// own channels stay as they are (set up once from the interfaces, then by hand).
    package mutating func refreshMembers(from devices: [OutputDevice]) {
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
    package func liveChannels(of member: Member) -> (outputs: Int, inputs: Int)? {
        guard let id = CA.deviceID(forUID: member.uid) else { return nil }
        return (CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput), CA.channelCount(id, scope: kAudioObjectPropertyScopeInput))
    }

    /// The combined device's channel names: where each plays; a placeholder, or an interface
    /// (channel) that isn't there now, marked.
    package func channelNames(inputs: Bool) -> [String] {
        channels(inputs: inputs).enumerated().map { number, channel in
            guard let name = channelName(channel, inputs: inputs) else {
                return inputs ? String(localized: "Input \(number + 1) (empty)") : String(localized: "Output \(number + 1) (empty)")
            }
            return physicalIndex(channel, inputs: inputs) == nil ? String(localized: "\(name) (n/a)") : name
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
    package func channelMap(inputs: Bool) -> [Int] {
        let known = offsets(inputs: inputs)
        return channels(inputs: inputs).map { physicalIndex($0, inputs: inputs, offsets: known) ?? -1 }
    }

    /// Makes (or makes anew) the aggregate device of the members there. Returns an error text.
    @discardableResult
    package func apply() -> String? {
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
    package var deviceIsCurrent: Bool {
        guard publishes else { return CA.deviceID(forUID: Self.uid) == nil }
        return CA.aggregateSubDevices(ofUID: Self.uid)?.uids == presentUIDs
    }

    package static func destroyDevice() {
        if let id = CA.deviceID(forUID: uid) {
            AudioHardwareDestroyAggregateDevice(id)
        }
    }
}

/// The last combination decoded, by the data it came from (thread-safe).
private final class LastDecoded: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (Data?, InterfaceCombination?)?

    func answer(for data: Data?, _ work: () -> InterfaceCombination?) -> InterfaceCombination? {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.0 == data { return last.1 }
        let value = work()
        last = (data, value)
        return value
    }
}
