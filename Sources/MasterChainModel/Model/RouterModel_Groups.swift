import AppKit
import Foundation
import MasterChainFoundation
import SwiftUI
import MasterChainCore

/// The mixer's mute groups and fader links: stored, applied to the mixes the engine plays.
extension RouterModel {
    package var mixerGroups: [MixerGroup] {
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

    package func addGroup(_ kind: MixerGroup.Kind, with mix: UUID? = nil) {
        addGroup(kind, members: mix.map { [$0] } ?? [])
    }

    package func addGroup(_ kind: MixerGroup.Kind, members: [UUID]) {
        let count = mixerGroups.filter { $0.kind == kind }.count + 1
        let name = kind == .link ? String(localized: "Link \(count)") : String(localized: "Mute \(count)")
        var group = MixerGroup(name: name, kind: kind, members: members)
        // In a link, a strip is VCA at first (its fader moves the others by as much, not to its value).
        if kind == .link { group.vcaMembers = members }
        mixerGroups.append(group)
    }

    package func updateGroup(_ id: UUID, _ change: (inout MixerGroup) -> Void) {
        guard let i = mixerGroups.firstIndex(where: { $0.id == id }) else { return }
        change(&mixerGroups[i])
    }

    package func removeGroup(_ id: UUID) {
        mixerGroups.removeAll { $0.id == id }
    }

    /// A strip out of its fader links (its mute groups stay); a link left with one member or
    /// none goes.
    package func leaveLinks(_ member: UUID) {
        linksSuspended.remove(member)
        var groups = mixerGroups
        for i in groups.indices where groups[i].kind == .link {
            groups[i].members.removeAll { $0 == member }
            groups[i].vcaMembers.removeAll { $0 == member }
        }
        groups.removeAll { $0.kind == .link && $0.members.count < 2 }
        mixerGroups = groups
    }

    package func toggleMember(_ mix: UUID, of group: UUID) {
        var joined = false
        updateGroup(group) { group in
            if group.members.contains(mix) {
                group.members.removeAll { $0 == mix }
                group.vcaMembers.removeAll { $0 == mix }
            } else {
                group.members.append(mix)
                joined = true
                // In a link, VCA at first (as in its other links).
                if group.kind == .link, !group.vcaMembers.contains(mix) { group.vcaMembers.append(mix) }
            }
        }
        // Joining a link as VCA, it keeps its value: nothing to take.
        if joined, mixerGroups.contains(where: { $0.id == group && $0.kind == .link }) {
            mixerGroups.setVCA(mix, true)
        }
    }

    /// A fader strip a group can hold, whatever kind it is (`MasterChainCore.FaderStrip`).
    package typealias FaderStrip = MasterChainCore.FaderStrip

    /// A fader strip a group can take, for lists of them (the matrix).
    package struct GroupableStrip: Identifiable {
        package let id: UUID
        package let title: String
        package let color: Color?
        /// A source's mix (nil: a mix or an output).
        package var inMix: UUID? = nil
        /// Shorter, for narrow columns (an output's channel numbers).
        package var shortTitle: String? = nil
        /// A mix's number of sources.
        package var sources = 0
    }

    /// Every fader strip, in the mixer's order: each mix followed by its sources, then the outputs.
    package var groupableStrips: [GroupableStrip] {
        var strips: [GroupableStrip] = []
        for (m, mix) in inputMixes.enumerated() {
            let mixName = self.mixName(m)
            strips.append(GroupableStrip(id: mix.id, title: mixName, color: pairColor(ChainLayout.mixChain(m)), sources: mix.sources.count))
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

    /// The mixes and output volumes as they are now, for `Faders`' rules.
    private var faders: Faders {
        Faders(mixes: inputMixes, volumes: pairVolumes)
    }

    /// Stores changed faders back, each part only if it changed.
    private func store(_ faders: Faders) {
        if faders.mixes != inputMixes { inputMixes = faders.mixes }
        if faders.volumes != pairVolumes { pairVolumes = faders.volumes }
    }

    /// The volume overlay's note: the strips whose faders move with these through their links
    /// (not these themselves, not while their links are suspended), by name; nil: none.
    package func linkedOverlayNames(of members: [UUID]) -> VolumeHUD.Linked? {
        let moving = Set(members)
        var linked = Set<UUID>()
        for member in members where !linksSuspended.contains(member) {
            linked.formUnion(mixerGroups.linkedMixes(of: member))
        }
        linked.subtract(moving)
        guard !linked.isEmpty else { return nil }
        let strips = groupableStrips.filter { linked.contains($0.id) }
        guard !strips.isEmpty else { return nil }
        // Short too, for when they don't fit: all of them seen matters more than their names.
        return VolumeHUD.Linked(full: strips.map(\.title).joined(separator: ", "),
                                short: strips.map { $0.shortTitle ?? Self.abbreviated($0.title) }.joined(separator: " "),
                                colors: strips.compactMap(\.color))
    }

    /// A strip's color in the overlay (nil: none, colors off).
    package func overlayColor(of strip: UUID) -> Color? {
        groupableStrips.first { $0.id == strip }?.color
    }

    /// A strip's name cut short: a mix source's without its mix, at most 5 characters.
    private static func abbreviated(_ title: String) -> String {
        let name = title.split(separator: ": ").last.map(String.init) ?? title
        return name.count <= 5 ? name : String(name.prefix(4)) + "."
    }

    /// Where a group member's strip is (nil: gone).
    package func faderStrip(_ id: UUID) -> FaderStrip? {
        faders.strip(id)
    }

    /// A strip's fader in dB (an output's on its fader's scale).
    package func faderDB(of member: UUID) -> Double? {
        faders.db(of: member)
    }

    /// Sets strips' faders to one dB value (each within its own range), stored once.
    private func setFaderDB(of members: some Sequence<UUID>, _ db: Double) {
        var faders = faders
        faders.setDB(db, of: members)
        store(faders)
    }

    /// Sets a strip's fader, its links with it.
    package func setFaderDB(of member: UUID, _ db: Double) {
        var faders = faders
        faders.setDB(db, of: member, linkedBy: mixerGroups)
        store(faders)
    }

    /// After a strip's fader moved: the others of its links to the same dB (each within its
    /// own range; set directly, no further following).
    package func followLinks(of member: UUID, from before: Double? = nil, db: Double) {
        guard !linkedMixes(of: member).isEmpty else { return }
        // Its link off for this movement: it moves alone (a single step – a double click, a key,
        // MIDI – is the whole movement; a drag until it ends).
        if linksSuspended.contains(member) {
            linkPressMoved = true
            endSuspensionOnRelease(member)
            return
        }
        var faders = faders
        faders.follow(member, from: before, to: db, linkedBy: mixerGroups)
        store(faders)
    }

    /// The output strips in the mixer: in the order they were dragged to.
    package var orderedOutputPairs: [Int] {
        OutputStripOrder.ordered(chainPairs, by: outputStripOrder)
    }

    /// The order dragged (pairs), stored.
    package var outputStripOrder: [Int] {
        get { defaults.array(forKey: Keys.outputStripOrder) as? [Int] ?? [] }
        set {
            defaults.set(newValue, forKey: Keys.outputStripOrder)
            outputOrderChanged += 1
        }
    }

    /// An output strip dragged onto another: put before it (nil: at the end).
    package func moveOutputStrip(_ pair: Int, before other: Int?) {
        outputStripOrder = OutputStripOrder.moving(pair, before: other, in: chainPairs, order: outputStripOrder)
    }

    /// Whether a strip's fader moves its links relatively (VCA) or to its value (mimic).
    package func isVCA(_ member: UUID) -> Bool {
        mixerGroups.isVCA(member)
    }

    package func setVCA(_ member: UUID, _ on: Bool) {
        mixerGroups.setVCA(member, on)
    }

    /// Its link off for its next movement (or back on): its mode (VCA or mimic) stays.
    package func toggleLinkSuspended(_ member: UUID) {
        if linksSuspended.contains(member) {
            linksSuspended.remove(member)
        } else {
            linksSuspended.insert(member)
            watchClicksElsewhere()
        }
    }

    /// While links are off: a click that moves none of their faders (elsewhere) puts them back
    /// on. The click that turned one off doesn't count.
    private func watchClicksElsewhere() {
        linkSuspendedAt = Date()
        guard linkClickMonitor == nil else { return }
        linkClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch event.type {
                case .leftMouseDown, .rightMouseDown:
                    self.linkPressMoved = false
                case .leftMouseUp:
                    // The click that turned it off (its mouse-up may come after) doesn't count.
                    if Date().timeIntervalSince(self.linkSuspendedAt) < 0.5 {
                        break
                    } else if !self.linkPressMoved {
                        self.linksSuspended.removeAll()
                    }
                default: break
                }
                if self.linksSuspended.isEmpty, let monitor = self.linkClickMonitor {
                    NSEvent.removeMonitor(monitor)
                    self.linkClickMonitor = nil
                }
            }
            return event
        }
    }

    /// The fader of a strip with its link off moved: the link is back once the movement is over
    /// – the mouse button up (a drag ended; a double click, a key or MIDI: at once). Checked
    /// here, not only at the drag's end, which SwiftUI doesn't always report.
    private func endSuspensionOnRelease(_ member: UUID) {
        guard !linkReleaseWatched.contains(member) else { return }
        linkReleaseWatched.insert(member)
        func check() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if NSEvent.pressedMouseButtons != 0 {
                        check()
                        return
                    }
                    self.linkReleaseWatched.remove(member)
                    self.faderDragging = false
                    self.linksSuspended.remove(member)
                }
            }
        }
        check()
    }

    /// A fader movement ended (its drag): the links off for it are back.
    package func endFaderMovement() {
        faderDragging = false
        if !linksSuspended.isEmpty {
            linksSuspended.removeAll()
        }
    }

    /// Sets the output pairs' volumes at once (volume keys, a speaker's buttons), and the fader
    /// links of those whose level changed follow them.
    package func setPairVolumesFollowingLinks(_ volumes: [PairVolume]) {
        let before = pairVolumes
        pairVolumes = volumes
        for pair in volumes.indices where pair < before.count && volumes[pair].level != before[pair].level {
            followLinks(of: Self.outputStripID(pair), from: Volume.decibels(forLevel: before[pair].level),
                        db: Volume.decibels(forLevel: volumes[pair].level))
        }
    }

    /// The output pairs' volumes as they play: muted too by any mute group they are in.
    package func volumesApplyingGroups(_ volumes: [PairVolume]) -> [PairVolume] {
        mixerState.mixerGroups.playing(volumes)
    }

    /// The mixes whose faders move with this one's (itself not included).
    package func linkedMixes(of mix: UUID) -> Set<UUID> {
        mixerGroups.linkedMixes(of: mix)
    }

    /// The mute groups a mix is in.
    package func muteGroups(of mix: UUID) -> [MixerGroup] {
        mixerState.mixerGroups.muteGroups(of: mix)
    }

    /// A mix as the groups make it play: muted by any of its mute groups.
    package func applyingGroups(_ mix: InputMix) -> InputMix {
        mixerState.mixerGroups.playing(mix)
    }

    package static func storedMixerGroups() -> [MixerGroup] {
        MixerGroup.decodeAll(Stored.defaults.data(forKey: Keys.mixerGroups))
    }
}
