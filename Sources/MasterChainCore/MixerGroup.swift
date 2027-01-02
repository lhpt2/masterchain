import Foundation

/// A group of mixes: a mute group (an extra mute button in each member's strip, muting them all)
/// or a fader link (their faders move together: to the same value, or – moved by a member set to
/// VCA – each by the same amount, keeping their distances).
public struct MixerGroup: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case link, mute }

    public var id = UUID()
    public var name: String
    public var kind: Kind
    public var members: [UUID] = []
    /// A mute group's mute.
    public var muted = false
    /// A fader link's members that act as VCA: moved, the others follow by as many dB (their
    /// distances kept); the rest mimic: moved, the others take their value.
    public var vcaMembers: [UUID] = []

    private enum CodingKeys: String, CodingKey { case id, name, kind, members, muted, vcaMembers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(Kind.self, forKey: .kind)
        members = try c.decodeIfPresent([UUID].self, forKey: .members) ?? []
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        vcaMembers = try c.decodeIfPresent([UUID].self, forKey: .vcaMembers) ?? []
    }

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

    /// Whether a strip's fader, moved, moves its links' others relatively (VCA), not to its value.
    public func isVCA(_ member: UUID) -> Bool {
        contains { $0.kind == .link && $0.members.contains(member) && $0.vcaMembers.contains(member) }
    }

    /// Sets a strip's fader to VCA or mimic in all its links.
    public mutating func setVCA(_ member: UUID, _ on: Bool) {
        for i in indices where self[i].kind == .link && self[i].members.contains(member) {
            self[i].vcaMembers.removeAll { $0 == member }
            if on { self[i].vcaMembers.append(member) }
        }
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

/// The output strips' order in the mixer, as the user dragged them.
public enum OutputStripOrder {
    /// The pairs in that order: those in it first (as there), the rest after them by number.
    public static func ordered(_ pairs: [Int], by order: [Int]) -> [Int] {
        var seen = Set<Int>()
        return order.filter { pairs.contains($0) && seen.insert($0).inserted } + pairs.filter { !order.contains($0) }
    }

    /// The order with a pair dropped on another (nil: at the end), of those shown: dragged to
    /// the left, before it; to the right, after it (so a neighbour swaps places).
    public static func moving(_ pair: Int, before other: Int?, in pairs: [Int], order: [Int]) -> [Int] {
        let current = ordered(pairs, by: order)
        let rightward = other.flatMap { o in current.firstIndex(of: o).map { $0 > (current.firstIndex(of: pair) ?? 0) } } ?? false
        var shown = current.filter { $0 != pair }
        let target = other.flatMap { shown.firstIndex(of: $0) }.map { rightward ? $0 + 1 : $0 } ?? shown.endIndex
        shown.insert(pair, at: target)
        // Pairs not shown now keep their places after them.
        return shown + order.filter { !shown.contains($0) }
    }
}
