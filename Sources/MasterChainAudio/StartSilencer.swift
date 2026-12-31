import CoreAudio
import Foundation
import MasterChainFoundation

/// While audio is (re)started, the applications would play straight to the interface for a
/// moment – unprocessed, at whatever level. A tap that mutes every process but MasterChain's own
/// keeps them silent meanwhile (Settings → Audio → Operating safety; off: as before).
@MainActor
package enum StartSilencer {
    private static var tap = AudioObjectID(kAudioObjectUnknown)
    /// A private aggregate device that reads the tap: Core Audio mutes the processes only while
    /// a tap is read, not while it merely exists.
    private static var aggregate = AudioObjectID(kAudioObjectUnknown)
    private static var ioProc: AudioDeviceIOProcID?

    /// Silent while starting (on by default).
    package static var enabled: Bool {
        Stored.defaults.object(forKey: Keys.silenceWhileStarting) as? Bool ?? true
    }

    /// Mutes all other processes until `release` (once; nothing if off).
    package static func hold() {
        guard enabled, tap == kAudioObjectUnknown else { return }
        let own = CA.processObject(for: ProcessInfo.processInfo.processIdentifier).map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: own)
        description.name = "MasterChain Start Silence"
        description.isPrivate = true
        // Muted as long as the tap exists, read or not.
        description.muteBehavior = .muted
        var id = AudioObjectID(kAudioObjectUnknown)
        if AudioHardwareCreateProcessTap(description, &id) == noErr {
            tap = id
            read(description.uuid)
            Log.audio.note("applications muted while audio starts")
            // Never for long: a start that doesn't report back doesn't keep the Mac silent.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                MainActor.assumeIsolated {
                    if tap == id { release() }
                }
            }
        }
    }

    /// Lets them play again (MasterChain's own tap has them by now, or it gave up).
    package static func release() {
        guard tap != kAudioObjectUnknown else { return }
        if aggregate != kAudioObjectUnknown {
            if let ioProc {
                AudioDeviceStop(aggregate, ioProc)
                AudioDeviceDestroyIOProcID(aggregate, ioProc)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
            ioProc = nil
        }
        AudioHardwareDestroyProcessTap(tap)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    /// Reads the tap (and throws it away) in a private aggregate device on the system output.
    private static func read(_ tapUUID: UUID) {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MasterChain Start Silence",
            kAudioAggregateDeviceUIDKey: "de.masterchain.start-silence." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUUID.uuidString] as [String: Any]],
        ]
        if let output = systemOutputUID() {
            description[kAudioAggregateDeviceMainSubDeviceKey] = output
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr else {
            Log.audio.note("start silence: no aggregate device to read its tap")
            return
        }
        aggregate = id
        var proc: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil, { _, _, _, _, _ in }) == noErr, let proc else {
            Log.audio.note("start silence: no IO proc")
            return
        }
        ioProc = proc
        if AudioDeviceStart(id, proc) != noErr {
            Log.audio.note("start silence: aggregate device not started")
        }
    }

    /// The UID of the device the system plays on.
    private static func systemOutputUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }
}
