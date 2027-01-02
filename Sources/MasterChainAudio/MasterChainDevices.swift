import AppKit
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation

/// Audio devices MasterChain makes for other applications to play to – a browser tab (with an
/// extension that sets its output device), an app's own output setting. Each is an aggregate
/// device visible to all applications ("MasterChain Tab 1" …), wrapping the interface; in the
/// mixer, a source "MasterChain Tab n" takes whatever plays to it (muted on the device itself,
/// it plays through its mixes). Without MasterChain running, it plays on the interface as is.
///
/// They keep the same UID, so applications find the device they chose again.
package enum MasterChainDevices {
    package static let uidPrefix = "de.masterchain.device."
    /// How many standard devices there are (Tab 1, 2, …): the number chosen in the settings, or
    /// none when they aren't made by default (devices can still be added by hand).
    package static var standardCount: Int {
        guard createByDefault else { return 0 }
        return min(max(Stored.int(Keys.masterChainDeviceCount, defaultCount), 1), maxCount)
    }

    /// The number of standard devices without a choice.
    package static let defaultCount = 4

    /// Whether the standard devices are made by default (at launch, and when the settings say so).
    package static var createByDefault: Bool {
        Stored.bool(Keys.masterChainDevicesByDefault, true)
    }

    /// At most this many devices (the standard ones and the added ones).
    package static let maxCount = 16

    /// The system output while MasterChain runs (Settings → Audio). It never goes away like an
    /// interface, its channels never change – the tap never has to follow anything. Always made with the others, not removable, not a source of its own (the
    /// stereo mix is what plays to it).
    package static let systemUID = uidPrefix + "system"
    package static let systemName = "MasterChain System"

    /// What a process playing to "MasterChain System" may be said to play to: the device, or
    /// one of its sub-devices – Core Audio names the one it is made on (e.g. BlackHole) for
    /// some applications (Electron's, e.g. VacuumTube), which then counted as playing elsewhere:
    /// left out of the stereo mix, in no mix, silent.
    package static func systemDeviceUIDs() -> Set<String> {
        Set([systemUID] + (CA.aggregateSubDevices(ofUID: systemUID)?.uids ?? []))
    }

    package static func uid(_ number: Int) -> String {
        uidPrefix + "tab\(number)"
    }

    /// A device's number from its UID (nil: not a MasterChain device).
    package static func number(ofUID uid: String) -> Int? {
        guard uid.hasPrefix(uidPrefix + "tab") else { return nil }
        return Int(uid.dropFirst((uidPrefix + "tab").count))
    }

    private static let addedKey = "masterChainAddedDevices"

    /// Numbers of the devices added to the standard ones (5, 6, …), kept.
    private static var added: Set<Int> {
        get { Set((Stored.defaults.array(forKey: addedKey) as? [Int] ?? []).filter { $0 > standardCount && $0 <= maxCount }) }
        set { Stored.defaults.set(newValue.sorted(), forKey: addedKey) }
    }

    /// The numbers of the devices there should be: the standard ones (if they are made by default) and the added ones.
    package static var numbers: [Int] {
        (standardCount > 0 ? Array(1 ... standardCount) : []) + added.sorted()
    }

    /// How many devices there should be.
    package static var count: Int {
        numbers.count
    }

    /// Whether a device is one of the added ones (those can be removed).
    package static func isAdded(_ uid: String) -> Bool {
        number(ofUID: uid).map { $0 > standardCount } ?? false
    }

    /// Adds a device (the lowest free number after the standard ones) and makes it on the
    /// interface with this UID. Returns an error text if it couldn't be made.
    @discardableResult
    package static func add(on interfaceUID: String) -> String? {
        defer { forgetUsable() }
        guard let number = (standardCount + 1 ... maxCount).first(where: { !added.contains($0) }) else {
            return String(localized: "There are \(maxCount) MasterChain devices already.")
        }
        added.insert(number)
        return create(on: interfaceUID)
    }

    /// Removes an added device (the standard ones stay). Applications playing to it go back
    /// to their default output.
    package static func removeAdded(_ uid: String) {
        defer { forgetUsable() }
        guard let number = Self.number(ofUID: uid), number > standardCount else { return }
        added.remove(number)
        if let id = CA.deviceID(forUID: uid) {
            AudioHardwareDestroyAggregateDevice(id)
        }
    }

    /// The device's name: the one given to it (kept, so a device made anew gets it again), or
    /// "MasterChain Tab n".
    package static func name(_ number: Int) -> String {
        customNames[uid(number)] ?? "MasterChain Tab \(number)"
    }

    private static let namesKey = "masterChainDeviceNames"

    @Default(namesKey, [:]) private static var customNames: [String: String]

    /// Renames a device (empty: its default name): in place if macOS lets it, else made anew
    /// under the new name (`madeAnew`). `error`: a text if macOS refused.
    @discardableResult
    package static func rename(_ deviceUID: String, to newName: String) -> (error: String?, madeAnew: Bool) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = customNames
        names[deviceUID] = trimmed.isEmpty ? nil : trimmed
        customNames = names
        guard let number = Self.number(ofUID: deviceUID), let id = CA.deviceID(forUID: deviceUID) else { return (nil, false) }
        var value = name(number) as CFString
        var address = CA.address(kAudioObjectPropertyName)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<CFString>.size), $0)
        }
        Log.audio.note("renaming %@ to %@: %d", deviceUID, name(number), status)
        if status == noErr, CA.string(id, kAudioObjectPropertyName) == name(number) {
            return (nil, false)
        }
        // macOS doesn't rename it in place: make it anew under the new name (same UID, so
        // applications find it again; ones playing to it now stop).
        guard let interface = CA.aggregateSubDevices(ofUID: deviceUID)?.main else {
            return (String(localized: "The device could not be renamed (\(describeOSStatus(status)))."), false)
        }
        AudioHardwareDestroyAggregateDevice(id)
        return (create(on: interface), true)
    }

    /// A device's name by its UID (the UID if it isn't there).
    package static func displayName(ofUID uid: String) -> String {
        CA.deviceID(forUID: uid).flatMap { CA.string($0, kAudioObjectPropertyName) } ?? uid
    }

    /// The MasterChain devices there are now (UID, name), in order.
    package static func existing() -> [(uid: String, name: String)] {
        CA.allDeviceIDs().compactMap { id -> (uid: String, name: String)? in
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID), uid.hasPrefix(uidPrefix) else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid)
        }
        .sorted { (number(ofUID: $0.uid) ?? 0, $0.uid) < (number(ofUID: $1.uid) ?? 0, $1.uid) }
    }

    /// The MasterChain devices other applications can play to (with output channels).
    /// Read in the background at most every two seconds (the mixer asks every two seconds,
    /// twice; Core Audio on the main thread made it stutter). The first time right here.
    package static func usable() -> [(uid: String, name: String)] {
        usableCache.lock.lock()
        defer { usableCache.lock.unlock() }
        let now = Date()
        if usableCache.time == .distantPast {
            usableCache.devices = readUsable()
            usableCache.time = now
        } else if now.timeIntervalSince(usableCache.time) > 2, !usableCache.reading {
            usableCache.reading = true
            DispatchQueue.global(qos: .utility).async {
                let devices = readUsable()
                usableCache.lock.lock()
                usableCache.devices = devices
                usableCache.time = Date()
                usableCache.reading = false
                usableCache.lock.unlock()
            }
        }
        return usableCache.devices
    }

    /// After creating or removing devices: read anew next time, right away.
    package static func forgetUsable() {
        usableCache.lock.lock()
        usableCache.time = .distantPast
        usableCache.lock.unlock()
    }

    private final class UsableCache: @unchecked Sendable {
        package let lock = NSLock()
        package var devices: [(uid: String, name: String)] = []
        package var time = Date.distantPast
        package var reading = false
    }

    private static let usableCache = UsableCache()

    private static func readUsable() -> [(uid: String, name: String)] {
        existing().filter { device in
            device.uid != systemUID && CA.deviceID(forUID: device.uid).map { CA.channelCount($0, scope: kAudioObjectPropertyScopeOutput) > 0 } ?? false
        }
    }

    /// Makes the devices that aren't there yet, on the interface with this UID (their clock).
    /// One without output channels (made on an aggregate device, which can't be inside another)
    /// is made anew. Returns an error text if one couldn't be made.
    @discardableResult
    package static func create(on chosenUID: String) -> String? {
        defer { forgetUsable() }
        // An aggregate device (e.g. interface + BlackHole) can't be part of another one: use
        // its main device, the interface.
        let outputUID = CA.aggregateSubDevices(ofUID: chosenUID)?.main ?? chosenUID
        // Not on the interface MasterChain plays to (and captures the system output of): what a
        // tab plays to a MasterChain device would reach the interface too and be captured a
        // second time with the browser's own audio.
        let interfaceUID = baseDevice(avoiding: outputUID)
        for device in existing() {
            guard let id = CA.deviceID(forUID: device.uid) else { continue }
            let noOutputs = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) == 0
            guard noOutputs else { continue }
            Log.audio.note("%@ has no outputs, making it anew", device.name)
            AudioHardwareDestroyAggregateDevice(id)
        }
        // Handed to the stereo mix's device when MasterChain quit last (`handOver`): back on
        // their own device.
        for device in existing() {
            // (Also one on the interface: what plays to it would be captured twice.)
            guard let id = CA.deviceID(forUID: device.uid), let main = CA.aggregateSubDevices(ofUID: device.uid)?.main,
                  main != interfaceUID else { continue }
            Log.audio.note("%@ is on %@; back on %@", device.name, main, interfaceUID)
            setSubDevice(interfaceUID, on: id)
        }
        let there = Set(existing().map(\.uid))
        for (uid, name) in numbers.map({ (uid($0), name($0)) }) + [(systemUID, systemName)] where !there.contains(uid) {
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: name,
                kAudioAggregateDeviceUIDKey: uid,
                kAudioAggregateDeviceMainSubDeviceKey: interfaceUID,
                // Visible to other applications (they play to it).
                kAudioAggregateDeviceIsPrivateKey: false,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: interfaceUID]],
            ]
            var id = AudioObjectID(kAudioObjectUnknown)
            let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
            Log.audio.note("creating %@ on %@: %d (device %u)", name, interfaceUID, status, id)
            if status != noErr {
                return String(localized: "\(name) could not be created (\(describeOSStatus(status))).")
            }
            // Some systems leave a new aggregate without its sub-device (no channels): set it
            // once more on the device itself.
            setSubDevice(interfaceUID, on: id)
        }
        return nil
    }

    /// Sets an aggregate device's sub-device and clock device.
    private static func setSubDevice(_ uid: String, on device: AudioObjectID) {
        var list = [uid] as CFArray
        var address = CA.address(kAudioAggregateDevicePropertyFullSubDeviceList)
        // Core Audio takes a pointer to the reference (a CFArrayRef, a CFStringRef).
        let listStatus = withUnsafeMutablePointer(to: &list) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0)
        }
        var main = uid as CFString
        address = CA.address(kAudioAggregateDevicePropertyMainSubDevice)
        let mainStatus = withUnsafeMutablePointer(to: &main) {
            AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<CFString>.size), $0)
        }
        Log.audio.note("sub-device %@ set: %d, clock: %d, outputs now %ld", uid, listStatus, mainStatus,
                       CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput))
    }

    /// The device MasterChain's devices are made on – they have its output channels, so an
    /// application plays as many to them as it has (surround only on one with enough): the one
    /// chosen in the settings (`Keys.masterChainBaseDevice`), else one that isn't the
    /// interface – the Mac's own output, else BlackHole, else any other; the interface only if
    /// there is nothing else. MasterChain mutes what plays to its devices anyway; without it
    /// running, that's where a tab plays (BlackHole would pass it on to whatever records from it).
    package static func baseDevice(avoiding interfaceUID: String) -> String {
        let candidates = baseCandidates(avoiding: interfaceUID)
        return (candidates.first { $0.uid == Stored.defaults.string(forKey: Keys.masterChainBaseDevice) }
            ?? candidates.first { $0.builtIn }
            ?? candidates.first { $0.name.localizedCaseInsensitiveContains("BlackHole") }
            ?? candidates.first)?.uid ?? interfaceUID
    }

    /// The devices they can be made on (not the interface, nothing of MasterChain's, no
    /// aggregate), with their output channels.
    package static func baseCandidates(avoiding interfaceUID: String?) -> [(uid: String, name: String, channels: Int, builtIn: Bool)] {
        CA.allDeviceIDs().compactMap { id in
            let channels = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID), uid != interfaceUID,
                  !uid.hasPrefix(uidPrefix), !uid.hasPrefix(StereoRouter.aggregateUIDPrefix),
                  CA.aggregateSubDevices(ofUID: uid) == nil, channels >= 2 else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid, channels,
                    CA.uint32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn)
        }
    }

    /// MasterChain quits: what plays to its devices goes on to the device the stereo mix took it
    /// from (it plays there as if MasterChain had never been in between), not to the device they
    /// wait on while it runs. At the next start they go back (`create`).
    package static func handOver(to deviceUID: String) {
        let target = CA.aggregateSubDevices(ofUID: deviceUID)?.main ?? deviceUID
        guard !target.hasPrefix(uidPrefix), !target.hasPrefix(StereoRouter.aggregateUIDPrefix),
              CA.deviceID(forUID: target) != nil else { return }
        for device in existing() {
            guard let id = CA.deviceID(forUID: device.uid), CA.aggregateSubDevices(ofUID: device.uid)?.main != target else { continue }
            Log.audio.note("quitting – %@ goes on to %@", device.name, target)
            setSubDevice(target, on: id)
        }
    }

    /// MasterChain starts playing on this device: its devices back on the device they wait on (after
    /// `handOver` at the last quit, or one that ended up on the interface).
    package static func takeBack(playingOn chosenUID: String) {
        let outputUID = CA.aggregateSubDevices(ofUID: chosenUID)?.main ?? chosenUID
        let base = baseDevice(avoiding: outputUID)
        for device in existing() {
            guard let id = CA.deviceID(forUID: device.uid), let main = CA.aggregateSubDevices(ofUID: device.uid)?.main,
                  main != base else { continue }
            Log.audio.note("%@ is on %@; back on %@", device.name, main, base)
            setSubDevice(base, on: id)
        }
    }

    /// Removes all MasterChain devices.
    package static func remove() {
        defer { forgetUsable() }
        for device in existing() {
            if let id = CA.deviceID(forUID: device.uid) {
                AudioHardwareDestroyAggregateDevice(id)
            }
        }
    }
}
