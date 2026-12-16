import Foundation
import MasterChainCore

/// The mixer's mute groups and fader links: stored, applied to the mixes the engine plays.
extension RouterModel {
    var mixerGroups: [MixerGroup] {
        get { mixerState.mixerGroups }
        set {
            mixerState.mixerGroups = newValue
            sourceIndexCache = nil
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.mixerGroups)
            }
            router.setMixes(engineMixes)
            // Outputs in mute groups.
            applyOutputGains()
        }
    }

    func addGroup(_ kind: MixerGroup.Kind, with mix: UUID? = nil) {
        let count = mixerGroups.filter { $0.kind == kind }.count + 1
        let name = kind == .link ? String(localized: "Link \(count)") : String(localized: "Mute \(count)")
        mixerGroups.append(MixerGroup(name: name, kind: kind, members: mix.map { [$0] } ?? []))
    }

    func updateGroup(_ id: UUID, _ change: (inout MixerGroup) -> Void) {
        guard let i = mixerGroups.firstIndex(where: { $0.id == id }) else { return }
        change(&mixerGroups[i])
    }

    func removeGroup(_ id: UUID) {
        mixerGroups.removeAll { $0.id == id }
    }

    func toggleMember(_ mix: UUID, of group: UUID) {
        var joined = false
        updateGroup(group) { group in
            if group.members.contains(mix) { group.members.removeAll { $0 == mix } } else { group.members.append(mix); joined = true }
        }
        // Joining a link: the mix (or output) takes the others' value.
        if joined, let group = mixerGroups.first(where: { $0.id == group }), group.kind == .link,
           let other = group.members.first(where: { $0 != mix }), let db = faderDB(of: other)
        {
            setFaderDB(of: mix, db)
        }
    }

    /// A group member's fader in dB: a mix's volume, or an output pair's (on its fader's scale).
    func faderDB(of member: UUID) -> Double? {
        if let pair = Self.outputPair(ofStrip: member) {
            return pair < pairVolumes.count ? OutputFader.db(pairVolumes[pair].level) : nil
        }
        return inputMixes.first { $0.id == member }?.volumeDB
    }

    /// Sets a member's fader (its links follow).
    func setFaderDB(of member: UUID, _ db: Double) {
        if let pair = Self.outputPair(ofStrip: member) {
            updateVolume(for: pair) { $0.level = OutputFader.level(db) }
        } else {
            updateMix(member) { $0.volumeDB = min(max(db, InputMix.volumeRange.lowerBound), InputMix.volumeRange.upperBound) }
        }
    }

    /// After a member's fader moved: the others of its links to the same dB (each within its
    /// own range; no further following – they are set directly).
    func followLinks(of member: UUID, db: Double) {
        let linked = linkedMixes(of: member)
        guard !linked.isEmpty else { return }
        var volumes = pairVolumes
        var volumesChanged = false
        for other in linked {
            if let pair = Self.outputPair(ofStrip: other) {
                let level = OutputFader.level(db)
                if pair < volumes.count, volumes[pair].level != level {
                    volumes[pair].level = level
                    volumesChanged = true
                }
            } else if let i = inputMixes.firstIndex(where: { $0.id == other }) {
                let clamped = min(max(db, InputMix.volumeRange.lowerBound), InputMix.volumeRange.upperBound)
                if inputMixes[i].volumeDB != clamped {
                    inputMixes[i].volumeDB = clamped
                }
            }
        }
        if volumesChanged {
            pairVolumes = volumes
        }
    }

    /// The output pairs' volumes as they play: muted too by any mute group they are in.
    func volumesApplyingGroups(_ volumes: [PairVolume]) -> [PairVolume] {
        let groups = mixerState.mixerGroups
        guard groups.contains(where: { $0.kind == .mute && $0.muted }) else { return volumes }
        var volumes = volumes
        for pair in volumes.indices where groups.mutes(Self.outputStripID(pair)) {
            volumes[pair].muted = true
        }
        return volumes
    }

    /// The mixes whose faders move with this one's (itself not included).
    func linkedMixes(of mix: UUID) -> Set<UUID> {
        mixerGroups.linkedMixes(of: mix)
    }

    /// The mute groups a mix is in.
    func muteGroups(of mix: UUID) -> [MixerGroup] {
        mixerState.mixerGroups.muteGroups(of: mix)
    }

    /// A mix as the groups make it play: muted by any of its mute groups.
    func applyingGroups(_ mix: InputMix) -> InputMix {
        var mix = mix
        if mixerGroups.mutes(mix.id) {
            mix.muted = true
        }
        return mix
    }

    static func storedMixerGroups() -> [MixerGroup] {
        MixerGroup.decodeAll(Stored.defaults.data(forKey: Keys.mixerGroups))
    }
}
