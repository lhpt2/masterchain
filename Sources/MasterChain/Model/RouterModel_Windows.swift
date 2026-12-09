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
    // MARK: Dialogs

    /// Small dialog with a text field; `nil` if cancelled or empty.
    static func askForName(title: String, message: String, defaultName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func confirm(_ question: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Short description of a chain for the menu, e.g. "EQ: Sub → EQ: Loudness".
    func chainSummary(for pair: Int) -> String {
        let names = chain(for: pair).filter { !$0.bypassed }.map(slotName)
        return names.isEmpty ? String(localized: "No effects") : names.joined(separator: " → ")
    }

    func slotName(_ slot: EffectSlot) -> String {
        switch slot.kind {
        case .eq: String(localized: "10-band EQ")
        case let .jsfx(path, _): jsfxInfo(slot.id)?.name ?? URL(fileURLWithPath: path).lastPathComponent
        case let .audioUnit(component, _): component.name
        case let .clap(_, name, _, _): name
        }
    }

    // MARK: Racks

    /// Key of a rack window: "all" for all chains, "pair-N" for the chain of one pair,
    /// "source-<chain key>" for the chain of a mixer source (its strip).
    static func rackKey(pair: Int?) -> String {
        pair.map { "pair-\($0)" } ?? "all"
    }

    static func rackKey(sourceChain key: String) -> String {
        "source-" + key
    }

    static func rackPair(key: String) -> Int? {
        key.hasPrefix("pair-") ? Int(key.dropFirst(5)) : nil
    }

    /// The chain key of a mixer source's rack.
    static func rackSourceChain(key: String) -> String? {
        key.hasPrefix("source-") ? String(key.dropFirst(7)) : nil
    }

    /// The chain index of a mixer source's or a mix's chain by its key (it moves when the
    /// mixes change); nil if no source runs through it now, or the mix is gone.
    func chainIndex(ofSourceChain key: String) -> Int? {
        if key.hasPrefix("mix:") {
            return UUID(uuidString: String(key.dropFirst(4))).flatMap { mixChain(of: $0) }
        }
        return mixSources.firstIndex { $0.chainKey == key }.map { sourceChain($0) }
    }

    /// Opens a chain's single view (an output's, a source's or a mix's chain).
    func showSingleView(rackPair: Int?, rackChain: String?) {
        showRack(key: rackChain.map { Self.rackKey(sourceChain: $0) } ?? Self.rackKey(pair: rackPair))
    }

    /// Opens the rack window of a mix's own chain.
    func showMixRack(_ mixID: UUID) {
        showRack(key: Self.rackKey(sourceChain: Self.mixChainKey(mixID)))
    }

    /// Opens a mix's own chain in the effects window.
    /// The mix touched last in the mixer (the effects tab shows its chain).
    func touchMix(_ mixID: UUID) {
        touchChain(mixChain(of: mixID))
    }

    /// The source touched last in the mixer (the effects tab shows its chain).
    func touchSource(_ source: MixSource) {
        touchChain(sourceChain(of: source))
    }

    private func touchChain(_ chain: Int?) {
        if let chain, mixerState.lastTouchedChain != chain {
            mixerState.lastTouchedChain = chain
        }
    }

    /// A chain in the mixer window's effects tab (switched to it).
    func showEffectsTab(chain: Int, slot: UUID? = nil) {
        mixerState.lastTouchedChain = chain
        mixerState.effectsSelection.pair = chain
        mixerState.effectsSelection.slotID = slot
        mixerState.mixerTab = .effects
    }

    func openMixChain(_ mixID: UUID) {
        if let chain = mixChain(of: mixID) {
            showEffectsEditor(pair: chain)
        }
    }

    func rackPlacement(pair: Int?) -> RackPlacement {
        rackPlacement(key: Self.rackKey(pair: pair))
    }

    func rackPlacement(key: String) -> RackPlacement {
        viewState.rackPlacements[key] ?? .normal
    }

    func setRackPlacement(_ placement: RackPlacement, pair: Int?) {
        setRackPlacement(placement, key: Self.rackKey(pair: pair))
    }

    func setRackPlacement(_ placement: RackPlacement, key: String) {
        viewState.rackPlacements[key] = placement
        #if !MINIMAL
            viewState.rackWindows[key]?.apply(placement)
        #endif
    }

    /// Opens a rack window: all chains side by side (`pair == nil`) or one pair's chain.
    /// Open racks reopen at launch (e.g. as desktop widgets).
    func showRack(pair: Int? = nil, activate: Bool = true) {
        showRack(key: Self.rackKey(pair: pair), activate: activate)
    }

    /// Opens the single view of a mixer source's chain (its strip).
    func showSourceRack(_ source: MixSource, in _: UUID) {
        showRack(key: Self.rackKey(sourceChain: source.chainKey))
    }

    /// Opens a rack window by its key (see `rackKey`); nothing if what it shows isn't there
    /// (a pair the device doesn't have, a source in no mix).
    func showRack(key: String, activate: Bool = true) {
        #if !MINIMAL
            // The rack with all chains is gone (racks show one chain each); one saved still opens
            // as the first pair's.
            if key == Self.rackKey(pair: nil) {
                if pairCount > 0 {
                    showRack(key: Self.rackKey(pair: 0), activate: activate)
                }
                return
            }
            let pair = Self.rackPair(key: key)
            let sourceChain = Self.rackSourceChain(key: key)
            if let pair, pair >= pairCount {
                return
            }
            if let sourceChain, chainIndex(ofSourceChain: sourceChain) == nil {
                return
            }
            let rack = viewState.rackWindows[key] ?? RackWindowController(model: self, pair: pair, sourceChain: sourceChain) { [weak self] in
                guard let self else { return }
                viewState.rackWindows[key] = nil
                saveOpenRacks()
            }
            viewState.rackWindows[key] = rack
            rack.show(placement: rackPlacement(key: key), activate: activate)
            saveOpenRacks()
        #endif
    }

    /// Opens a rack window ("all", "pair-N", "source-…") at a saved position, size and placement.
    func restoreRack(key: String, _ state: ChainPreset.RackWindowState) {
        #if !MINIMAL
            if let pair = Self.rackPair(key: key), pair >= pairCount {
                return
            }
            if let placement = RackPlacement(rawValue: state.placement) {
                viewState.rackPlacements[key] = placement
            }
            showRack(key: key, activate: false)
            viewState.rackWindows[key]?.restoreFrame(NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
        #endif
    }

    func restoreRack(pair: Int, _ state: ChainPreset.RackWindowState) {
        #if !MINIMAL
            guard pair < pairCount else { return }
            if let placement = RackPlacement(rawValue: state.placement) {
                viewState.rackPlacements[Self.rackKey(pair: pair)] = placement
            }
            showRack(pair: pair, activate: false)
            viewState.rackWindows[Self.rackKey(pair: pair)]?.restoreFrame(
                NSRect(x: state.x, y: state.y, width: state.width, height: state.height),
            )
        #endif
    }

    func saveOpenRacks() {
        #if !MINIMAL
            defaults.set(viewState.rackWindows.keys.sorted(), forKey: Keys.rackOpen)
        #endif
    }

    /// Position, size and placement of the open rack windows, by rack key (none in Minimal).
    func openRackStates() -> [String: ChainPreset.RackWindowState] {
        #if !MINIMAL
            viewState.rackWindows.mapValues(\.rackState)
        #else
            [:]
        #endif
    }

    func closeRacks(except keep: Set<String>) {
        #if !MINIMAL
            for key in viewState.rackWindows.keys where !keep.contains(key) {
                viewState.rackWindows[key]?.close()
            }
        #endif
    }

    // MARK: Plugin window placement

    func pluginWindowPlacement(_ slotID: UUID) -> RackPlacement {
        pluginWindowPlacements[slotID] ?? .normal
    }

    func setPluginWindowPlacement(_ placement: RackPlacement, for slotID: UUID) {
        pluginWindowPlacements[slotID] = placement
    }

    func rackInterfaceMode(_ slotID: UUID, place: String) -> RackInterfaceMode? {
        viewState.rackInterfaceModes["\(place)|\(slotID.uuidString)"].flatMap(RackInterfaceMode.init(rawValue:))
    }

    func setRackInterfaceMode(_ mode: RackInterfaceMode?, for slotID: UUID, place: String) {
        viewState.rackInterfaceModes["\(place)|\(slotID.uuidString)"] = mode?.rawValue
    }

    func audioUnitScaling(_ slotID: UUID) -> AUScaling {
        effectState.auScalings[slotID.uuidString].flatMap(AUScaling.init(rawValue:)) ?? .automatic
    }

    func setAudioUnitScaling(_ scaling: AUScaling, for slotID: UUID) {
        effectState.auScalings[slotID.uuidString] = scaling == .automatic ? nil : scaling.rawValue
    }

    /// Whether the interface is scaled at all (not shown at its own size): not when chosen, nor
    /// (automatically) for a plugin running in a process of its own – it checks where the mouse
    /// is itself, so scaled its buttons would miss.
    func audioUnitScales(_ slotID: UUID) -> Bool {
        let scaling = audioUnitScaling(slotID)
        return scaling != .ownSize && !(scaling == .automatic && effectState.remoteAudioUnits.contains(slotID))
    }

    /// Whether the effect's plugin can be loaded anew (`reloadPlugin`).
    func canReloadPlugin(_ slotID: UUID) -> Bool {
        #if AUDIO_UNITS
            if effectState.effectNodes[slotID] is AUNode {
                return true
            }
        #endif
        #if CLAP
            if effectState.effectNodes[slotID] is CLAPNode {
                return true
            }
        #endif
        // A JSFX plugin also when it failed to load (fixed in its file meanwhile).
        return effectState.effectNodes[slotID] is JSFXNode || locateSlot(slotID)?.slot.jsfxPath != nil
    }

    /// Shows an effect's file in Finder: a JSFX plugin's file, an Audio Unit's bundle (else the
    /// Audio Unit folder), the built-in EQ's presets folder.
    func revealPlugin(_ slotID: UUID) {
        guard let slot = locateSlot(slotID)?.slot else { return }
        switch slot.kind {
        case .eq:
            revealPresetsFolder()
        case let .jsfx(path, _):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case let .audioUnit(component, _):
            #if AUDIO_UNITS
                if let url = audioUnitBundleURL(component) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    revealAudioUnitFolder()
                }
            #else
                _ = component
            #endif
        case let .clap(id, _, _, _):
            #if CLAP
                if let path = CLAPHost.installed().first(where: { $0.id == id })?.path {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } else {
                    revealCLAPFolder()
                }
            #else
                _ = id
            #endif
        }
    }

    /// What `revealPlugin` shows, for its tooltip.
    func revealPluginHelp(_ slotID: UUID) -> String {
        if case .eq = locateSlot(slotID)?.slot.kind {
            return String(localized: "Show the presets folder in Finder")
        }
        return String(localized: "Show the plugin's file in Finder")
    }

    /// Loads an effect's plugin anew with its current state – for a plugin whose interface got
    /// stuck (drawn wrongly after moving between places or scaling). Its window opens again with
    /// it; the other places show the new one.
    func reloadPlugin(_ slotID: UUID) {
        #if AUDIO_UNITS
            if effectState.effectNodes[slotID] is AUNode {
                let windowOpen = viewState.jsfxGraphicsWindows[slotID] != nil
                effectState.auReloads.remove(slotID)
                if reloadAudioUnitForInterface(slotID, place: windowOpen ? "window" : "reload") {
                    effectState.auInterfaceOwners[slotID] = nil
                }
                return
            }
        #endif
        #if CLAP
            if effectState.effectNodes[slotID] is CLAPNode {
                // Its state into the slot, then a new instance from it; its window opens again.
                let windowOpen = viewState.jsfxGraphicsWindows[slotID] != nil
                captureCLAPStates(onlyChanged: false)
                viewState.jsfxGraphicsWindows[slotID]?.close()
                effectState.clapGUIOwners[slotID] = nil
                effectState.effectNodes[slotID] = nil
                effectState.failedCLAP[slotID] = nil
                pushEffects()
                if windowOpen {
                    DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.openJSFXGraphics(slotID) } }
                }
                return
            }
        #endif
        if effectState.effectNodes[slotID] is JSFXNode || locateSlot(slotID)?.slot.jsfxPath != nil {
            reloadJSFX(slotID)
        }
    }

    /// Copies the JSFX plugins' own state into their slots – the slider values they changed
    /// themselves (their graphics: ReEQ's bands are hidden sliders) and their saved data
    /// (`@serialize`) – so it is kept with the chains, scenes, presets and between launches
    /// (like the Audio Units' states).
    func captureJSFXStates() {
        capturingStates = true
        defer { capturingStates = false }
        for (id, node) in effectState.effectNodes {
            guard let jsfx = node as? JSFXNode, let found = locateSlot(id) else { continue }
            captureJSFXState(jsfx, slot: found.slot, in: found.pair)
        }
    }

    /// One plugin's state into its slot (see `captureJSFXStates`).
    func captureJSFXState(_ jsfx: JSFXNode, slot: EffectSlot, in pair: Int) {
        guard case let .jsfx(path, stored) = slot.kind else { return }
        var sliders = stored
        if let current = jsfx.currentSliders() {
            for definition in jsfx.info.sliders {
                guard let value = current[definition.index],
                      value != (stored[definition.index] ?? definition.defaultValue) else { continue }
                sliders[definition.index] = value
            }
        }
        let data = jsfx.savedState()?.data ?? Data()
        let dataChanged = !data.isEmpty && data != slot.jsfxData
        guard sliders != stored || dataChanged else { return }
        // The plugin has these already: nothing to send, no undo step.
        let wasCapturing = capturingStates
        capturingStates = true
        defer { capturingStates = wasCapturing }
        updateSlot(slot.id, in: pair) { slot in
            slot.kind = .jsfx(path: path, sliders: sliders)
            if dataChanged {
                slot.jsfxData = data
            }
        }
    }

    /// Loads the plugin file again (e.g. after editing it in a text editor). Slider values stay.
    func reloadJSFX(_ slotID: UUID) {
        effectState.effectNodes[slotID] = nil
        effectState.failedJSFX[slotID] = nil
        pushEffects()
    }

    func chooseJSFXFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a JSFX plugin")
        panel.message = String(localized: "JSFX files often have no file extension, or end in .jsfx.")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // Start in the first search folder that exists (REAPER's Effects folder by default).
        if let folder = jsfxFolders.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            panel.directoryURL = URL(fileURLWithPath: folder)
        }
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    #if JSFX
        func jsfxNode(for slot: EffectSlot, path: String, sliders: [Int: Double], sampleRate: Double) -> JSFXNode? {
            if let node = effectState.effectNodes[slot.id] as? JSFXNode, node.path == path, node.sampleRate == sampleRate {
                // Audio stopped: nothing would take the queued values, so set them right away.
                node.setSliders(sliders, immediately: !audioState.isRunning)
                return node
            }
            if let failed = effectState.failedJSFX[slot.id], failed.path == path, failed.sampleRate == sampleRate {
                return nil // already failed with this file; don't retry on every change
            }
            do {
                let node = try JSFXNode(path: path, sampleRate: sampleRate, blockSize: EffectEngine.maxFrames)
                // Its own saved data first (plugins like ReEQ keep their settings there), then the sliders.
                if let data = slot.jsfxData, !data.isEmpty {
                    node.loadState(sliders: sliders, data: data)
                }
                node.setSliders(sliders, immediately: true) // not running yet: set them right away
                effectState.jsfxErrors[slot.id] = nil
                effectState.failedJSFX[slot.id] = nil
                return node
            } catch {
                effectState.jsfxErrors[slot.id] = error.localizedDescription
                effectState.failedJSFX[slot.id] = (path, sampleRate)
                return nil
            }
        }
    #endif

    /// Whether a slot runs an Audio Unit right now (it then has its own window).
    func isRunningAudioUnit(_ slotID: UUID) -> Bool {
        #if AUDIO_UNITS
            effectState.effectNodes[slotID] is AUNode
        #else
            false
        #endif
    }

    /// Copies the Audio Units' current settings into their slots, so they are saved (with the
    /// chains and between launches). `onlyChanged`: only units whose parameters changed since
    /// (the periodic copy – reading a state can make a plugin's audio wait).
    /// `quitting`: while the app quits – units that crashed then before are left out (their
    /// state was copied while running, every 30 seconds).
    func captureAudioUnitStates(onlyChanged: Bool = false, quitting: Bool = false) {
        do {
            capturingStates = true
            defer { capturingStates = false }
            captureCLAPStates(onlyChanged: onlyChanged)
        }
        #if AUDIO_UNITS
            capturingStates = true
            defer { capturingStates = false }
            let skipped = Set(defaults.stringArray(forKey: Keys.auCrashedAtQuit) ?? [])
            for (id, node) in effectState.effectNodes {
                guard let au = node as? AUNode, !onlyChanged || au.hasUnsavedChanges else { continue }
                let name = "\(au.component.manufacturerName) \(au.component.name)"
                if quitting {
                    if skipped.contains(name) {
                        continue
                    }
                    // If reading the state crashes the app (some plugins, e.g. Native Instruments'
                    // Raum, while quitting), the next launch knows which one it was.
                    defaults.set(name, forKey: Keys.auReadingStateAtQuit)
                    defaults.synchronize()
                }
                let data = au.stateData
                if quitting {
                    defaults.removeObject(forKey: Keys.auReadingStateAtQuit)
                }
                guard let data, let found = locateSlot(id), found.slot.audioUnit != nil,
                      found.slot.kind.audioUnitState != data else { continue }
                updateSlot(id, in: found.pair) { $0.kind.audioUnitState = data }
            }
        #endif
    }

    /// A unit whose state was being read when the app last quit crashed it: leave it out then.
    func noteAudioUnitCrashedAtQuit() {
        guard let name = defaults.string(forKey: Keys.auReadingStateAtQuit) else { return }
        defaults.removeObject(forKey: Keys.auReadingStateAtQuit)
        var crashed = defaults.stringArray(forKey: Keys.auCrashedAtQuit) ?? []
        if !crashed.contains(name) {
            crashed.append(name)
        }
        defaults.set(crashed, forKey: Keys.auCrashedAtQuit)
        Log.model.note("%@ crashed while its state was read at quit; it is left out at quit from now on", name)
    }
}
