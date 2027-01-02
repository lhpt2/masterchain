import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation

/// Error from a Core Audio call.
package struct CoreAudioError: LocalizedError {
    package let operation: String
    package let status: OSStatus

    package var errorDescription: String? {
        String(localized: "\(operation) failed (\(describeOSStatus(status)))")
    }
}

@inline(__always)
package func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw CoreAudioError(operation: operation, status: status) }
}

/// An audio output device as shown in the device picker.
package struct OutputDevice: Identifiable, Hashable {
    package let id: AudioDeviceID
    package let uid: String
    package let name: String
    /// Display name per output channel (driver name or "Output N").
    package let channelNames: [String]
    /// Display name per input channel (driver name or "Input N"); routes can play one of them.
    package var inputNames: [String] = []

    /// (Written out: a struct's own initializer isn't seen outside its module.)
    package init(id: AudioDeviceID, uid: String, name: String, channelNames: [String], inputNames: [String] = []) {
        self.id = id
        self.uid = uid
        self.name = name
        self.channelNames = channelNames
        self.inputNames = inputNames
    }

    package var outputChannels: Int {
        channelNames.count
    }
}

extension [OutputDevice] {
    /// Each device's name once: identical ones (two interfaces of the same model) numbered in the
    /// order of their UIDs ("Scarlett 2i2", "Scarlett 2i2 (2)") – the names the settings, the
    /// mixer and the channel names show, so each channel's name says which interface it is on.
    package func uniquelyNamed() -> [OutputDevice] {
        var byName: [String: [String]] = [:]
        for device in self {
            byName[device.name, default: []].append(device.uid)
        }
        return map { device in
            guard let uids = byName[device.name], uids.count > 1,
                  let place = uids.sorted().firstIndex(of: device.uid), place > 0 else { return device }
            return OutputDevice(id: device.id, uid: device.uid, name: "\(device.name) (\(place + 1))",
                                channelNames: device.channelNames, inputNames: device.inputNames)
        }
    }
}

/// Names of your own for an interface's outputs and inputs (Settings → Audio), per interface
/// and channel; they replace the driver's names everywhere.
package enum ChannelNaming {
    private static let key = "channelNames"

    @Default(key, [:]) private static var all: [String: [String: String]]

    private static func channelKey(_ channel: Int, inputs: Bool) -> String {
        (inputs ? "in" : "out") + String(channel)
    }

    /// All names given (for scenes).
    package static var exported: [String: [String: String]] {
        all
    }

    /// Names from a scene: they replace the ones of the interfaces it names (others stay).
    package static func imported(_ names: [String: [String: String]]) {
        var current = all
        for (device, channels) in names {
            current[device] = channels.isEmpty ? nil : channels
        }
        all = current
        for device in names.keys {
            writeToDevice(device)
        }
    }

    /// The names given to an interface's channels go with it (recognized under another UID: on
    /// another USB port).
    package static func move(from old: String, to new: String) {
        var current = all
        guard let names = current.removeValue(forKey: old), current[new] == nil else { return }
        current[new] = names
        all = current
    }

    /// The name given to a channel (1-based), if any.
    package static func name(device: String, channel: Int, inputs: Bool) -> String? {
        all[device]?[channelKey(channel, inputs: inputs)]
    }

    /// "Write channel names to the device": your names also go to the device itself, where its
    /// driver gives only standard names and lets them be set.
    @Default(Keys.channelNamesToDevice, false) package static var writesToDevice: Bool

    /// Your names onto the device (see `writesToDevice`); for the combination, onto the
    /// interfaces' channels they play on. Returns how many it took.
    @discardableResult
    package static func writeToDevice(_ uid: String) -> Int {
        guard writesToDevice else { return 0 }
        var written = 0
        for inputs in [false, true] {
            let scope = inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
            let names = all[uid] ?? [:]
            for (key, name) in names where key.hasPrefix(inputs ? "in" : "out") {
                guard let channel = Int(key.dropFirst(inputs ? 2 : 3)) else { continue }
                // Where it is on hardware: the device's own channel, or the combination's.
                var targets: [(String, Int)] = []
                if InterfaceCombination.isCombined(uid), let combination = InterfaceCombination.current {
                    let channels = combination.channels(inputs: inputs)
                    if channel - 1 < channels.count, let device = channels[channel - 1].device, let index = channels[channel - 1].index {
                        targets.append((device, index + 1))
                    }
                } else {
                    targets.append((uid, channel))
                }
                for (deviceUID, number) in targets {
                    let writtenKey = "\(deviceUID)|\(inputs ? "in" : "out")|\(number)"
                    var ours = Stored.defaults.dictionary(forKey: Keys.channelNamesWritten) as? [String: String] ?? [:]
                    guard let id = CA.deviceID(forUID: deviceUID) else { continue }
                    let current = CA.channelName(id, channel: number, scope: scope)
                    // Only over a standard name, or one written here before.
                    guard CA.isStandardChannelName(current, channel: number) || (current != nil && current == ours[writtenKey]),
                          current != name, CA.canSetChannelName(id, channel: number, scope: scope) else { continue }
                    if CA.setChannelName(id, channel: number, scope: scope, name) {
                        written += 1
                        ours[writtenKey] = name
                        Stored.defaults.set(ours, forKey: Keys.channelNamesWritten)
                    }
                }
            }
        }
        return written
    }

    /// Sets (or, empty, removes) a channel's own name.
    package static func set(_ name: String, device: String, channel: Int, inputs: Bool) {
        var names = all
        var device_ = names[device] ?? [:]
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        device_[channelKey(channel, inputs: inputs)] = trimmed.isEmpty ? nil : trimmed
        names[device] = device_.isEmpty ? nil : device_
        all = names
    }

    /// The names with the ones given replacing the driver's ("3: Kick").
    package static func apply(_ names: [String], device: String, inputs: Bool) -> [String] {
        names.enumerated().map { index, original in
            name(device: device, channel: index + 1, inputs: inputs).map { "\(index + 1): \($0)" } ?? original
        }
    }
}

package enum CA {
    package static let system = AudioObjectID(kAudioObjectSystemObject)

    package static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress
    {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    package static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        string(object, address(selector))
    }

    package static func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var addr = address
        guard AudioObjectHasProperty(object, &addr) else { return nil }
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// If the device with this UID is an aggregate device (e.g. an interface plus BlackHole,
    /// made in Audio MIDI Setup): its sub-devices' UIDs in order, and its main (clock) device.
    /// `nil` for ordinary devices. MasterChain builds its own aggregate from these, because an
    /// aggregate device inside another one doesn't play.
    package static func aggregateSubDevices(ofUID uid: String) -> (uids: [String], main: String)? {
        guard let device = allDeviceIDs().first(where: { string($0, kAudioDevicePropertyDeviceUID) == uid }) else { return nil }
        var addr = address(kAudioAggregateDevicePropertyFullSubDeviceList)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        var value: Unmanaged<CFArray>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value,
              let uids = value.takeRetainedValue() as? [String], !uids.isEmpty else { return nil }
        let main = string(device, kAudioAggregateDevicePropertyMainSubDevice).flatMap { uids.contains($0) ? $0 : nil } ?? uids[0]
        return (uids, main)
    }

    /// Sets a Float64 property (e.g. a device's nominal sample rate); true if it was taken.
    @discardableResult
    package static func setDouble(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: Double) -> Bool {
        var addr = address(selector)
        var value = value
        return AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<Double>.size), &value) == noErr
    }

    package static func double(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var addr = address(selector)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    package static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    package static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, listPtr) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(listPtr).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// All devices with at least two output channels (excluding our own private aggregates).
    package static func outputDevices() -> [OutputDevice] {
        allDeviceIDs().compactMap { id in
            // Mono outputs too (Bluetooth speakers often have one channel, and headsets while
            // their microphone is in use).
            let channels = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            guard channels >= 1,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(StereoRouter.aggregateUIDPrefix),
                  !uid.hasPrefix(MasterChainDevices.uidPrefix) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            let names = (1 ... channels).map { channel in
                channelDisplayName(channel: channel,
                                   driverName: channelName(id, channel: channel, scope: kAudioObjectPropertyScopeOutput),
                                   fallback: { String(localized: "Output \($0)") })
            }
            let inputs = channelCount(id, scope: kAudioObjectPropertyScopeInput)
            let inputNames = inputs > 0 ? (1 ... inputs).map { channel in
                channelDisplayName(channel: channel,
                                   driverName: channelName(id, channel: channel, scope: kAudioObjectPropertyScopeInput),
                                   fallback: { String(localized: "Input \($0)") })
            } : []
            // MasterChain's combination of interfaces: its channels as combined, missing
            // interfaces' ones included (they keep their places).
            if InterfaceCombination.isCombined(uid), let combination = InterfaceCombination.current, !combination.members.isEmpty {
                // Names: your own, else the ones set on the aggregate device (Audio MIDI Setup),
                // else the interfaces' (driver) names.
                func names(inputs: Bool) -> [String] {
                    let scope = inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
                    let map = combination.channelMap(inputs: inputs)
                    let base = combination.channelNames(inputs: inputs)
                    let channels = combination.channels(inputs: inputs)
                    let fromAggregate = base.enumerated().map { number, original -> String in
                        // The interface channel's own name comes first.
                        if number < channels.count, !(channels[number].name ?? "").isEmpty {
                            return "\(number + 1): \(original)"
                        }
                        if number < channels.count, let device = channels[number].device, let index = channels[number].index,
                           ChannelNaming.name(device: device, channel: index + 1, inputs: inputs) != nil
                        {
                            return "\(number + 1): \(original)"
                        }
                        guard number < map.count, map[number] >= 0,
                              let set = channelName(id, channel: map[number] + 1, scope: scope)?.trimmingCharacters(in: .whitespaces),
                              !set.isEmpty else { return original }
                        return "\(number + 1): \(set)"
                    }
                    return ChannelNaming.apply(fromAggregate, device: uid, inputs: inputs)
                }
                return OutputDevice(id: id, uid: uid, name: name, channelNames: names(inputs: false), inputNames: names(inputs: true))
            }
            return OutputDevice(id: id, uid: uid, name: name, channelNames: ChannelNaming.apply(names, device: uid, inputs: false),
                                inputNames: ChannelNaming.apply(inputNames, device: uid, inputs: true))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        .uniquelyNamed()
    }

    // MARK: Devices recognized wherever they are plugged in

    /// A device's identity without where it is plugged in. macOS names a USB audio device
    /// `AppleUSBAudioEngine:<maker>:<product>:<serial or USB location>:<interfaces>`; a device
    /// without a serial number gets its USB port's location there, so the same interface on
    /// another port has another UID. Without that part, it is the same. Other UIDs as they are.
    package static func portIndependentKey(_ uid: String) -> String {
        let parts = uid.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 5, parts[0] == "AppleUSBAudioEngine" else { return uid }
        return (parts[0 ..< 3] + parts[4...]).joined(separator: ":")
    }

    /// Whether identical devices (the same model) on different USB ports count as different ones
    /// (Settings → Audio). Off: an interface is recognized on any port.
    package static var devicesByPort: Bool {
        Stored.defaults.bool(forKey: Keys.devicesByPort)
    }

    /// The UIDs of all devices there now.
    package static func allDeviceUIDs() -> [String] {
        allDeviceIDs().compactMap { string($0, kAudioDevicePropertyDeviceUID) }
    }

    /// The device there now that a saved UID means: itself, else (devices not told apart by port)
    /// the same model on another port – one not `claimed` by another saved UID.
    package static func presentUID(for saved: String, among present: [String], claimed: Set<String>) -> String? {
        if present.contains(saved) {
            return saved
        }
        guard !devicesByPort else { return nil }
        let key = portIndependentKey(saved)
        guard key != saved else { return nil }
        return present.first { $0 != saved && !claimed.contains($0) && portIndependentKey($0) == key }
    }

    /// Channel name as reported by the driver (e.g. "Line Out 3"). Many drivers report none.
    package static func channelName(_ device: AudioDeviceID, channel: Int, scope: AudioObjectPropertyScope) -> String? {
        let addr = address(kAudioObjectPropertyElementName, scope: scope, element: AudioObjectPropertyElement(channel))
        guard let name = string(device, addr)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }

    /// The sample rates a device can run at (each range's ends and the usual rates in between).
    package static func availableSampleRates(_ device: AudioDeviceID) -> [Double] {
        var addr = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        let usual: [Double] = [44100, 48000, 88200, 96000, 176_400, 192_000, 352_800, 384_000]
        var rates = Set<Double>()
        for range in ranges {
            if range.mMinimum == range.mMaximum {
                rates.insert(range.mMinimum)
            } else {
                for rate in usual where rate >= range.mMinimum && rate <= range.mMaximum {
                    rates.insert(rate)
                }
            }
        }
        return rates.sorted()
    }

    /// Whether a channel's name can be set on the device (most drivers don't allow it).
    package static func canSetChannelName(_ device: AudioDeviceID, channel: Int, scope: AudioObjectPropertyScope) -> Bool {
        var addr = address(kAudioObjectPropertyElementName, scope: scope, element: AudioObjectPropertyElement(channel))
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    /// Sets a channel's name on the device; true if it took it.
    @discardableResult
    package static func setChannelName(_ device: AudioDeviceID, channel: Int, scope: AudioObjectPropertyScope, _ name: String) -> Bool {
        var addr = address(kAudioObjectPropertyElementName, scope: scope, element: AudioObjectPropertyElement(channel))
        var value = name as CFString
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<CFString>.size), $0)
        } == noErr
    }

    /// A channel name a driver gives when it has none of its own ("", "3", "Output 3", "Out 3" …).
    package static func isStandardChannelName(_ name: String?, channel: Int) -> Bool {
        let name = (name ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty || name == String(channel) {
            return true
        }
        let standard = ["output", "out", "input", "in", "channel", "ch", "ausgang", "eingang", "kanal"]
        return standard.contains { name == "\($0) \(channel)" || name == "\($0)\(channel)" }
    }

    /// UID of the device macOS plays system audio to (System Settings → Sound → Output).
    package static func defaultOutputDeviceUID() -> String? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    /// A loopback device: a virtual one (BlackHole, Loopback, MasterChain's own devices), whose
    /// inputs carry what is played to it.
    package static func isLoopback(uid: String) -> Bool {
        if uid.hasPrefix(MasterChainDevices.uidPrefix) {
            return true
        }
        guard let id = deviceID(forUID: uid) else { return false }
        return uint32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeVirtual
    }

    package static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allDeviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// Makes a device the system output (like choosing it in System Settings → Sound).
    @discardableResult
    package static func setDefaultOutputDevice(uid: String) -> Bool {
        guard var device = deviceID(forUID: uid) else { return false }
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        return AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device) == noErr
    }

    /// Number of channels a process tap delivers.
    package static func tapChannelCount(_ tap: AudioObjectID) -> Int? {
        var addr = address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &format) == noErr,
              format.mChannelsPerFrame > 0 else { return nil }
        return Int(format.mChannelsPerFrame)
    }

    /// A tap's description as Core Audio has it now (nil if it can't tell).
    package static func tapDescription(_ tap: AudioObjectID) -> CATapDescription? {
        var addr = address(kAudioTapPropertyDescription)
        var value: Unmanaged<CATapDescription>?
        var size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue()
    }

    /// Core Audio process object of our own process (so we don't capture ourselves).
    package static func processObject(for pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }

    /// Core Audio's process objects (every process that uses audio), with their bundle IDs – a
    /// program without one (started in a terminal: mpv, sox, …) by its executable's name
    /// (`executablePrefix`, "exec:mpv").
    package static func audioProcesses() -> [(object: AudioObjectID, bundleID: String)] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            if let bundleID = string(id, kAudioProcessPropertyBundleID), !bundleID.isEmpty {
                return (id, bundleID)
            }
            guard let name = executableName(ofProcess: id), !name.isEmpty else { return nil }
            return (id, executablePrefix + name)
        }
    }

    /// The ID of a program without a bundle ID: this, then its executable's name.
    package static let executablePrefix = "exec:"

    /// A process object's executable's name (e.g. "mpv"), from its PID.
    package static func executableName(ofProcess process: AudioObjectID) -> String? {
        var pidAddr = address(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var pidSize = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(process, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid > 0 else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent
    }

    /// Programs without a bundle ID that use audio now (by their IDs, "exec:mpv"), each once.
    /// (Asked by the views: the answer is kept a second – Core Audio lists every process.)
    package static func programsWithoutBundle() -> [String] {
        programsRead.lock.lock()
        defer { programsRead.lock.unlock() }
        let now = Date()
        if now.timeIntervalSince(programsRead.time) < 1 { return programsRead.programs }
        var seen = Set<String>()
        programsRead.programs = audioProcesses().map(\.bundleID).filter { $0.hasPrefix(executablePrefix) && seen.insert($0).inserted }
        programsRead.time = now
        return programsRead.programs
    }

    private final class ProgramsRead: @unchecked Sendable {
        let lock = NSLock()
        var time = Date.distantPast
        var programs: [String] = []
    }

    private static let programsRead = ProgramsRead()

    /// The process objects of an application: the app and its helpers.
    package static func processObjects(ofApp bundleID: String,
                               in processes: [(object: AudioObjectID, bundleID: String)]) -> [AudioObjectID]
    {
        processes.filter { InputMixStorage.process($0.bundleID, belongsTo: bundleID) }.map(\.object).sorted()
    }

    /// A process Core Audio knows (diagnosis): what it is and whether it plays or records now.
    package struct AudioProcessInfo: Identifiable, Sendable {
        package let object: AudioObjectID
        package let pid: pid_t
        package let bundleID: String
        /// The executable's name (e.g. "plugin-container" for a Firefox content process).
        package let executable: String
        package let playing: Bool
        package let recording: Bool
        /// The devices it plays to now (UIDs).
        package let outputDevices: [String]
        package var id: AudioObjectID {
            object
        }
    }

    /// The devices a process does output on now (UIDs).
    package static func outputDevices(ofProcess process: AudioObjectID) -> [String] {
        var addr = address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(process, &addr),
              AudioObjectGetPropertyDataSize(process, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(process, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { string($0, kAudioDevicePropertyDeviceUID) }
    }

    package static func audioProcessInfos() -> [AudioProcessInfo] {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.map { id in
            var pidAddr = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            _ = AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &pidSize, &pid)
            var path = [CChar](repeating: 0, count: 4096)
            let executable = proc_pidpath(pid, &path, UInt32(path.count)) > 0
                ? URL(fileURLWithPath: String(cString: path)).lastPathComponent : "?"
            // A program without a bundle ID by its executable's name ("exec:mpv", as `audioProcesses`).
            let bundle = string(id, kAudioProcessPropertyBundleID) ?? ""
            return AudioProcessInfo(object: id, pid: pid,
                                    bundleID: bundle.isEmpty && executable != "?" ? executablePrefix + executable : bundle,
                                    executable: executable,
                                    playing: uint32(id, kAudioProcessPropertyIsRunningOutput) != 0,
                                    recording: uint32(id, kAudioProcessPropertyIsRunningInput) != 0,
                                    outputDevices: outputDevices(ofProcess: id))
        }
        .sorted { ($0.bundleID, $0.pid) < ($1.bundleID, $1.pid) }
    }

    /// Sets a UInt32 property (e.g. a device's buffer size); true if it was taken.
    @discardableResult
    package static func setUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: UInt32) -> Bool {
        var addr = address(selector)
        var value = value
        return AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    /// The buffer sizes a device takes (frames).
    package static func bufferFrameRange(_ object: AudioObjectID) -> ClosedRange<UInt32>? {
        var addr = address(kAudioDevicePropertyBufferFrameSizeRange)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &range) == noErr,
              range.mMinimum > 0, range.mMaximum >= range.mMinimum else { return nil }
        return UInt32(range.mMinimum) ... UInt32(range.mMaximum)
    }

    package static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var addr = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(object, &addr),
              AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    /// The channels of each of a device's streams in a scope, in order.
    package static func streamChannelCounts(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> [Int] {
        var addr = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &streams) == noErr else { return [] }
        return streams.map { stream in
            var formatAddress = address(kAudioStreamPropertyVirtualFormat)
            var format = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard AudioObjectGetPropertyData(stream, &formatAddress, 0, nil, &formatSize, &format) == noErr else { return 0 }
            return Int(format.mChannelsPerFrame)
        }
    }
}
