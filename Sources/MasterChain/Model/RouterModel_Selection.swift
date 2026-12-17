import AppKit
import MasterChainCore
import SwiftUI

/// A strip in the mixer: a source's, a mix's or an output pair's.
enum StripRef: Hashable {
    case source(mix: UUID, source: UUID)
    case mix(UUID)
    case output(Int)

    /// Its ID in mixer groups (`MixerGroup.members`).
    var groupMember: UUID {
        switch self {
        case let .source(_, source): source
        case let .mix(id): id
        case let .output(pair): RouterModel.outputStripID(pair)
        }
    }
}

/// What a control did on one strip, to do on the other marked ones: the level by the same dB,
/// the rest to the same state.
struct StripChange {
    var db: Double?
    var mute: Bool?
    var solo: Bool?
    var pan: Double?
    var mono: Bool?
}

/// Strips marked by clicking them (⌘: add or take out, ⇧: a range): a fader, mute, solo, pan or
/// mono on one of them does the same on all.
extension RouterModel {
    var selectedStrips: Set<StripRef> {
        mixerState.selectedStrips
    }

    /// Shown marked: only with others (a plain click marks just the one clicked, unseen).
    func isSelected(_ ref: StripRef) -> Bool {
        mixerState.selectedStrips.count > 1 && mixerState.selectedStrips.contains(ref)
    }

    /// Every strip in the mixer's order (for ⇧-click ranges): each mix's sources, the mix, then
    /// the outputs.
    private var allStrips: [StripRef] {
        inputMixes.flatMap { mix in
            mix.sources.filter { $0.kind != .others }.map { StripRef.source(mix: mix.id, source: $0.id) } + [.mix(mix.id)]
        } + chainPairs.map { .output($0) }
    }

    /// A click anywhere on a strip: ⌘ adds or takes it out, ⇧ marks the range from the last one,
    /// a plain click marks only it – unless it is marked already (its controls then act on all).
    func clickStrip(_ ref: StripRef) {
        let flags = NSEvent.modifierFlags
        var selection = mixerState.selectedStrips
        if flags.contains(.command) {
            if selection.remove(ref) == nil { selection.insert(ref) }
        } else if flags.contains(.shift), let anchor = mixerState.selectionAnchor,
                  let from = allStrips.firstIndex(of: anchor), let to = allStrips.firstIndex(of: ref)
        {
            mixerState.selectedStrips = selection.union(allStrips[min(from, to) ... max(from, to)])
            return
        } else if !selection.contains(ref) {
            selection = [ref]
        }
        mixerState.selectionAnchor = ref
        mixerState.selectedStrips = selection
    }

    func clearStripSelection() {
        mixerState.selectedStrips = []
        mixerState.selectionAnchor = nil
    }

    /// A strip's control acted (`origin` marked with others): the same on the others.
    func spread(_ change: StripChange, from origin: StripRef) {
        let selection = mixerState.selectedStrips
        guard selection.count > 1, selection.contains(origin), !mixerState.spreading else { return }
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in selection where ref != origin {
            apply(change, to: ref)
        }
    }

    /// The same on every marked strip (the selection's menu).
    func applyToSelection(_ change: StripChange) {
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in mixerState.selectedStrips {
            apply(change, to: ref)
        }
    }

    /// Every marked strip's fader to `db`.
    func setSelectionLevels(_ db: Double) {
        mixerState.spreading = true
        defer { mixerState.spreading = false }
        for ref in mixerState.selectedStrips {
            switch ref {
            case let .source(mix, source):
                updateSource(source, in: mix) { $0.gainDB = db }
            case let .mix(id): updateMix(id) { $0.volumeDB = db }
            case let .output(pair): updateVolume(for: pair) { $0.level = OutputFader.level(min(db, OutputFader.range.upperBound)) }
            }
        }
    }

    private func apply(_ change: StripChange, to ref: StripRef) {
        func clamped(_ db: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(db, range.lowerBound), range.upperBound)
        }
        switch ref {
        case let .source(mixID, sourceID):
            updateSource(sourceID, in: mixID) { source in
                if let db = change.db { source.gainDB = clamped(source.gainDB + db, MixSource.gainRange) }
                if let mute = change.mute { source.muted = mute }
                if let solo = change.solo { source.solo = solo }
                if let pan = change.pan { source.pan = pan }
            }
        case let .mix(id):
            updateMix(id) { mix in
                if let db = change.db { mix.volumeDB = clamped(mix.volumeDB + db, InputMix.volumeRange) }
                if let mute = change.mute { mix.muted = mute }
                if let solo = change.solo { mix.solo = solo }
                if let pan = change.pan { mix.pan = pan }
            }
        case let .output(pair):
            updateVolume(for: pair) { volume in
                if let db = change.db {
                    volume.level = OutputFader.level(clamped(OutputFader.db(volume.level) + db, OutputFader.range))
                }
                if let mute = change.mute { volume.muted = mute }
                if let mono = change.mono { volume.mono = mono }
            }
        }
    }

    /// A source changed (`updateSource`).
    func spreadSourceChange(mix: UUID, before: MixSource, after: MixSource) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading else { return }
        let change = StripChange(db: after.gainDB != before.gainDB ? after.gainDB - before.gainDB : nil,
                                 mute: after.muted != before.muted ? after.muted : nil,
                                 solo: after.solo != before.solo ? after.solo : nil,
                                 pan: after.pan != before.pan ? after.pan : nil)
        guard change.db != nil || change.mute != nil || change.solo != nil || change.pan != nil else { return }
        spread(change, from: .source(mix: mix, source: after.id))
    }

    /// A mix changed (`updateMix`).
    func spreadMixChange(before: InputMix, after: InputMix) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading else { return }
        let change = StripChange(db: after.volumeDB != before.volumeDB ? after.volumeDB - before.volumeDB : nil,
                                 mute: after.muted != before.muted ? after.muted : nil,
                                 solo: after.solo != before.solo ? after.solo : nil,
                                 pan: after.pan != before.pan ? after.pan : nil)
        guard change.db != nil || change.mute != nil || change.solo != nil || change.pan != nil else { return }
        spread(change, from: .mix(after.id))
    }

    /// An output pair's volume changed (`updateVolume`).
    func spreadOutputChange(_ pair: Int, before: PairVolume, after: PairVolume) {
        guard mixerState.selectedStrips.count > 1, !mixerState.spreading else { return }
        let change = StripChange(db: after.level != before.level ? OutputFader.db(after.level) - OutputFader.db(before.level) : nil,
                                 mute: after.muted != before.muted ? after.muted : nil,
                                 mono: after.mono != before.mono ? after.mono : nil)
        guard change.db != nil || change.mute != nil || change.mono != nil else { return }
        spread(change, from: .output(pair))
    }

    /// A linked-fader or mute group of the marked strips.
    func groupSelection(_ kind: MixerGroup.Kind) {
        let members = allStrips.filter(mixerState.selectedStrips.contains).map(\.groupMember)
        guard !members.isEmpty else { return }
        addGroup(kind, members: members)
    }
}

/// The marked strips, at the top of a marked strip's context menu: actions on all of them.
struct SelectionMenu: View {
    @Environment(RouterModel.self) private var model
    let ref: StripRef

    var body: some View {
        let selection = model.selectedStrips
        if selection.count > 1, selection.contains(ref) {
            Section("\(selection.count) marked strips") {
                Button("Mute all") { model.applyToSelection(StripChange(mute: true)) }
                Button("Unmute all") { model.applyToSelection(StripChange(mute: false)) }
                Button("All faders to 0 dB") { model.setSelectionLevels(0) }
                Button("Linked fader group of them") { model.groupSelection(.link) }
                Button("Mute group of them") { model.groupSelection(.mute) }
                Button("Unmark all") { model.clearStripSelection() }
            }
            Divider()
        }
    }
}

/// Marks a strip when it is clicked anywhere, and shows it marked.
struct SelectableStrip: ViewModifier {
    @Environment(RouterModel.self) private var model
    let ref: StripRef

    func body(content: Content) -> some View {
        content
            .overlay {
                if model.isSelected(ref) {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
            // The whole strip, its empty spots too (not only where controls are).
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { model.clickStrip(ref) })
    }
}
