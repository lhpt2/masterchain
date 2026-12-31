import Foundation
import MasterChainFoundation
import SwiftUI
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
        addGroup(kind, members: mix.map { [$0] } ?? [])
    }

    func addGroup(_ kind: MixerGroup.Kind, members: [UUID]) {
        let count = mixerGroups.filter { $0.kind == kind }.count + 1
        let name = kind == .link ? String(localized: "Link \(count)") : String(localized: "Mute \(count)")
        mixerGroups.append(MixerGroup(name: name, kind: kind, members: members))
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

    /// A fader strip a group can hold, whatever kind it is: found by its ID.
    enum FaderStrip {
        case mix(Int)
        /// A source's strip in a mix (each has its own ID).
        case source(mix: Int, index: Int)
        /// An output pair, by `outputStripID`.
        case output(Int)
    }

    /// A fader strip a group can take, for lists of them (the matrix).
    struct GroupableStrip: Identifiable {
        let id: UUID
        let title: String
        let color: Color?
        /// A source's mix (nil: a mix or an output).
        var inMix: UUID? = nil
        /// Shorter, for narrow columns (an output's channel numbers).
        var shortTitle: String? = nil
        /// A mix's number of sources.
        var sources = 0
    }

    /// Every fader strip, in the mixer's order: each mix followed by its sources, then the outputs.
    var groupableStrips: [GroupableStrip] {
        var strips: [GroupableStrip] = []
        for (m, mix) in inputMixes.enumerated() {
            let mixName = self.mixName(m)
            strips.append(GroupableStrip(id: mix.id, title: mixName, color: pairColor(Self.mixChainBase + m), sources: mix.sources.count))
            for source in mix.sources {
                strips.append(GroupableStrip(id: source.id, title: "\(mixName): \(sourceName(source.kind))",
                                             color: sourceChain(of: source).flatMap { pairColor($0) }, inMix: mix.id))
            }
        }
        for pair in 0 ..< pairCount {
            strips.append(GroupableStrip(id: Self.outputStripID(pair), title: numberedPairLabel(pair), color: pairColor(pair),
                                         shortTitle: Volume.pairLabel(pair: pair, channelCount: channelCount)))
        }
        return strips
    }

    /// Where a group member's strip is (nil: gone).
    func faderStrip(_ id: UUID) -> FaderStrip? {
        if let pair = Self.outputPair(ofStrip: id) {
            return pair < pairVolumes.count ? .output(pair) : nil
        }
        for (m, mix) in inputMixes.enumerated() {
            if mix.id == id { return .mix(m) }
            if let s = mix.sources.firstIndex(where: { $0.id == id }) { return .source(mix: m, index: s) }
        }
        return nil
    }

    /// A strip's fader in dB (an output's on its fader's scale).
    func faderDB(of member: UUID) -> Double? {
        switch faderStrip(member) {
        case let .mix(m): inputMixes[m].volumeDB
        case let .source(m, s): inputMixes[m].sources[s].gainDB
        case let .output(pair): Volume.decibels(forLevel: pairVolumes[pair].level)
        case nil: nil
        }
    }

    /// Sets a strip's fader in copies of the mixes and volumes, within its own range.
    private func setDB(_ db: Double, of member: UUID, mixes: inout [InputMix], volumes: inout [PairVolume]) {
        func clamp(_ r: ClosedRange<Double>) -> Double { min(max(db, r.lowerBound), r.upperBound) }
        switch faderStrip(member) {
        case let .mix(m): mixes[m].volumeDB = clamp(InputMix.volumeRange)
        case let .source(m, s): mixes[m].sources[s].gainDB = clamp(MixSource.gainRange)
        case let .output(pair): volumes[pair].level = Volume.level(forDecibels: db)
        case nil: break
        }
    }

    /// Sets strips' faders to one dB value, stored once.
    private func setFaderDB(of members: some Sequence<UUID>, _ db: Double) {
        var mixes = inputMixes
        var volumes = pairVolumes
        for member in members {
            setDB(db, of: member, mixes: &mixes, volumes: &volumes)
        }
        if mixes != inputMixes { inputMixes = mixes }
        if volumes != pairVolumes { pairVolumes = volumes }
    }

    /// Sets a strip's fader, its links with it.
    func setFaderDB(of member: UUID, _ db: Double) {
        setFaderDB(of: [member] + linkedMixes(of: member), db)
    }

    /// After a strip's fader moved: the others of its links to the same dB (each within its
    /// own range; set directly, no further following).
    func followLinks(of member: UUID, db: Double) {
        let linked = linkedMixes(of: member)
        if !linked.isEmpty { setFaderDB(of: linked, db) }
    }

    /// Sets the output pairs' volumes at once (volume keys, a speaker's buttons), and the fader
    /// links of those whose level changed follow them.
    func setPairVolumesFollowingLinks(_ volumes: [PairVolume]) {
        let before = pairVolumes
        pairVolumes = volumes
        for pair in volumes.indices where pair < before.count && volumes[pair].level != before[pair].level {
            followLinks(of: Self.outputStripID(pair), db: Volume.decibels(forLevel: volumes[pair].level))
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
        let groups = mixerState.mixerGroups
        if groups.mutes(mix.id) {
            mix.muted = true
        }
        // Its sources' strips in mute groups.
        for i in mix.sources.indices where groups.mutes(mix.sources[i].id) {
            mix.sources[i].muted = true
        }
        return mix
    }

    static func storedMixerGroups() -> [MixerGroup] {
        MixerGroup.decodeAll(Stored.defaults.data(forKey: Keys.mixerGroups))
    }
}
