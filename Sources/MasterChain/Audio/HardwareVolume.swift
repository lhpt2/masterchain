import CoreAudio
import Foundation

/// An interface's own output level per channel (its driver's volume control), where it has one
/// that can be set: MasterChain's output faders set it instead of scaling the signal (Settings →
/// Audio; "Always use MasterChain's own volume" turns it off).
enum HardwareVolume {
    private static func address(_ selector: AudioObjectPropertySelector, channel: Int) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: AudioObjectPropertyElement(channel))
    }

    private static func settable(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, channel: Int) -> Bool {
        var addr = address(selector, channel: channel)
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    /// Whether the interface's channel (1-based) has a level of its own that can be set.
    static func canSet(_ id: AudioObjectID, channel: Int) -> Bool {
        settable(id, kAudioDevicePropertyVolumeScalar, channel: channel)
    }

    /// Sets the channel's level (0…1, the driver's own scale) and mute.
    static func set(_ id: AudioObjectID, channel: Int, level: Double, muted: Bool) {
        var addr = address(kAudioDevicePropertyVolumeScalar, channel: channel)
        var scalar = Float32(min(max(level, 0), 1))
        let canMute = settable(id, kAudioDevicePropertyMute, channel: channel)
        if muted, !canMute { scalar = 0 }
        // Only what changed: every set makes the driver (and Core Audio) react.
        var current: Float32 = -1
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &current) != noErr || abs(current - scalar) > 0.0005 {
            AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar)
        }
        if canMute {
            var muteAddr = address(kAudioDevicePropertyMute, channel: channel)
            var value: UInt32 = muted ? 1 : 0
            var now: UInt32 = 2
            var muteSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &muteAddr, 0, nil, &muteSize, &now) != noErr || now != value {
                AudioObjectSetPropertyData(id, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
            }
        }
    }
}
