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

    static func isPresent(_ uid: String) -> Bool { CA.deviceID(forUID: uid) != nil }

    /// The members there now, in order.
    var presentUIDs: [String] { members.map(\.uid).filter(Self.isPresent) }

    /// Each member's channels as they are now (when there) – the names are taken over.
    mutating func refreshMembers(from devices: [OutputDevice]) {
        for index in members.indices {
            if let device = devices.first(where: { $0.uid == members[index].uid }) {
                members[index].name = device.name
                members[index].outputNames = device.channelNames
                members[index].inputNames = device.inputNames
            }
        }
    }

    /// The combination's channel names: each member's, "(not there)" for a missing one.
    func channelNames(inputs: Bool) -> [String] {
        members.flatMap { member -> [String] in
            let names = inputs ? member.inputNames : member.outputNames
            let present = Self.isPresent(member.uid)
            return names.map { name in
                present ? "\(member.name): \(name)" : String(localized: "\(member.name) (not there): \(name)")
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
        let uids = presentUIDs
        guard !uids.isEmpty else { return members.isEmpty ? nil : String(localized: "None of the combined interfaces is there.") }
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
        CA.aggregateSubDevices(ofUID: Self.uid)?.uids == presentUIDs
    }

    static func destroyDevice() {
        if let id = CA.deviceID(forUID: uid) { AudioHardwareDestroyAggregateDevice(id) }
    }
}
