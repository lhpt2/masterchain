import AppKit
import AudioToolbox
import AVFoundation
import Foundation
import MasterChainCore

/// CLAP effects on the Mac (the Full edition): their nodes, interfaces, folders, and moving a
/// plugin between its Audio Unit and CLAP formats. Their state is in `EffectState`.
extension RouterModel {
    #if CLAP
        /// More folders with CLAP effects, besides the usual ones.
        var clapFolders: [String] {
            get { effectState.clapFolders }
            set {
                effectState.clapFolders = newValue
                CLAPHost.setFolders(newValue)
            }
        }
    #endif

    // MARK: CLAP

    #if CLAP

        func clapNode(for slot: EffectSlot, id: String, name: String, params: [Int: Double], state: Data?,
                      sampleRate: Double) -> CLAPNode?
        {
            if let node = effectState.effectNodes[slot.id] as? CLAPNode, node.pluginID == id, node.sampleRate == sampleRate {
                // The slot's values changed (a loaded chain, a scene): to the plugin.
                if effectState.appliedCLAPParams[slot.id] != params {
                    let before = effectState.appliedCLAPParams[slot.id] ?? [:]
                    for (param, value) in params where before[param] != value {
                        node.set(UInt32(clamping: param), value)
                    }
                    effectState.appliedCLAPParams[slot.id] = params
                }
                return node
            }
            if let failed = effectState.failedCLAP[slot.id], failed.id == id, failed.sampleRate == sampleRate {
                return nil
            }
            // Another sample rate: a new instance takes the current settings over.
            let current = effectState.effectNodes[slot.id] as? CLAPNode
            let values = current?.values ?? params
            let saved = current?.stateData ?? state
            do {
                let node = try CLAPNode(id: id, name: name, values: values, state: saved, sampleRate: sampleRate,
                                        blockSize: EffectEngine.maxFrames)
                effectState.jsfxErrors[slot.id] = nil
                effectState.failedCLAP[slot.id] = nil
                effectState.appliedCLAPParams[slot.id] = params
                // Moved from the plugin's other format without its state: its values by name.
                if let source = effectState.pendingFormatParams.removeValue(forKey: slot.id) {
                    let target = node.params.map { PluginFormats.Parameter(name: $0.name, min: $0.min, max: $0.max,
                                                                           value: node.value($0.id) ?? $0.defaultValue) }
                    let transferred = PluginFormats.transfer(from: source, to: target)
                    for (index, value) in transferred {
                        node.set(node.params[index].id, value)
                    }
                    effectState.formatNotes[slot.id] = String(localized: "Taken over from the other format: \(transferred.count) of \(source.count) parameters (by name); the rest of its settings start fresh.")
                    // Kept with the slot at the next state copy.
                }
                return node
            } catch {
                effectState.jsfxErrors[slot.id] = error.localizedDescription
                effectState.failedCLAP[slot.id] = (id, sampleRate)
                return nil
            }
        }

        /// Brings a CLAP effect's interface to `place` (its window closes if it showed it).
        func claimCLAPInterface(_ slotID: UUID, place: String) {
            guard effectState.clapGUIOwners[slotID] != place else { return }
            if effectState.clapGUIOwners[slotID] == "window", place != "window" {
                viewState.jsfxGraphicsWindows[slotID]?.close()
            }
            effectState.clapGUIOwners[slotID] = place
        }

        /// `place` no longer shows the interface (another place may take it).
        func releaseCLAPInterface(_ slotID: UUID, place: String) {
            if effectState.clapGUIOwners[slotID] == place {
                effectState.clapGUIOwners[slotID] = nil
            }
        }

        /// The running CLAP effect of a slot (nil while it isn't loaded).
        func clapNode(_ slotID: UUID) -> CLAPNode? {
            effectState.effectNodes[slotID] as? CLAPNode
        }

        /// Appends a CLAP effect to a chain; returns its slot ID.
        @discardableResult
        func addCLAP(id: String, name: String, to pair: Int) -> UUID? {
            guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
            let slot = EffectSlot(kind: .clap(id: id, name: name, params: [:], state: nil))
            updateChain(for: pair) { $0.append(slot) }
            return slot.id
        }

        /// Replaces an effect by a CLAP effect (keeping its place, bypass and gain staging).
        func replaceWithCLAP(_ slotID: UUID, in pair: Int, id: String, name: String) {
            updateSlot(slotID, in: pair) { $0.kind = .clap(id: id, name: name, params: [:], state: nil) }
        }

        /// Sets a CLAP effect's parameter (live) and keeps it with the slot.
        func setCLAPParam(_ param: UInt32, to value: Double, slot slotID: UUID) {
            clapNode(slotID)?.set(param, value)
            guard let found = locateSlot(slotID), case .clap(let id, let name, var params, let state) = found.slot.kind else { return }
            params[Int(param)] = value
            updateSlot(slotID, in: found.pair) { $0.kind = .clap(id: id, name: name, params: params, state: state) }
        }

        /// The installed CLAP effects (looked for once).
        func availableCLAPEffects(rescan: Bool = false) -> [CLAPEffect] {
            if rescan {
                CLAPHost.rescan()
            }
            return CLAPHost.installed()
        }

        func addCLAPFolder() {
            let panel = NSOpenPanel()
            panel.title = String(localized: "Add a CLAP folder")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            NSApp.activate()
            guard panel.runModal() == .OK else { return }
            let new = panel.urls.map(\.path).filter { !clapFolders.contains($0) }
            if !new.isEmpty {
                clapFolders += new
            }
        }

        func removeCLAPFolder(_ folder: String) {
            clapFolders.removeAll { $0 == folder }
        }

        func revealCLAPFolder() {
            try? FileManager.default.createDirectory(at: CLAPHost.userFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(CLAPHost.userFolder)
        }
    #endif

    #if CLAP && AUDIO_UNITS
        /// The same plugin in the other format, installed: a CLAP effect for an Audio Unit, or an
        /// Audio Unit for a CLAP effect (see `PluginFormats`).
        enum FormatAlternative {
            case clap(CLAPEffect)
            case audioUnit(AUComponent)

            var formatName: String {
                switch self {
                case .clap: "CLAP"
                case .audioUnit: "Audio Unit"
                }
            }
        }

        var installedAudioUnits: [AUComponent] {
            if let cached = effectState.cachedAudioUnits, Date().timeIntervalSince(cached.time) < 60 {
                return cached.units
            }
            let units = availableAudioUnits()
            effectState.cachedAudioUnits = (Date(), units)
            return units
        }

        func formatAlternative(for slot: EffectSlot) -> FormatAlternative? {
            switch slot.kind {
            case let .audioUnit(component, _):
                return CLAPHost.installed().first {
                    PluginFormats.isSamePlugin(name: component.name, vendor: component.manufacturerName,
                                               clapName: $0.name, clapVendor: $0.vendor, clapID: $0.id)
                }.map { .clap($0) }
            case let .clap(id, name, _, _):
                let vendor = CLAPHost.installed().first { $0.id == id }?.vendor
                return installedAudioUnits.first {
                    PluginFormats.isSamePlugin(name: $0.name, vendor: $0.manufacturerName, clapName: name, clapVendor: vendor, clapID: id)
                }.map { .audioUnit($0) }
            default:
                return nil
            }
        }

        /// Whether a slot's plugin couldn't be loaded (e.g. it isn't installed here).
        func pluginFailed(_ slotID: UUID) -> Bool {
            effectState.auErrors[slotID] != nil || effectState.jsfxErrors[slotID] != nil
        }

        /// Puts the same plugin in its other format in the slot's place (bypass, gain staging and
        /// dry/wet stay): with its whole state if the plugin keeps the same in both (JUCE), else its
        /// parameters by name (when it was loaded). A note in the effects window says which.
        func useOtherFormat(_ slotID: UUID) {
            captureAudioUnitStates() // the latest settings into the slots
            guard let found = locateSlot(slotID), let alternative = formatAlternative(for: found.slot) else { return }
            let pair = found.pair
            effectState.formatNotes[slotID] = nil
            switch (found.slot.kind, alternative) {
            case let (.audioUnit(component, state), .clap(effect)):
                let clapState = state.flatMap(PluginFormats.clapState(fromAudioUnitState:))
                if clapState == nil {
                    let parameters = (audioUnit(slotID)?.parameterTree?.allParameters ?? []).filter { $0.flags.contains(.flag_IsWritable) }
                    effectState.pendingFormatParams[slotID] = parameters.map {
                        PluginFormats.Parameter(name: $0.displayName, min: Double($0.minValue), max: Double($0.maxValue), value: Double($0.value))
                    }
                }
                NSLog("MasterChain: %@ (AU) → CLAP %@ (%@)", component.name, effect.id, clapState == nil ? "parameters" : "state")
                updateSlot(slotID, in: pair) { $0.kind = .clap(id: effect.id, name: effect.name, params: [:], state: clapState) }
                if clapState != nil {
                    effectState.formatNotes[slotID] = String(localized: "Taken over from the Audio Unit with its whole state.")
                } else if effectState.pendingFormatParams[slotID]?.isEmpty != false {
                    effectState.pendingFormatParams[slotID] = nil
                    effectState.formatNotes[slotID] = String(localized: "The Audio Unit's settings couldn't be taken over (it isn't loaded, and its state isn't readable for the other format): the CLAP effect starts with its defaults.")
                }
            case let (.clap(id, _, _, state), .audioUnit(component)):
                let auState = state.flatMap {
                    PluginFormats.audioUnitState(fromCLAPState: $0, type: component.type, subtype: component.subtype,
                                                 manufacturer: component.manufacturer, name: component.name)
                }
                // The state is JUCE's for JUCE plugins only: the values by name go along in any case
                // when the CLAP effect is loaded (they win where the state didn't apply).
                if let node = clapNode(slotID) {
                    effectState.pendingFormatParams[slotID] = node.params.map {
                        PluginFormats.Parameter(name: $0.name, min: $0.min, max: $0.max, value: node.value($0.id) ?? $0.defaultValue)
                    }
                }
                NSLog("MasterChain: CLAP %@ → %@ (AU)", id, component.name)
                updateSlot(slotID, in: pair) { $0.kind = .audioUnit(component, state: auState) }
                if effectState.pendingFormatParams[slotID] == nil {
                    effectState.formatNotes[slotID] = auState != nil
                        ? String(localized: "Taken over from the CLAP effect with its state (if the plugin keeps the same in both formats).")
                        : String(localized: "The CLAP effect's settings couldn't be taken over: the Audio Unit starts with its defaults.")
                }
            default:
                return
            }
        }
    #endif

    /// Copies the CLAP effects' current parameters and state into their slots (saved with the
    /// chains and between launches), like `captureAudioUnitStates`.
    func captureCLAPStates(onlyChanged: Bool) {
        #if CLAP
            for (id, node) in effectState.effectNodes {
                guard let clap = node as? CLAPNode, let found = locateSlot(id),
                      case let .clap(pluginID, name, oldParams, oldState) = found.slot.kind else { continue }
                let params = clap.values
                // The periodic copy reads the whole state only when a parameter changed.
                if onlyChanged, params == oldParams {
                    continue
                }
                let state = clap.stateData ?? oldState
                guard params != oldParams || state != oldState else { continue }
                effectState.appliedCLAPParams[id] = params
                updateSlot(id, in: found.pair) { $0.kind = .clap(id: pluginID, name: name, params: params, state: state) }
            }
        #endif
    }

    /// Whether a slot runs a CLAP effect with a window of its own.
    func clapHasWindow(_ slotID: UUID) -> Bool {
        #if CLAP
            clapNode(slotID)?.hasGUI == true
        #else
            false
        #endif
    }
}

extension RouterModel {
    #if CLAP
        /// Which place shows each CLAP effect's interface (see `claimCLAPInterface`).
        var clapGUIOwners: [UUID: String] {
            effectState.clapGUIOwners
        }
    #endif
    /// Per slot: what was taken over when its plugin changed format.
    var formatNotes: [UUID: String] {
        get { effectState.formatNotes }
        set { effectState.formatNotes = newValue }
    }
}
