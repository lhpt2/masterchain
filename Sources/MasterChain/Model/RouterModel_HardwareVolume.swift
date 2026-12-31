import CoreAudio
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation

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

    /// Whether an output pair's fader sets the interface's own level.
    func pairUsesHardwareVolume(_ pair: Int) -> Bool {
        hardwareVolumeChannel(pair * 2) != nil
    }

    /// The pairs' volumes onto the outputs: the interface's level where it can be set (the signal
    /// then passes at full gain), MasterChain's gain elsewhere.
    func applyOutputGains() {
        // Mute groups mute outputs too.
        let volumes = volumesApplyingGroups(audioState.pairVolumes)
        var gains = Volume.channelGains(volumes, channelCount: channelCount)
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
            let volume = pair < volumes.count ? volumes[pair] : nil
            HardwareVolume.set(hardware.id, channel: hardware.channel, level: volume?.level ?? 1, muted: volume?.muted ?? false)
            defaults.set(true, forKey: Self.hardwareLevelsTouchedKey)
            postGains[output] = gains[output]
            gains[output] = 1
        }
        router.setChannelGains(gains)
        router.setPostGains(postGains)
        watchHardwareVolumes(places: places)
    }

    /// The outputs whose volume is an interface level: by that level (device ID, element).
    private func hardwareVolumeOutputs(places: [(uid: String, index: Int)?]) -> [String: (id: AudioObjectID, element: Int, outputs: [Int])] {
        var result: [String: (id: AudioObjectID, element: Int, outputs: [Int])] = [:]
        for output in 0 ..< channelCount {
            guard let hardware = hardwareVolumeChannel(output, places: places),
                  let element = HardwareVolume.element(hardware.id, channel: hardware.channel) else { continue }
            let key = "\(hardware.id):\(element)"
            result[key, default: (hardware.id, element, [])].outputs.append(output)
        }
        return result
    }

    /// Watches the interface levels the faders set: turned on the hardware (or with the system's
    /// volume), the outputs' faders follow. Only when what is watched changes.
    private func watchHardwareVolumes(places: [(uid: String, index: Int)?]) {
        let wanted = hardwareVolumeOutputs(places: places)
        guard Set(wanted.keys) != Set(hardwareVolumeWatches.keys) else { return }
        for (key, stop) in hardwareVolumeWatches where wanted[key] == nil {
            stop()
            hardwareVolumeWatches[key] = nil
        }
        for (key, level) in wanted where hardwareVolumeWatches[key] == nil {
            let (id, element) = (level.id, level.element)
            hardwareVolumeWatches[key] = HardwareVolume.watch(id, element: element) { [weak self] in
                Task { @MainActor in self?.hardwareVolumeChanged(id: id, element: element) }
            }
        }
    }

    /// An interface level changed: the faders of the outputs on it take it (a level we set
    /// ourselves is already theirs, so nothing changes).
    private func hardwareVolumeChanged(id: AudioObjectID, element: Int) {
        guard !virtualOutputVolume, let now = HardwareVolume.read(id, element: element) else { return }
        let outputs = hardwareVolumeOutputs(places: outputPlaces())["\(id):\(element)"]?.outputs ?? []
        let own = Set(outputs.map { $0 / 2 })
        // The device's buttons also change the outputs and mixes following the volume keys, or
        // chosen mixes: by the same step (not to the same level).
        let target = audioState.deviceButtonsTarget
        if target != .own, let first = own.min() {
            let before = volume(for: first)
            let delta = now.level - before.level
            let muteChanged = now.muted != before.muted
            guard abs(delta) > 0.002 || muteChanged else { return }
            let mixes = target == .keys ? mixIDs(audioState.volumeKeyMixes) : mixIDs(audioState.deviceButtonMixes)
            shiftMixes(mixes, levelDelta: delta, muted: muteChanged ? now.muted : nil)
            let others = target == .keys && volumeKeysEnabled
            let chosen = target == .mixes ? Set(audioState.deviceButtonPairs) : []
            setPairVolumesFollowingLinks(pairVolumes.indices.map { pair in
                var volume = pairVolumes[pair]
                if own.contains(pair) {
                    volume.level = now.level
                    volume.muted = now.muted
                } else if chosen.contains(pair)
                    || (others && volume.followsVolumeKeys && (audioState.volumeKeysChangeIdleOutputs || pairReceivesAudio(pair)))
                {
                    volume.level = min(max(volume.level + delta, 0), 1)
                    if muteChanged { volume.muted = now.muted }
                }
                return volume
            })
            return
        }
        for pair in own.sorted() {
            let volume = volume(for: pair)
            guard abs(volume.level - now.level) > 0.002 || volume.muted != now.muted else { continue }
            updateVolume(for: pair) { volume in
                volume.level = now.level
                volume.muted = now.muted
            }
        }
    }
}
