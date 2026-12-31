import AppKit
import MasterChainCore
import SwiftUI

/// Strips marked by clicking them (⌘: add or take out, ⇧: a range): a fader, mute, solo, pan or
/// mono on one of them does the same on all.
extension RouterModel {
    package var selectedStrips: Set<StripRef> {
        mixerState.selectedStrips
    }

    /// The marked strips and the anchor, for `StripSelection`'s rules.
    private var stripSelection: StripSelection {
        get { StripSelection(strips: mixerState.selectedStrips, anchor: mixerState.selectionAnchor) }
        set {
            if newValue.anchor != mixerState.selectionAnchor { mixerState.selectionAnchor = newValue.anchor }
            if newValue.strips != mixerState.selectedStrips { mixerState.selectedStrips = newValue.strips }
        }
    }

    /// Shown marked: only with others (a plain click marks just the one clicked, unseen).
    package func isSelected(_ ref: StripRef) -> Bool {
        stripSelection.shows(ref)
    }

    /// Every strip in the mixer's order (for ⇧-click ranges).
    private var allStrips: [StripRef] {
        StripRef.order(mixes: inputMixes, outputs: chainPairs)
    }

    /// A click anywhere on a strip: ⌘ adds or takes it out, ⇧ marks the range from the last one,
    /// a plain click marks only it (the others' marks go).
    package func clickStrip(_ ref: StripRef) {
        clickStrips([ref])
    }

    /// The same for several at once (a multichannel source's head: all its columns).
    package func clickStrips(_ refs: [StripRef]) {
        let flags = NSEvent.modifierFlags
        stripSelection.click(refs, command: flags.contains(.command), shift: flags.contains(.shift), order: allStrips)
    }

    package func clearStripSelection() {
        mixerState.selectedStrips = []
        mixerState.selectionAnchor = nil
    }

    /// A strip's control acted (`origin` marked with others): the same on the others.
    package func spread(_ change: StripChange, from origin: StripRef, skipping: (StripRef) -> Bool = { _ in false }) {
        let selection = mixerState.selectedStrips
        guard selection.count > 1, selection.contains(origin), !mixerState.spreading else { return }
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in selection where ref != origin && !skipping(ref) {
            apply(change, to: ref)
        }
    }

    /// The same on every marked strip (the selection's menu).
    package func applyToSelection(_ change: StripChange) {
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in mixerState.selectedStrips {
            apply(change, to: ref)
        }
    }

    /// Every marked strip's fader to `db`.
    package func setSelectionLevels(_ db: Double) {
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in mixerState.selectedStrips {
            switch ref {
            case let .source(mix, source, strip):
                updateSource(source, in: mix) { if let strip { $0.setStripGainDB(strip, db) } else { $0.gainDB = db } }
            case let .mix(id): updateMix(id) { $0.volumeDB = db }
            case let .output(pair): updateVolume(for: pair) { $0.level = Volume.level(forDecibels: min(db, Volume.decibelRange.upperBound)) }
            }
        }
    }

    private func apply(_ change: StripChange, to ref: StripRef) {
        switch ref {
        case let .source(mixID, sourceID, strip):
            updateSource(sourceID, in: mixID) { source in
                if let strip { change.apply(to: &source, strip: strip) } else { change.apply(to: &source) }
            }
        case let .mix(id): updateMix(id) { change.apply(to: &$0) }
        case let .output(pair): updateVolume(for: pair) { change.apply(to: &$0) }
        }
    }

    /// A source changed (`updateSource`): spread from the marked strip of it that changed.
    package func spreadSourceChange(mix: UUID, before: MixSource, after: MixSource) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading else { return }
        let whole = StripRef.source(mix: mix, source: after.id, strip: nil)
        if mixerState.selectedStrips.contains(whole), let change = StripChange.between(before, after) {
            return spread(change, from: whole)
        }
        for strip in 0 ..< max(after.strips, after.stripGains.count, before.stripGains.count) {
            let ref = StripRef.source(mix: mix, source: after.id, strip: strip)
            guard mixerState.selectedStrips.contains(ref), let change = StripChange.between(before, after, strip: strip) else { continue }
            // The source's own linked columns have followed already.
            return spread(change, from: ref) { other in
                guard case let .source(_, source, column) = other, source == after.id, column != nil else { return false }
                return change.db != nil ? after.linksStripFaders : after.linksStripMutes
            }
        }
    }

    /// A mix changed (`updateMix`).
    package func spreadMixChange(before: InputMix, after: InputMix) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading, let change = StripChange.between(before, after) else { return }
        spread(change, from: .mix(after.id))
    }

    /// An output pair's volume changed (`updateVolume`).
    package func spreadOutputChange(_ pair: Int, before: PairVolume, after: PairVolume) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading, let change = StripChange.between(before, after) else { return }
        spread(change, from: .output(pair))
    }

    /// A linked-fader or mute group of the marked strips (channel columns have no place in one).
    package func groupSelection(_ kind: MixerGroup.Kind) {
        let members = stripSelection.ordered(allStrips).compactMap(\.groupMember)
        guard !members.isEmpty else { return }
        addGroup(kind, members: members)
    }
}
