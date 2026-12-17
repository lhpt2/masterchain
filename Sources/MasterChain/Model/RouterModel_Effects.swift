import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    // MARK: Effects

    func chain(for pair: Int) -> [EffectSlot] {
        if let key = chainKey(ofChain: pair) {
            return sourceChainEntry(key).effects
        }
        return pair < pairEffects.count ? pairEffects[pair] : []
    }

    func updateChain(for pair: Int, _ change: (inout [EffectSlot]) -> Void) {
        let before: [EffectSlot]
        let after: [EffectSlot]
        if let key = chainKey(ofChain: pair) {
            before = sourceChainEntry(key).effects
            var chain = before
            change(&chain)
            after = Array(chain.prefix(EffectChain.maxSlotsPerPair))
            updateSourceChain(key) { $0.effects = after }
        } else {
            ensureRoutes()
            guard pair < pairEffects.count else { return }
            var chain = pairEffects[pair]
            before = pairEffects[pair]
            change(&chain)
            pairEffects[pair] = Array(chain.prefix(EffectChain.maxSlotsPerPair))
            after = pairEffects[pair]
        }
        // A removed EQ takes its settings with it.
        let kept = Set(after.map(\.id))
        let removed = Set(before.filter { !kept.contains($0.id) && $0.eqProfileID == $0.id }.map(\.id))
        if !removed.isEmpty {
            eqProfiles.removeAll { removed.contains($0.id) }
        }
    }

    /// Appends a flat built-in EQ to the pair's chain and returns the slot ID.
    @discardableResult
    /// An output's EQ in its own window – added first if its chain has none (the minimal
    /// edition's one effect).
    func showEQ(of pair: Int) {
        let existing = chain(for: pair).first { $0.eqProfileID != nil }?.id
        guard let id = existing ?? addEQ(to: pair) else { return }
        openJSFXGraphics(id)
    }

    func addEQ(to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let id = UUID()
        eqProfiles.append(EQProfile(id: id, name: String(localized: "10-band EQ")))
        updateChain(for: pair) { $0.append(EffectSlot(id: id, kind: .eq(profileID: id))) }
        return id
    }

    func removeSlot(_ id: UUID, from pair: Int) {
        updateChain(for: pair) { $0.removeAll { $0.id == id } }
    }

    func moveSlot(_ id: UUID, in pair: Int, by offset: Int) {
        updateChain(for: pair) { chain in
            guard let index = chain.firstIndex(where: { $0.id == id }) else { return }
            chain = EffectChain.move(chain, index: index, by: offset)
        }
    }

    /// Moves an effect (dragged) to a chain, before `before` (nil: at the end) – or, `copy`,
    /// puts a duplicate there (with the plugin's current settings). A moved effect keeps its
    /// running plugin (same slot).
    func transferSlot(_ id: UUID, from source: Int, to target: Int, before: UUID?, copy: Bool) {
        guard var slot = chain(for: source).first(where: { $0.id == id }), before != id || copy else { return }
        func insert(_ slot: EffectSlot, into chain: inout [EffectSlot]) {
            let index = before.flatMap { b in chain.firstIndex { $0.id == b } } ?? chain.count
            chain.insert(slot, at: index)
        }
        if !copy, source == target {
            updateChain(for: target) { chain in
                guard let from = chain.firstIndex(where: { $0.id == id }) else { return }
                insert(chain.remove(at: from), into: &chain)
            }
            return
        }
        guard chain(for: target).count < EffectChain.maxSlotsPerPair else { return }
        if copy {
            let newID = UUID()
            #if AUDIO_UNITS
                if let state = (effectState.effectNodes[id] as? AUNode)?.stateData {
                    slot.kind.audioUnitState = state
                }
            #endif
            if case let .eq(profileID) = slot.kind, var profile = eqProfile(profileID) {
                profile.id = newID
                eqProfiles.append(profile)
                slot.kind = .eq(profileID: newID)
            }
            slot.id = newID
            updateChain(for: target) { insert(slot, into: &$0) }
            return
        }
        // Its EQ settings go along (taking it out of its chain would drop them).
        let profile = slot.eqProfileID.flatMap { eqProfile($0) }
        updateChain(for: target) { insert(slot, into: &$0) }
        updateChain(for: source) { $0.removeAll { $0.id == id } }
        if let profile, eqProfile(profile.id) == nil {
            eqProfiles.append(profile)
        }
    }

    /// Opens the effects window on a chain with the plugin browser, to add an effect.
    func addEffectWithBrowser(to pair: Int) {
        effectsWindow.showBrowser(pair: pair)
    }

    /// Opens the effects window with the plugin browser, to replace an effect.
    func replaceEffectWithBrowser(_ slotID: UUID, in pair: Int) {
        effectsWindow.showBrowser(pair: pair, replacing: slotID)
    }

    func updateSlot(_ id: UUID, in pair: Int, _ change: (inout EffectSlot) -> Void) {
        updateChain(for: pair) { chain in
            guard let index = chain.firstIndex(where: { $0.id == id }) else { return }
            change(&chain[index])
        }
    }

    /// Dry/wet of a slot (0 … 1).
    func setWet(_ wet: Double, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { $0.wet = min(max(wet, 0), 1) }
    }

    /// Gain staging of a slot, in dB.
    func setGain(input: Double? = nil, output: Double? = nil, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            if let input {
                slot.inputGain = min(max(input, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound)
            }
            if let output {
                slot.outputGain = min(max(output, EffectSlot.gainRange.lowerBound), EffectSlot.gainRange.upperBound)
            }
        }
    }

    /// Opens an effect: plugins with graphics in their own window, everything else in the
    /// effects editor with the effect selected.
    func openEffect(_ slotID: UUID, in pair: Int) {
        if jsfxInfo(slotID)?.hasGraphics == true || isRunningAudioUnit(slotID) || clapHasWindow(slotID) {
            openJSFXGraphics(slotID)
        } else {
            showEffectsEditor(pair: pair, slot: slotID)
        }
    }

    /// The effect the menu's "one plugin" view shows for a pair (the first, if none was chosen).
    func menuSlot(for pair: Int) -> EffectSlot? {
        let chain = chain(for: pair)
        // "<slot ID>|<place in the chain>": the place holds when the chain was loaded anew (new IDs).
        let saved = (viewState.menuSelectedSlots[String(pair)] ?? "").split(separator: "|").map(String.init)
        let selected = saved.first.flatMap(UUID.init(uuidString:))
        if let slot = chain.first(where: { $0.id == selected }) {
            return slot
        }
        if saved.count > 1, let index = Int(saved[1]), chain.indices.contains(index) {
            return chain[index]
        }
        return chain.first
    }

    /// Shows the previous (`-1`) or next (`+1`) effect of the pair in the menu, wrapping around.
    func stepMenuSlot(for pair: Int, by step: Int) {
        let chain = chain(for: pair)
        guard !chain.isEmpty else { return }
        let index = chain.firstIndex { $0.id == menuSlot(for: pair)?.id } ?? 0
        let next = (index + step + chain.count) % chain.count
        viewState.menuSelectedSlots[String(pair)] = "\(chain[next].id.uuidString)|\(next)"
    }

    /// Title of a plugin window: plugin name, the outputs it is on, and its place in the chain.
    func pluginWindowTitle(_ slotID: UUID) -> String {
        let name = jsfxInfo(slotID)?.name ?? locateSlot(slotID).map { slotName($0.slot) } ?? "JSFX"
        guard let found = locateSlot(slotID),
              let index = chain(for: found.pair).firstIndex(where: { $0.id == slotID }) else { return name }
        let count = chain(for: found.pair).count
        let place = found.pair < pairCount ? numberedPairLabel(found.pair) : pairLabel(found.pair)
        return String(localized: "\(name) — Outputs \(place) · Plugin \(index + 1) of \(count)")
    }

    /// The pair (or a mix source's chain, see `sourceChain`) and the slot with this ID on the
    /// selected device.
    func locateSlot(_ slotID: UUID) -> (pair: Int, slot: EffectSlot)? {
        for pair in pairEffects.indices {
            if let slot = pairEffects[pair].first(where: { $0.id == slotID }) {
                return (pair, slot)
            }
        }
        for (index, source) in mixSources.enumerated() {
            if let slot = sourceChainEntry(source.chainKey).effects.first(where: { $0.id == slotID }) {
                return (sourceChain(index), slot)
            }
        }
        for index in mixChainIndices + postChainIndices + mixPostChainIndices {
            if let slot = chain(for: index).first(where: { $0.id == slotID }) {
                return (index, slot)
            }
        }
        return nil
    }
}
