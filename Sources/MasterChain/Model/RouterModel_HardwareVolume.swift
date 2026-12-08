import CoreAudio
import Foundation
import MasterChainCore

/// Output volume: on the interface's own level control where it has one, else in MasterChain.
extension RouterModel {
    /// Always MasterChain's own volume (scaling the signal), never the interfaces' (Settings →
    /// Audio). Off by default: the driver's level is set where the interface has one.
    var virtualOutputVolume: Bool {
        // On unless the interfaces' own level was chosen (opt-in: it reaches into the drivers).
        get { defaults.object(forKey: Keys.virtualOutputVolume) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: Keys.virtualOutputVolume)
            applyOutputGains()
        }
    }

    /// The interface channel (device ID, 1-based channel) an output's volume is set on, if its
    /// interface has a level of its own there (and that is wanted).
    func hardwareVolumeChannel(_ output: Int, places: [(uid: String, index: Int)?]? = nil) -> (id: AudioObjectID, channel: Int)? {
        guard !virtualOutputVolume else { return nil }
        let places = places ?? outputPlaces()
        guard output < places.count, let place = places[output], let id = CA.deviceID(forUID: place.uid),
              HardwareVolume.canSet(id, channel: place.index + 1) else { return nil }
        return (id, place.index + 1)
    }

    /// Set while interfaces' own levels were set by MasterChain (to put them back afterwards).
    static let hardwareLevelsTouchedKey = "hardwareOutputLevelsSet"

    /// Advanced (multichannel) mode: outputs as mono strips, mixes routed to single outputs.
    var advancedChannels: Bool {
        defaults.bool(forKey: Keys.advancedChannels)
    }

    /// After the advanced mode was turned on or off: the split pairs' gains and mono again.
    func advancedChannelsChanged() {
        applyOutputGains()
        router.setMonoPairs(Self.monoMask(audioState.pairVolumes, splitting: advancedChannels))
    }

    /// Whether a pair plays as two mono strips now.
    func pairIsSplit(_ pair: Int) -> Bool {
        advancedChannels && volume(for: pair).split
    }

    /// Whether an output pair's fader sets the interface's own level.
    func pairUsesHardwareVolume(_ pair: Int) -> Bool {
        hardwareVolumeChannel(pair * 2) != nil
    }

    /// The pairs' volumes onto the outputs: the interface's level where it can be set (the signal
    /// then passes at full gain), MasterChain's gain elsewhere.
    func applyOutputGains() {
        var gains = Volume.channelGains(audioState.pairVolumes, channelCount: channelCount, splitting: advancedChannels)
        // The post-fader chains hear what the interface plays: at its level where it sets it.
        var postGains = [Float](repeating: 1, count: gains.count)
        let places = outputPlaces()
        // The interfaces' levels were set here before: back to full and unmuted once
        // MasterChain scales the signal itself again (they stay where they were set otherwise).
        if virtualOutputVolume, defaults.object(forKey: Self.hardwareLevelsTouchedKey) as? Bool ?? true {
            for place in places.compactMap(\.self) {
                guard let id = CA.deviceID(forUID: place.uid), HardwareVolume.canSet(id, channel: place.index + 1) else { continue }
                HardwareVolume.set(id, channel: place.index + 1, level: 1, muted: false)
            }
            defaults.set(false, forKey: Self.hardwareLevelsTouchedKey)
        }
        for output in gains.indices {
            guard let hardware = hardwareVolumeChannel(output, places: places) else { continue }
            let pair = output / 2
            let volume = pair < audioState.pairVolumes.count ? audioState.pairVolumes[pair] : nil
            let split = advancedChannels && volume?.split == true
            HardwareVolume.set(hardware.id, channel: hardware.channel, level: volume?.level(channel: output, split: split) ?? 1,
                               muted: volume?.muted(channel: output, split: split) ?? false)
            defaults.set(true, forKey: Self.hardwareLevelsTouchedKey)
            postGains[output] = gains[output]
            gains[output] = 1
        }
        router.setChannelGains(gains)
        router.setPostGains(postGains)
    }
}
