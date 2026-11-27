import AppKit
import Combine
import MasterChainCore

/// Undo and redo (⌘Z, ⇧⌘Z) of what the user changes in the setup: routing, volumes, chains
/// and their effects' settings, EQs, mixes and their sources, input gains.
///
/// It watches that state and keeps a step for each run of changes (a fader being dragged is one
/// step: changes less than a moment apart belong together). Changes MasterChain makes on its
/// own (an application that starts playing gets its strip) are no step: only changes right
/// after a click, a drag or a key count. Another interface clears the history (its setup is
/// another one). The plugins' own saved states (copied into the slots now and then) are no step
/// either; an effect that comes back keeps the state it had.
@MainActor
final class UndoHistory {
    struct State: Equatable {
        var device: String
        var routes: [ChannelSource]
        var pairVolumes: [PairVolume]
        var pairEffects: [[EffectSlot]]
        var chainBypassed: [Bool]
        var chainAutoGain: [Bool]
        var eqProfiles: [EQProfile]
        var inputMixes: [InputMix]
        var sourceChains: [SourceChain]
        var sourceInputGains: [String: Double]
        var defaultMixID: UUID?

        /// Without the plugins' own saved states.
        var comparable: State {
            var state = self
            state.pairEffects = pairEffects.map { $0.map(Self.plain) }
            state.sourceChains = sourceChains.map { chain in
                var chain = chain
                chain.effects = chain.effects.map(Self.plain)
                return chain
            }
            return state
        }

        static func plain(_ slot: EffectSlot) -> EffectSlot {
            var slot = slot
            if case .audioUnit(let component, _) = slot.kind { slot.kind = .audioUnit(component, state: nil) }
            slot.jsfxData = nil
            return slot
        }

        /// What changed from `old` to this (both `comparable`), for the notice.
        func change(from old: State) -> String {
            if pairEffects != old.pairEffects || sourceChains != old.sourceChains || chainBypassed != old.chainBypassed || chainAutoGain != old.chainAutoGain {
                return String(localized: "Effects")
            }
            if eqProfiles != old.eqProfiles { return String(localized: "EQ") }
            if inputMixes != old.inputMixes || defaultMixID != old.defaultMixID || sourceInputGains != old.sourceInputGains {
                return String(localized: "Mixer")
            }
            if routes != old.routes { return String(localized: "Routing") }
            return String(localized: "Volume")
        }
    }

    private weak var model: RouterModel?
    let manager = UndoManager()
    /// The state after the last step (or as it was at the start).
    private var baseline: State
    private var pendingStep: DispatchWorkItem?
    private var observation: AnyCancellable?
    private var monitor: Any?
    private var lastUserAction = Date.distantPast
    /// Right after an undo or redo: what MasterChain adjusts on its own is no new step (it would
    /// end the redo).
    private var quietUntil = Date.distantPast
    /// Changes less than this apart are one step.
    private static let stepPause: TimeInterval = 0.7

    init(model: RouterModel) {
        self.model = model
        manager.levelsOfUndo = 100
        baseline = model.undoState()
        observation = ModelObservation.changes(of: { [weak model] in _ = model?.undoState() }) { [weak self] in
            self?.changed()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let used = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return used ? nil : event
        }
    }

    var canUndo: Bool { manager.canUndo || pendingStep != nil }
    var canRedo: Bool { manager.canRedo }
    var undoName: String { manager.undoActionName }
    var redoName: String { manager.redoActionName }

    func undo() {
        stepNow()
        guard manager.canUndo else { return }
        let name = manager.undoActionName
        manager.undo()
        model?.hud.show(message: String(localized: "Undo: \(name)"), symbol: "arrow.uturn.backward")
    }

    func redo() {
        stepNow()
        guard manager.canRedo else { return }
        let name = manager.redoActionName
        manager.redo()
        model?.hud.show(message: String(localized: "Redo: \(name)"), symbol: "arrow.uturn.forward")
    }

    /// ⌘Z and ⇧⌘Z in MasterChain's windows (not while a text is typed: that has its own);
    /// clicks, drags and keys mark what follows as the user's.
    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.charactersIgnoringModifiers?.lowercased() == "z", flags == .command || flags == [.command, .shift] {
                if event.window?.firstResponder is NSText { return false }
                if flags.contains(.shift) { redo() } else { undo() }
                return true
            }
        }
        lastUserAction = Date()
        return false
    }

    private func changed() {
        pendingStep?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.stepNow() }
        }
        pendingStep = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stepPause, execute: work)
    }

    /// Makes the changes since the last step a step (if they are one).
    private func stepNow() {
        pendingStep?.cancel()
        pendingStep = nil
        guard let model else { return }
        let now = model.undoState()
        defer { baseline = now }
        guard now.device == baseline.device else {
            manager.removeAllActions()
            return
        }
        guard now.comparable != baseline.comparable, Date() > quietUntil,
              Date().timeIntervalSince(lastUserAction) < Self.stepPause + 1.5 else { return }
        register(from: baseline, to: now, name: now.comparable.change(from: baseline.comparable))
    }

    private func register(from old: State, to new: State, name: String) {
        manager.registerUndo(withTarget: self) { history in
            history.apply(old)
            history.register(from: new, to: old, name: name)
        }
        manager.setActionName(name)
    }

    private func apply(_ state: State) {
        guard let model else { return }
        model.restore(state)
        baseline = model.undoState()
        quietUntil = Date().addingTimeInterval(Self.stepPause + 0.5)
    }
}

extension RouterModel {
    /// What undo and redo bring back (see `UndoHistory`).
    func undoState() -> UndoHistory.State {
        UndoHistory.State(device: selectedUID, routes: routes, pairVolumes: pairVolumes, pairEffects: pairEffects,
                          chainBypassed: chainBypassed, chainAutoGain: chainAutoGain, eqProfiles: eqProfiles,
                          inputMixes: inputMixes, sourceChains: sourceChains, sourceInputGains: sourceInputGains,
                          defaultMixID: defaultMixID)
    }

    /// Sets the setup back to `state`; only what differs is set (each part sets up its own
    /// audio again). Effects still there keep their plugins' current own states.
    func restore(_ state: UndoHistory.State) {
        guard state.device == selectedUID else { return }
        var current: [UUID: EffectSlot] = [:]
        for slot in pairEffects.flatMap({ $0 }) + sourceChains.flatMap(\.effects) { current[slot.id] = slot }
        func keepingOwnState(_ slot: EffectSlot) -> EffectSlot {
            guard let now = current[slot.id] else { return slot }
            var slot = slot
            if case .audioUnit(let component, _) = slot.kind, case .audioUnit(_, let ownState) = now.kind {
                slot.kind = .audioUnit(component, state: ownState)
            }
            slot.jsfxData = now.jsfxData
            return slot
        }
        // The EQs' settings first: the chains refer to them.
        if eqProfiles != state.eqProfiles { eqProfiles = state.eqProfiles }
        if routes != state.routes { routes = state.routes }
        if pairVolumes != state.pairVolumes { pairVolumes = state.pairVolumes }
        if chainBypassed != state.chainBypassed { chainBypassed = state.chainBypassed }
        if chainAutoGain != state.chainAutoGain { chainAutoGain = state.chainAutoGain }
        let effects = state.pairEffects.map { $0.map(keepingOwnState) }
        if pairEffects != effects { pairEffects = effects }
        if sourceInputGains != state.sourceInputGains { sourceInputGains = state.sourceInputGains }
        let chains = state.sourceChains.map { chain in
            var chain = chain
            chain.effects = chain.effects.map(keepingOwnState)
            return chain
        }
        changeMixes {
            if sourceChains != chains { sourceChains = chains }
            if inputMixes != state.inputMixes { inputMixes = state.inputMixes }
            if defaultMixID != state.defaultMixID { defaultMixID = state.defaultMixID }
        }
    }
}
