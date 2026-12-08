import Foundation
import MasterChainCore

/// A group of mixes: a VCA (one fader and mute moving all its members' levels, their own faders
/// stay where they are) or a mute group (one mute for all of them).
struct MixerGroup: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case vca, mute }

    var id = UUID()
    var name: String
    var kind: Kind
    var members: [UUID] = []
    /// A VCA's offset in dB, added to its members' volume.
    var volumeDB: Double = 0
    var muted = false

    static let volumeRange: ClosedRange<Double> = -60 ... 12
}

/// The mixer's VCA and mute groups: stored, applied to the mixes the engine plays.
extension RouterModel {
    var mixerGroups: [MixerGroup] {
        get { mixerState.mixerGroups }
        set {
            mixerState.mixerGroups = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.mixerGroups)
            }
            router.setMixes(engineMixes)
        }
    }

    func addGroup(_ kind: MixerGroup.Kind, with mix: UUID? = nil) {
        let count = mixerGroups.filter { $0.kind == kind }.count + 1
        let name = kind == .vca ? String(localized: "VCA \(count)") : String(localized: "Mute \(count)")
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
        updateGroup(group) { group in
            if group.members.contains(mix) { group.members.removeAll { $0 == mix } } else { group.members.append(mix) }
        }
    }

    /// A mix as the groups make it play: the VCAs' offsets added, muted by any of its groups.
    func applyingGroups(_ mix: InputMix) -> InputMix {
        var mix = mix
        for group in mixerGroups where group.members.contains(mix.id) {
            if group.muted { mix.muted = true }
            if group.kind == .vca {
                mix.volumeDB = group.volumeDB <= MixerGroup.volumeRange.lowerBound ? InputMix.volumeRange.lowerBound
                    : min(max(mix.volumeDB + group.volumeDB, InputMix.volumeRange.lowerBound), InputMix.volumeRange.upperBound)
            }
        }
        return mix
    }

    static func storedMixerGroups() -> [MixerGroup] {
        guard let data = UserDefaults.standard.data(forKey: Keys.mixerGroups) else { return [] }
        return (try? JSONDecoder().decode([MixerGroup].self, from: data)) ?? []
    }
}
