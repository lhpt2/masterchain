@preconcurrency import AudioToolbox
import AVFoundation
import Foundation
import MasterChainCore

/// One of an effect's two settings in an A/B comparison: what its kind keeps (the EQ's
/// settings, a JSFX plugin's sliders, an Audio Unit's state).
struct EffectABSetting {
    var eq: EQProfile?
    var sliders: [Int: Double]?
    var unitState: Data?
    /// A CLAP effect's parameter values and state.
    var clap: (params: [Int: Double], state: Data?)?
}

extension RouterModel {
    /// Whether an effect plays its B setting now (else A).
    func isShowingB(_ slotID: UUID) -> Bool {
        effectState.abShowsB.contains(slotID)
    }

    /// Switches an effect between its two settings: the one it plays is kept, the other one
    /// comes (the first time B is a copy of A, so B starts where A is).
    func toggleAB(_ slotID: UUID) {
        guard let found = locateSlot(slotID), let now = abSetting(found.slot) else { return }
        let other = effectState.abOther[slotID] ?? now
        effectState.abOther[slotID] = now
        apply(other, to: found.slot, in: found.pair)
        if effectState.abShowsB.contains(slotID) {
            effectState.abShowsB.remove(slotID)
        } else {
            effectState.abShowsB.insert(slotID)
        }
    }

    private func abSetting(_ slot: EffectSlot) -> EffectABSetting? {
        switch slot.kind {
        case let .eq(profileID):
            return eqProfile(profileID).map { EffectABSetting(eq: $0) }
        case let .jsfx(_, sliders):
            return EffectABSetting(sliders: sliders)
        case let .audioUnit(_, state):
            #if AUDIO_UNITS
                return EffectABSetting(unitState: (effectState.effectNodes[slot.id] as? AUNode)?.stateData ?? state)
            #else
                return EffectABSetting(unitState: state)
            #endif
        case let .clap(_, _, params, state):
            #if CLAP
                let node = clapNode(slot.id)
                return EffectABSetting(clap: (node?.values ?? params, node?.stateData ?? state))
            #else
                return EffectABSetting(clap: (params, state))
            #endif
        }
    }

    private func apply(_ setting: EffectABSetting, to slot: EffectSlot, in pair: Int) {
        switch slot.kind {
        case let .eq(profileID):
            guard let eq = setting.eq else { return }
            updateEQProfile(profileID) { profile in
                profile.gains = eq.gains
                profile.qs = eq.qs
                profile.preamp = eq.preamp
            }
        case let .jsfx(path, _):
            guard let sliders = setting.sliders else { return }
            updateSlot(slot.id, in: pair) { $0.kind = .jsfx(path: path, sliders: sliders) }
        case .audioUnit:
            #if AUDIO_UNITS
                if let node = effectState.effectNodes[slot.id] as? AUNode {
                    AUNode.applyState(setting.unitState, to: node.unit)
                }
            #endif
            // Set on the unit already: the slot only keeps it (no chains made anew for it).
            capturingStates = true
            updateSlot(slot.id, in: pair) { $0.kind.audioUnitState = setting.unitState }
            capturingStates = false
        case let .clap(id, name, _, _):
            guard let clap = setting.clap else { return }
            #if CLAP
                // The values on the running plugin; the slot keeps them with the state.
                if let node = clapNode(slot.id) {
                    for (param, value) in clap.params {
                        node.set(UInt32(clamping: param), value)
                    }
                }
                effectState.appliedCLAPParams[slot.id] = clap.params
            #endif
            capturingStates = true
            updateSlot(slot.id, in: pair) { $0.kind = .clap(id: id, name: name, params: clap.params, state: clap.state) }
            capturingStates = false
        }
    }
}
