import CoreAudio
import Foundation

/// An interface's own output level per channel (its driver's volume control), where it has one
/// that can be set: MasterChain's output faders set it instead of scaling the signal (Settings →
/// Audio; "Always use MasterChain's own volume" turns it off).
package enum HardwareVolume {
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

    /// The element whose level sets the interface's channel (1-based): the channel's own, else
    /// the interface's main level (element 0 – Bluetooth speakers and headphones often have only
    /// that); nil if neither can be set.
    package static func element(_ id: AudioObjectID, channel: Int) -> Int? {
        if settable(id, kAudioDevicePropertyVolumeScalar, channel: channel) { return channel }
        if settable(id, kAudioDevicePropertyVolumeScalar, channel: 0) { return 0 }
        return nil
    }

    /// Whether the interface's channel (1-based) has a level that can be set (its own or the
    /// interface's main level).
    package static func canSet(_ id: AudioObjectID, channel: Int) -> Bool {
        element(id, channel: channel) != nil
    }

    /// Sets the channel's level (0…1, the driver's own scale) and mute – on the interface's main
    /// level where the channel has none of its own.
    package static func set(_ id: AudioObjectID, channel requested: Int, level: Double, muted: Bool) {
        guard let channel = element(id, channel: requested) else { return }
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

    /// The level (0…1) and mute of an element.
    package static func read(_ id: AudioObjectID, element: Int) -> (level: Double, muted: Bool)? {
        var addr = address(kAudioDevicePropertyVolumeScalar, channel: element)
        var scalar: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &scalar) == noErr else { return nil }
        var muteAddr = address(kAudioDevicePropertyMute, channel: element)
        var mute: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        let muted = AudioObjectHasProperty(id, &muteAddr)
            && AudioObjectGetPropertyData(id, &muteAddr, 0, nil, &muteSize, &mute) == noErr && mute != 0
        return (Double(scalar), muted)
    }

    /// Calls `changed` (main queue) when the element's level or mute changes – on the hardware,
    /// in the system, or by us; returns how to stop.
    package static func watch(_ id: AudioObjectID, element: Int, changed: @escaping () -> Void) -> () -> Void {
        var stops: [() -> Void] = []
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            var addr = address(selector, channel: element)
            guard AudioObjectHasProperty(id, &addr) else { continue }
            let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
            guard AudioObjectAddPropertyListenerBlock(id, &addr, .main, block) == noErr else { continue }
            stops.append {
                var addr = address(selector, channel: element)
                AudioObjectRemovePropertyListenerBlock(id, &addr, .main, block)
            }
        }
        return { stops.forEach { $0() } }
    }
}
