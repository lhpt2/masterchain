import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// Dragging effects between places and chains (mixer strips, the effects window): the text
/// "masterchain-effect:<chain>:<slot ID>".
enum EffectDrag {
    static let prefix = "masterchain-effect:"

    static func text(pair: Int, slot: UUID) -> String {
        "\(prefix)\(pair):\(slot.uuidString)"
    }

    static func decode(_ text: String) -> (pair: Int, slot: UUID)? {
        guard text.hasPrefix(prefix) else { return nil }
        let parts = text.dropFirst(prefix.count).split(separator: ":")
        guard parts.count == 2, let pair = Int(parts[0]), let slot = UUID(uuidString: String(parts[1])) else { return nil }
        return (pair, slot)
    }

    /// Dropped onto chain `pair`, before `before` (nil: at the end): moved, or duplicated with
    /// ⌘ held. False if it was no effect.
    @MainActor
    static func drop(_ items: [String], on pair: Int, before: UUID?, model: RouterModel) -> Bool {
        guard let dragged = items.lazy.compactMap(decode).first else { return false }
        let copy = NSEvent.modifierFlags.contains(.command)
        model.transferSlot(dragged.slot, from: dragged.pair, to: pair, before: before, copy: copy)
        return true
    }
}

/// An effect's entry that can be dragged (when it belongs to a chain).
struct EffectDragSource: ViewModifier {
    let pair: Int?
    let slot: EffectSlot
    let name: String

    func body(content: Content) -> some View {
        if let pair {
            content.draggable(EffectDrag.text(pair: pair, slot: slot.id)) {
                Label(name, systemImage: "waveform")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.25)))
            }
        } else {
            content
        }
    }
}

/// Where a dragged effect can be dropped: before an effect, or at a chain's end; a line shows
/// where it goes.
struct EffectDropTarget: ViewModifier {
    @Environment(RouterModel.self) private var model
    let pair: Int?
    let before: UUID?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let pair {
            content
                .overlay(alignment: before == nil ? .bottom : .top) {
                    if targeted {
                        Capsule().fill(Color.accentColor).frame(height: 3).offset(y: before == nil ? 0 : -2)
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: String.self) { items, _ in
                    EffectDrag.drop(items, on: pair, before: before, model: model)
                } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

/// "Move to ▸" and "Duplicate to ▸" for an effect: every chain there is – the outputs', the
/// sources', the mixes', the stereo mix's (at its end).
struct EffectTransferMenus: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID
    /// The chain it is in.
    let from: Int

    var body: some View {
        Menu("Move to") { targets(copy: false) }
        Menu("Duplicate to") { targets(copy: true) }
    }

    @ViewBuilder
    private func targets(copy: Bool) -> some View {
        let chains = allChains
        ForEach(Array(chains.enumerated()), id: \.offset) { _, entry in
            if entry.index < 0 {
                Divider()
            } else {
                Button(entry.name) { model.transferSlot(slotID, from: from, to: entry.index, before: nil, copy: copy) }
                    .disabled(!copy && entry.index == from)
            }
        }
    }

    /// The chains, grouped (a negative index: a divider between the groups).
    private var allChains: [(index: Int, name: String)] {
        var list: [(Int, String)] = model.chainPairs.map { ($0, model.outputPairTitle($0)) }
        let sources = model.mixSources.compactMap { source in
            model.chainIndex(ofSourceChain: source.chainKey).map { ($0, model.sourceName(source.kind)) }
        }
        if !sources.isEmpty {
            list.append((-1, "")); list += sources
        }
        let mixes = model.inputMixes.enumerated().compactMap { index, mix in
            model.mixChain(of: mix.id).map { ($0, model.mixName(index)) }
        }
        list.append((-2, ""))
        list += mixes
        // The outputs' post-fader chains (after their volume).
        list.append((-3, ""))
        list += model.chainPairs.map { (model.postChain($0), model.entityLabel(model.postChain($0))) }
        return list
    }
}
