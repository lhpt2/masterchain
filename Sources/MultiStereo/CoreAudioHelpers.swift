import CoreAudio
import Foundation

/// Fehler aus einem Core-Audio-Aufruf.
struct CoreAudioError: LocalizedError {
    let operation: String
    let status: OSStatus

    var errorDescription: String? {
        "\(operation) fehlgeschlagen (OSStatus \(status)\(fourCC))"
    }

    private var fourCC: String {
        let n = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "" }
        return ", '\(String(decoding: bytes, as: UTF8.self))'"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw CoreAudioError(operation: operation, status: status) }
}

/// Ein Audio-Ausgabegerät, wie es in der Geräteauswahl angezeigt wird.
struct OutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    /// Anzeigename je Ausgangskanal (Treiber-Name oder "Ausgang N").
    let channelNames: [String]

    var outputChannels: Int { channelNames.count }
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        string(object, address(selector))
    }

    static func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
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

    static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, listPtr) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(listPtr).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Alle Geräte mit mindestens zwei Ausgangskanälen (ohne unsere eigenen privaten Aggregate).
    static func outputDevices() -> [OutputDevice] {
        allDeviceIDs().compactMap { id in
            let channels = channelCount(id, scope: kAudioObjectPropertyScopeOutput)
            guard channels >= 2,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(StereoRouter.aggregateUIDPrefix) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            let names = (1...channels).map { channel in
                let custom = channelName(id, channel: channel, scope: kAudioObjectPropertyScopeOutput)
                return custom.map { "\(channel): \($0)" } ?? "Ausgang \(channel)"
            }
            return OutputDevice(id: id, uid: uid, name: name, channelNames: names)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Kanalname, wie ihn der Treiber meldet (z. B. "Line Out 3"). Viele Treiber liefern keinen.
    static func channelName(_ device: AudioDeviceID, channel: Int, scope: AudioObjectPropertyScope) -> String? {
        let addr = address(kAudioObjectPropertyElementName, scope: scope, element: AudioObjectPropertyElement(channel))
        guard let name = string(device, addr)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return name
    }

    /// Core-Audio-Prozessobjekt des eigenen Prozesses (damit wir uns selbst nicht mit aufnehmen).
    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }
}
