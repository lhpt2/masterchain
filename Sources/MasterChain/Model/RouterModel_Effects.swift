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

    // MARK: EQ settings

    func eqProfile(_ id: UUID?) -> EQProfile? {
        eqProfiles.first { $0.id == id }
    }

    func updateEQProfile(_ id: UUID, _ change: (inout EQProfile) -> Void) {
        guard let index = eqProfiles.firstIndex(where: { $0.id == id }) else { return }
        change(&eqProfiles[index])
    }

    /// Drops EQ settings no chain of any device refers to (e.g. old shared profiles after
    /// every EQ got its own copy).
    func pruneUnusedEQSettings() {
        let all = Set(eqProfiles.map(\.id))
        var used = Set((pairEffects + sourceChains.map(\.effects)).flatMap { $0.compactMap(\.eqProfileID) })
        for data in (defaults.dictionary(forKey: Keys.effects) as? [String: Data] ?? [:]).values {
            let chains = EffectStorage.decode(data, pairCount: 64, validProfileIDs: all) ?? []
            used.formUnion(chains.flatMap { $0.compactMap(\.eqProfileID) })
        }
        if used != all {
            eqProfiles.removeAll { !used.contains($0.id) }
        }
    }

    /// The delay a chain's effects add (lookahead, linear phase …) in ms; 0 while it is bypassed.
    func chainLatencyMS(_ chainIndex: Int) -> Double {
        let rate = router.sampleRate
        guard rate > 0, !isChainBypassed(chainIndex) else { return 0 }
        var frames = 0
        for slot in chain(for: chainIndex) where !slot.bypassed {
            frames += effectState.effectNodes[slot.id]?.latencyFrames(sampleRate: rate) ?? 0
        }
        return Double(frames) / rate * 1000
    }

    func isChainBypassed(_ pair: Int) -> Bool {
        if let key = chainKey(ofChain: pair) {
            return sourceChainEntry(key).bypassed
        }
        return pair < chainBypassed.count && chainBypassed[pair]
    }

    func setChainBypassed(_ bypassed: Bool, for pair: Int) {
        if let key = chainKey(ofChain: pair) {
            updateSourceChain(key) { $0.bypassed = bypassed }
            return
        }
        var all = (0 ..< pairCount).map { isChainBypassed($0) }
        guard pair < all.count else { return }
        all[pair] = bypassed
        chainBypassed = all
    }

    /// Automatic gain per chain for the engine: the pairs', the mix sources', the mixes'.
    func pushAutoGain() {
        let all = (0 ..< EffectEngine.maxChains).map { index -> Bool in
            if let key = chainKey(ofChain: index) {
                return sourceChainEntry(key).autoGain
            }
            return index < Self.sourceChainBase && index < chainAutoGain.count && chainAutoGain[index]
        }
        router.effects.setAutoGain(all)
    }

    func isAutoGainOn(_ pair: Int) -> Bool {
        if let key = chainKey(ofChain: pair) {
            return sourceChainEntry(key).autoGain
        }
        return pair < chainAutoGain.count && chainAutoGain[pair]
    }

    func setAutoGain(_ on: Bool, for pair: Int) {
        if let key = chainKey(ofChain: pair) {
            updateSourceChain(key) { $0.autoGain = on }
            return
        }
        var all = (0 ..< pairCount).map { isAutoGainOn($0) }
        guard pair < all.count else { return }
        all[pair] = on
        chainAutoGain = all
    }

    /// The correction the chain's automatic gain compensation applies right now, in dB.
    func autoGainDB(_ pair: Int) -> Double {
        router.effects.autoGainDB(pair: pair)
    }

    /// The output gain (dB) that would make an effect as loud as its input, or `nil` without signal.
    func matchingOutputGain(_ slotID: UUID) -> Double? {
        effectState.effectNodes[slotID]?.matchingOutputGainDB.map { ($0 * 10).rounded() / 10 }
    }

    /// Sets an effect's output gain so it is as loud as its input (measured over the last few
    /// seconds of audio). Returns `false` if there was no signal to measure.
    @discardableResult
    func matchOutputLevel(slot slotID: UUID, in pair: Int) -> Bool {
        guard let gain = effectState.effectNodes[slotID]?.matchingOutputGainDB else {
            audioState.errorMessage = String(localized: "Play some audio through the effect first, then match its level.")
            return false
        }
        setGain(output: (gain * 10).rounded() / 10, slot: slotID, in: pair)
        return true
    }

    func loadEffects() {
        saveEffectsNow()
        let savedAutoGain: [Bool] = stored(Keys.chainAutoGain) ?? []
        chainAutoGain = (0 ..< pairCount).map { $0 < savedAutoGain.count && savedAutoGain[$0] }
        let savedBypass: [Bool] = stored(Keys.chainBypass) ?? []
        chainBypassed = (0 ..< pairCount).map { $0 < savedBypass.count && savedBypass[$0] }
        let valid = Set(eqProfiles.map(\.id))
        let saved: Data? = stored(Keys.effects)
        pairEffects = EffectStorage.decode(saved, pairCount: pairCount, validProfileIDs: valid)
            ?? Array(repeating: [], count: pairCount)
        pruneUnusedEQSettings()
    }

    func chainStructure() -> [String] {
        let chainIndices = allChainIndices
        var result = ["rate \(router.sampleRate)"]
        for pair in chainIndices {
            result.append("chain \(pair) \(isChainBypassed(pair))")
            for slot in chain(for: pair) {
                // (if/else, not a switch: the editions have different kinds of effects.)
                let tag = if case let .eq(id) = slot.kind {
                    "eq \(id) \(eqProfile(id) != nil)"
                } else if case let .jsfx(path, _) = slot.kind {
                    "jsfx " + path
                } else {
                    String(describing: slot.kind)
                }
                result.append("\(slot.id) \(tag) \(slot.bypassed) \(effectState.effectNodes[slot.id] != nil)")
            }
        }
        return result
    }

    /// The chains changed. Only values (gain staging, dry/wet, EQ bands, JSFX sliders): they go to
    /// the running effects right away – no new chains for the engine, nothing loaded anew (UI
    /// changes, dragged sliders, must never disturb the audio). Anything else: new chains.
    func effectsChanged() {
        #if AUDIO_UNITS
            let pendingAUs = !effectState.auReloads.isEmpty || !effectState.loadedAUs.isEmpty
        #else
            let pendingAUs = false
        #endif
        guard !pendingAUs, !pushedStructure.isEmpty, chainStructure() == pushedStructure else {
            pushEffects()
            return
        }
        let sampleRate = router.sampleRate
        let chainIndices = allChainIndices
        for pair in chainIndices {
            for slot in chain(for: pair) {
                guard let node = effectState.effectNodes[slot.id] else { continue }
                node.setGainStaging(inputDB: slot.inputGain, outputDB: slot.outputGain)
                node.setWet(slot.wet)
                if case let .eq(id) = slot.kind, let profile = eqProfile(id) {
                    (node as? EQNode)?.update(profile: profile, sampleRate: sampleRate)
                }
                #if JSFX
                    if case let .jsfx(_, sliders) = slot.kind {
                        (node as? JSFXNode)?.setSliders(sliders, immediately: !audioState.isRunning)
                    }
                #endif
            }
        }
    }

    /// The EQ settings saved a moment after the last change (not at every step of a drag).
    func scheduleEQSave() {
        eqSave.schedule { [weak self] in
            guard let self, let data = EQStorage.encodeProfiles(eqProfiles) else { return }
            defaults.set(data, forKey: Keys.eqProfiles)
        }
    }

    func pushEffects() {
        let sampleRate = router.sampleRate
        var nodes: [UUID: EffectNode] = [:]
        // The pairs' chains, then (from `sourceChainBase` on) the mix sources', then the mixes'.
        let sources = mixSources
        let chainIndices = allChainIndices
        let built: [(Int, [EffectNode])] = chainIndices.map { pair -> (Int, [EffectNode]) in
            // Bypassed effects stay loaded (keeping their state), but aren't processed.
            let list: [EffectNode] = chain(for: pair).compactMap { slot -> (EffectNode, Bool)? in
                let node: EffectNode? = {
                    switch slot.kind {
                    case let .eq(id):
                        guard let profile = eqProfile(id) else { return nil }
                        let node = effectState.effectNodes[slot.id] as? EQNode ?? EQNode()
                        node.update(profile: profile, sampleRate: sampleRate)
                        return node
                    case let .jsfx(path, sliders):
                        #if JSFX
                            return jsfxNode(for: slot, path: path, sliders: sliders, sampleRate: sampleRate)
                        #else
                            // No JSFX host in this version: the effect passes audio through.
                            _ = (path, sliders)
                            effectState.jsfxErrors[slot.id] = String(localized: "This version of MasterChain has no JSFX support.")
                            return nil
                        #endif
                    case let .audioUnit(component, state):
                        #if AUDIO_UNITS
                            return auNode(for: slot, component: component, state: state, sampleRate: sampleRate)
                        #else
                            // Audio Units are part of the Full version only: audio passes through.
                            _ = (component, state)
                            effectState.jsfxErrors[slot.id] = String(localized: "Audio Units are part of the Full version of MasterChain.")
                            return nil
                        #endif
                    case let .clap(id, name, params, state):
                        #if CLAP
                            return clapNode(for: slot, id: id, name: name, params: params, state: state, sampleRate: sampleRate)
                        #else
                            // CLAP effects are part of the Full version: audio passes through.
                            _ = (id, name, params, state)
                            effectState.jsfxErrors[slot.id] = String(localized: "CLAP effects are part of the Full version of MasterChain.")
                            return nil
                        #endif
                    }
                }()
                guard let node else { return nil }
                node.setGainStaging(inputDB: slot.inputGain, outputDB: slot.outputGain)
                node.setWet(slot.wet)
                // Its dry signal as late as the effect (dry and wet line up).
                let latency = node.latencyFrames(sampleRate: sampleRate)
                node.setLatency(latency)
                audioState.appliedLatencies[slot.id] = latency
                nodes[slot.id] = node
                return (node, slot.bypassed)
            }
            // A bypassed chain keeps its effects loaded but processes none of them.
            .filter { !$0.1 && !isChainBypassed(pair) }
            .map(\.0)
            return (pair, list)
        }
        var chains = [[EffectNode]](repeating: [], count: (chainIndices.max() ?? -1) + 1)
        for (pair, nodes) in built {
            chains[pair] = nodes
        }
        effectState.effectNodes = nodes
        // Forget errors of slots that were removed.
        let slotIDs = Set((pairEffects + sources.map { sourceChainEntry($0.chainKey).effects }
                + (mixChainIndices + postChainIndices + mixPostChainIndices).map { chain(for: $0) }).flatMap { $0.map(\.id) })
        effectState.jsfxErrors = effectState.jsfxErrors.filter { slotIDs.contains($0.key) }
        effectState.failedJSFX = effectState.failedJSFX.filter { slotIDs.contains($0.key) }
        #if CLAP
            effectState.failedCLAP = effectState.failedCLAP.filter { slotIDs.contains($0.key) }
            effectState.appliedCLAPParams = effectState.appliedCLAPParams.filter { slotIDs.contains($0.key) }
            // A CLAP window shows one instance: another one (other plugin, sample rate) closes it.
            for (id, window) in viewState.jsfxGraphicsWindows {
                if let clapWindow = window as? CLAPWindowController, nodes[id] !== clapWindow.node {
                    clapWindow.close()
                }
            }
        #endif
        #if AUDIO_UNITS
            effectState.loadedAUs = effectState.loadedAUs.filter { slotIDs.contains($0.key) }
            // Kept interfaces of removed slots or replaced units go.
            let liveUnits = Dictionary(uniqueKeysWithValues: nodes.compactMap { id, node in
                (node as? AUNode).map { (id, ObjectIdentifier($0.unit)) }
            })
            // Interfaces of units that are gone close (out of the parking window, if there).
            for (id, kept) in auInterfaces.controllers where liveUnits[id] != kept.unit {
                AUViewParking.release(kept.controller.view)
            }
            auInterfaces.controllers = auInterfaces.controllers.filter { liveUnits[$0.key] == $0.value.unit }
            auInterfaces.handedOut = auInterfaces.handedOut.filter { auInterfaces.controllers[$0] != nil }
            effectState.auInterfaceOwners = effectState.auInterfaceOwners.filter { liveUnits[$0.key] != nil }
            auInterfaces.snapshots = auInterfaces.snapshots.filter { auInterfaces.controllers[$0.key] != nil }
            auInterfaces.withoutInterface = auInterfaces.withoutInterface.filter { Set(liveUnits.values).contains($0) }
            auInterfaces.hadInterface = auInterfaces.hadInterface.filter { Set(liveUnits.values).contains($0) }
            auInterfaces.closedControllers = auInterfaces.closedControllers.filter { liveUnits[$0.key] != nil && $0.value.value != nil }
            auInterfaces.freshUnits = auInterfaces.freshUnits.filter { Set(liveUnits.values).contains($0) }
            effectState.failedAUs = effectState.failedAUs.filter { slotIDs.contains($0.key) }
            if effectState.auErrors.keys.contains(where: { !slotIDs.contains($0) }) {
                effectState.auErrors = effectState.auErrors.filter { slotIDs.contains($0.key) }
            }
            // An Audio Unit window shows one unit; when the slot got another one (other plugin,
            // sample rate change), it closes.
            for (id, window) in viewState.jsfxGraphicsWindows {
                if let auWindow = window as? AUWindowController, (nodes[id] as? AUNode)?.unit !== auWindow.unit {
                    auWindow.close()
                    // Loaded anew for its interface: the window opens again with the new unit.
                    if effectState.auReopenWindows.remove(id) != nil, nodes[id] is AUNode {
                        // The new interface is for the window (the other places show a preview).
                        effectState.auInterfaceOwners[id] = "window"
                        onMainSoon { [weak self] in self?.openJSFXGraphics(id) }
                    }
                }
            }
        #endif
        // Plugin window titles show the outputs and the place in the chain, which may have changed.
        for (id, window) in viewState.jsfxGraphicsWindows where slotIDs.contains(id) {
            window.setTitle(pluginWindowTitle(id))
        }
        // Close graphics windows and stop renderers of removed slots (or slots whose plugin
        // no longer has graphics, e.g. after choosing another file).
        for (id, window) in viewState.jsfxGraphicsWindows where !slotIDs.contains(id) {
            window.close()
        }
        #if JSFX_GRAPHICS
            for (id, renderer) in jsfxRenderers where !slotIDs.contains(id) || (effectState.effectNodes[id] as? JSFXNode)?.info.hasGraphics != true {
                if let window = viewState.jsfxGraphicsWindows[id] {
                    window.close()
                }
                renderer.stop()
                jsfxRenderers[id] = nil
            }
            for (id, renderer) in jsfxEmbeddedRenderers where !slotIDs.contains(id) || (effectState.effectNodes[id] as? JSFXNode)?.info.hasGraphics != true {
                renderer.stop()
                jsfxEmbeddedRenderers[id] = nil
            }
        #endif
        router.effects.setChains(chains)
        pushedStructure = chainStructure()
        #if AUDIO_UNITS
            // Windows of units that weren't loaded yet when the app started.
            onMainSoon { [weak self] in self?.openPendingAUWindows() }
        #endif
    }
}
