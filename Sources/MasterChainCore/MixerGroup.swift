import Foundation

/// A group of mixes: a mute group (an extra mute button in each member's strip, muting them all)
/// or a fader link (their faders move together, all at the same value).
public struct MixerGroup: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case link, mute }

    public var id = UUID()
    public var name: String
    public var kind: Kind
    public var members: [UUID] = []
    /// A mute group's mute.
    public var muted = false

    public init(id: UUID = UUID(), name: String, kind: Kind, members: [UUID] = [], muted: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.members = members
        self.muted = muted
    }

    /// Short label for its button in the strips ("M1", "M2", …).
    public var shortName: String {
        name.count <= 3 ? name : String(name.prefix(1)) + (name.split(separator: " ").last.map(String.init) ?? "")
    }

    /// Stored groups; those of a kind no longer there (VCA) are left out.
    public static func decodeAll(_ data: Data?) -> [MixerGroup] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([Lenient].self, from: data))?.compactMap(\.group) ?? []
    }

    /// Decodes a stored group, or nothing for one of a kind no longer there.
    private struct Lenient: Decodable {
        let group: MixerGroup?
        init(from decoder: Decoder) throws {
            group = try? MixerGroup(from: decoder)
        }
    }
}

extension [MixerGroup] {
    /// The mixes whose faders move with this one's (itself not included).
    public func linkedMixes(of mix: UUID) -> Set<UUID> {
        Set(filter { $0.kind == .link && $0.members.contains(mix) }.flatMap(\.members)).subtracting([mix])
    }

    /// The mute groups a mix is in.
    public func muteGroups(of mix: UUID) -> [MixerGroup] {
        filter { $0.kind == .mute && $0.members.contains(mix) }
    }

    /// Whether one of its mute groups mutes the mix.
    public func mutes(_ mix: UUID) -> Bool {
        contains { $0.kind == .mute && $0.muted && $0.members.contains(mix) }
    }
}
