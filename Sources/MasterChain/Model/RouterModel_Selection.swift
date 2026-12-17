import AppKit
import MasterChainCore

/// A source's strip in the mixer, or one channel column of a multichannel source's.
struct StripRef: Hashable {
    var mix: UUID
    var source: UUID
    var strip: Int?
}

/// Strips marked with ⌘/⇧-click: a fader, mute, solo or pan on one of them does the same on all.
extension RouterModel {
    var selectedStrips: Set<StripRef> {
        mixerState.selectedStrips
    }

    /// Every strip in the mixer's order (for ⇧-click ranges).
    private var allStrips: [StripRef] {
        inputMixes.flatMap { mix in
            mix.sources.filter { $0.kind != .others }.flatMap { source in
                source.strips == 1 ? [StripRef(mix: mix.id, source: source.id)]
                    : (0 ..< source.strips).map { StripRef(mix: mix.id, source: source.id, strip: $0) }
            }
        }
    }

    /// A click on a strip's head: ⌘ adds or takes it out, ⇧ marks the range from the last one,
    /// a plain click marks only it (or nothing, if it was the only one).
    func clickStrip(_ ref: StripRef) {
        let flags = NSEvent.modifierFlags
        var selection = mixerState.selectedStrips
        if flags.contains(.command) {
            if selection.remove(ref) == nil { selection.insert(ref) }
        } else if flags.contains(.shift), let anchor = mixerState.selectionAnchor,
                  let from = allStrips.firstIndex(of: anchor), let to = allStrips.firstIndex(of: ref)
        {
            selection.formUnion(allStrips[min(from, to) ... max(from, to)])
            mixerState.selectedStrips = selection
            return
        } else {
            selection = selection == [ref] ? [] : [ref]
        }
        mixerState.selectionAnchor = ref
        mixerState.selectedStrips = selection
    }

    /// After a source changed (`updateSource`): the same on the other marked strips, if the
    /// changed one is marked – levels by the same dB, mute, solo and pan to the same state.
    func spreadToSelection(mix: UUID, before: MixSource, after: MixSource) {
        let selection = mixerState.selectedStrips
        guard selection.count > 1 else { return }
        var changed: [(ref: StripRef, db: Double?, mute: Bool?)] = []
        let whole = StripRef(mix: mix, source: after.id)
        if after.gainDB != before.gainDB || after.muted != before.muted || after.solo != before.solo || after.pan != before.pan {
            changed.append((whole, after.gainDB != before.gainDB ? after.gainDB - before.gainDB : nil,
                            after.muted != before.muted ? after.muted : nil))
        }
        for strip in 0 ..< max(after.strips, after.stripGains.count, before.stripGains.count) {
            let db = after.stripGainDB(strip) - before.stripGainDB(strip)
            let muted = after.mutedStrips.contains(strip)
            if db != 0 || muted != before.mutedStrips.contains(strip) {
                changed.append((StripRef(mix: mix, source: after.id, strip: strip), db != 0 ? db : nil,
                                muted != before.mutedStrips.contains(strip) ? muted : nil))
            }
        }
        guard let origin = changed.first(where: { selection.contains($0.ref) }) else { return }
        let solo = origin.ref.strip == nil && after.solo != before.solo ? after.solo : nil
        let pan = origin.ref.strip == nil && after.pan != before.pan ? after.pan : nil
        let range = MixSource.gainRange
        for ref in selection where ref.source != origin.ref.source {
            updateMix(ref.mix) { mix in
                guard let i = mix.sources.firstIndex(where: { $0.id == ref.source }) else { return }
                var source = mix.sources[i]
                if let strip = ref.strip {
                    if let db = origin.db {
                        source.setStripGainDB(strip, min(max(source.stripGainDB(strip) + db, range.lowerBound), range.upperBound))
                    }
                    if let mute = origin.mute, source.mutedStrips.contains(strip) != mute {
                        source.toggleStripMute(strip)
                    }
                } else {
                    if let db = origin.db {
                        source.gainDB = min(max(source.gainDB + db, range.lowerBound), range.upperBound)
                    }
                    if let mute = origin.mute { source.muted = mute }
                    if let solo { source.solo = solo }
                    if let pan { source.pan = pan }
                }
                mix.sources[i] = source
            }
        }
        // Other columns of the same source (not linked among themselves).
        let siblings = selection.filter { $0.source == origin.ref.source && $0 != origin.ref && $0.strip != nil }
        guard !siblings.isEmpty, origin.ref.strip != nil else { return }
        updateMix(mix) { mix in
            guard let i = mix.sources.firstIndex(where: { $0.id == after.id }) else { return }
            for ref in siblings {
                guard let other = ref.strip else { continue }
                if let db = origin.db, !after.linksStripFaders {
                    mix.sources[i].setStripGainDB(other, min(max(before.stripGainDB(other) + db, range.lowerBound), range.upperBound))
                }
                if let mute = origin.mute, !after.linksStripMutes, mix.sources[i].mutedStrips.contains(other) != mute {
                    mix.sources[i].toggleStripMute(other)
                }
            }
        }
    }
}
