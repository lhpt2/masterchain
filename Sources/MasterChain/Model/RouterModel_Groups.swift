import Foundation
import MasterChainCore

/// A group of mixes: a mute group (an extra mute button in each member's strip, muting them all)
/// or a fader link (their faders move together, all at the same value).
struct MixerGroup: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case link, mute }

    var id = UUID()
    var name: String
    var kind: Kind
    var members: [UUID] = []
    /// A mute group's mute.
    var muted = false

    /// Short label for its button in the strips ("M1", "M2", …).
    var shortName: String {
        name.count <= 3 ? name : String(name.prefix(1)) + (name.split(separator: " ").last.map(String.init) ?? "")
    }
}

/// The mixer's mute groups and fader links: stored, applied to the mixes the engine plays.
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
        // Joining a link: the mix takes the others' value.
        if joined, let group = mixerGroups.first(where: { $0.id == group }), group.kind == .link,
           let other = group.members.first(where: { $0 != mix }), let db = inputMixes.first(where: { $0.id == other })?.volumeDB
        {
            updateMix(mix) { $0.volumeDB = db }
        }
    }

    /// The mixes whose faders move with this one's (itself not included).
    func linkedMixes(of mix: UUID) -> Set<UUID> {
        Set(mixerGroups.filter { $0.kind == .link && $0.members.contains(mix) }.flatMap(\.members)).subtracting([mix])
    }

    /// The mute groups a mix is in.
    func muteGroups(of mix: UUID) -> [MixerGroup] {
        mixerState.mixerGroups.filter { $0.kind == .mute && $0.members.contains(mix) }
    }

    /// A mix as the groups make it play: muted by any of its mute groups.
    func applyingGroups(_ mix: InputMix) -> InputMix {
        var mix = mix
        if mixerGroups.contains(where: { $0.kind == .mute && $0.muted && $0.members.contains(mix.id) }) {
            mix.muted = true
        }
        return mix
    }

    static func storedMixerGroups() -> [MixerGroup] {
        guard let data = UserDefaults.standard.data(forKey: Keys.mixerGroups) else { return [] }
        // Groups of an earlier kind (VCA) are left out.
        return (try? JSONDecoder().decode([Lenient].self, from: data))?.compactMap(\.group) ?? []
    }
}

/// Decodes a stored group, or nothing for one of a kind no longer there.
private struct Lenient: Decodable {
    let group: MixerGroup?
    init(from decoder: Decoder) throws {
        group = try? MixerGroup(from: decoder)
    }
}
