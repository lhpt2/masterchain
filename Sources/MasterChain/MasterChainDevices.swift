import CoreAudio
import Foundation
import MasterChainCore

/// Audio devices MasterChain makes for other applications to play to – a browser tab (with an
/// extension that sets its output device), an app's own output setting. Each is an aggregate
/// device visible to all applications ("MasterChain Tab 1" …), wrapping the interface; in the
/// mixer, a source "MasterChain Tab n" takes whatever plays to it (muted on the device itself,
/// it plays through its mixes). Without MasterChain running, it plays on the interface as is.
///
/// They keep the same UID, so applications find the device they chose again.
enum MasterChainDevices {
    static let uidPrefix = "de.masterchain.device."
    static let count = 4

    static func uid(_ number: Int) -> String { uidPrefix + "tab\(number)" }
    static func name(_ number: Int) -> String { "MasterChain Tab \(number)" }

    /// The MasterChain devices there are now (UID, name), in order.
    static func existing() -> [(uid: String, name: String)] {
        CA.allDeviceIDs().compactMap { id -> (uid: String, name: String)? in
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID), uid.hasPrefix(uidPrefix) else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid)
        }
        .sorted { $0.uid < $1.uid }
    }

    /// Makes the devices that aren't there yet, on the interface with this UID (their clock).
    /// Returns an error text if one couldn't be made.
    @discardableResult
    static func create(on interfaceUID: String) -> String? {
        let there = Set(existing().map(\.uid))
        for number in 1...count where !there.contains(uid(number)) {
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: name(number),
                kAudioAggregateDeviceUIDKey: uid(number),
                kAudioAggregateDeviceMainSubDeviceKey: interfaceUID,
                // Visible to other applications (they play to it).
                kAudioAggregateDeviceIsPrivateKey: false,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: interfaceUID]],
            ]
            var id = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
            NSLog("MasterChain: creating %@ on %@: %d (device %u)", name(number), interfaceUID, status, id)
            if status != noErr {
                return String(localized: "\(name(number)) could not be created (\(describeOSStatus(status))).")
            }
        }
        return nil
    }

    /// Removes all MasterChain devices.
    static func remove() {
        for device in existing() {
            if let id = CA.deviceID(forUID: device.uid) { AudioHardwareDestroyAggregateDevice(id) }
        }
    }
}
