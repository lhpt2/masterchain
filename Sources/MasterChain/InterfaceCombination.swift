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

    /// The members' names as they are now (when there). Their numbers of channels stay as they
    /// were set up – the layout never shifts on its own: channels a member doesn't have (now)
    /// are placeholders, ones it has beyond them are left out (`takeChannels` sets them anew).
    mutating func refreshMembers(from devices: [OutputDevice]) {
        for index in members.indices {
            guard let device = devices.first(where: { $0.uid == members[index].uid }) else { continue }
            members[index].name = device.name
            func merged(_ kept: [String], _ live: [String]) -> [String] {
                kept.indices.map { $0 < live.count ? live[$0] : kept[$0] }
            }
            members[index].outputNames = merged(members[index].outputNames, device.channelNames)
            members[index].inputNames = merged(members[index].inputNames, device.inputNames)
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

    /// The combination's channel names: each member's, "(not there)" for a missing one.
    func channelNames(inputs: Bool) -> [String] {
        members.flatMap { member -> [String] in
            let names = inputs ? member.inputNames : member.outputNames
            // A channel the interface doesn't have (now): a placeholder until it has it.
            let live = liveChannels(of: member).map { inputs ? $0.inputs : $0.outputs } ?? 0
            return names.enumerated().map { index, name in
                if Self.isPlaceholder(member.uid) { return "\(member.name): \(name)" }
                return index < live ? "\(member.name): \(name)" : String(localized: "\(member.name) (not there): \(name)")
            }
        }
    }

    /// For each channel of the combination (outputs or inputs): its channel on the aggregate
    /// made of the members there (in order), or -1 for a missing member's placeholder.
    func channelMap(inputs: Bool) -> [Int] {
        var map: [Int] = []
        var physical = 0
        for member in members {
            let count = inputs ? member.inputNames.count : member.outputNames.count
            if let id = CA.deviceID(forUID: member.uid) {
                let live = CA.channelCount(id, scope: inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
                for channel in 0..<count { map.append(channel < live ? physical + channel : -1) }
                physical += live
            } else {
                map.append(contentsOf: Array(repeating: -1, count: count))
            }
        }
        return map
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
