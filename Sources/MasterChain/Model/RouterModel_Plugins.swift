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
    // MARK: JSFX

    /// Plugin information of a loaded JSFX slot (`nil` if not loaded or failed).
    func jsfxInfo(_ slotID: UUID) -> JSFXInfo? {
        #if JSFX
            (effectState.effectNodes[slotID] as? JSFXNode)?.info
        #else
            nil
        #endif
    }

    /// Appends a JSFX plugin to the pair's chain. Returns the slot ID.
    @discardableResult
    func addJSFX(path: String, to pair: Int) -> UUID? {
        guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
        let slot = EffectSlot(kind: .jsfx(path: path, sliders: [:]))
        updateChain(for: pair) { $0.append(slot) }
        return slot.id
    }

    /// Replaces the file of a JSFX slot (slider values are reset).
    func replaceJSFX(_ slotID: UUID, in pair: Int, path: String) {
        updateSlot(slotID, in: pair) { $0.kind = .jsfx(path: path, sliders: [:]) }
    }

    /// Replaces an effect by a flat 10-band EQ (keeping its place, bypass and gain staging).
    func replaceWithEQ(_ slotID: UUID, in pair: Int) {
        if eqProfile(slotID) == nil {
            eqProfiles.append(EQProfile(id: slotID, name: String(localized: "10-band EQ")))
        }
        updateSlot(slotID, in: pair) { $0.kind = .eq(profileID: slotID) }
    }

    /// Searches `jsfxFolders` in the background and updates `effectState.jsfxCatalog`.
    func rescanJSFX() {
        guard Features.jsfx else { return }
        effectState.scanGeneration += 1
        let generation = effectState.scanGeneration
        let folders = jsfxFolders
        effectState.isScanningJSFX = true
        Task.detached(priority: .utility) {
            let entries = JSFXScanner.scan(folders: folders)
            await MainActor.run { [weak self] in
                guard let self, generation == effectState.scanGeneration else { return }
                effectState.jsfxCatalog = entries
                effectState.isScanningJSFX = false
            }
        }
    }

    /// Lets the user add a folder to `jsfxFolders`.
    func addJSFXFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Add a JSFX folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !jsfxFolders.contains($0) }
        if !new.isEmpty {
            jsfxFolders += new
        }
    }

    func removeJSFXFolder(_ folder: String) {
        jsfxFolders.removeAll { $0 == folder }
    }

    /// Adds REAPER's Effects folder back if it was removed.
    func addReaperJSFXFolder() {
        let reaper = JSFXScanner.reaperEffectsFolder()
        if !jsfxFolders.contains(reaper) {
            jsfxFolders.insert(reaper, at: 0)
        }
    }

    /// File dialog for a JSFX file outside the search folders.
    func chooseJSFXFileManually() -> String? {
        chooseJSFXFile()?.path
    }

    func setJSFXSlider(_ index: Int, to value: Double, slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            guard case .jsfx(let path, var sliders) = slot.kind else { return }
            sliders[index] = value
            slot.kind = .jsfx(path: path, sliders: sliders)
        }
    }

    func resetJSFXSliders(slot slotID: UUID, in pair: Int) {
        updateSlot(slotID, in: pair) { slot in
            guard case let .jsfx(path, _) = slot.kind else { return }
            slot.kind = .jsfx(path: path, sliders: [:])
        }
    }

    #if JSFX_GRAPHICS
        func graphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
            if let renderer = jsfxRenderers[slotID] {
                return renderer
            }
            guard let node = effectState.effectNodes[slotID] as? JSFXNode, node.info.hasGraphics else { return nil }
            // The node changes on reload or sample rate changes; the renderer follows it.
            let renderer = JSFXGraphicsRenderer(nodeProvider: { [weak self] in self?.effectState.effectNodes[slotID] as? JSFXNode })
            jsfxRenderers[slotID] = renderer
            return renderer
        }
    #endif
    #if JSFX_GRAPHICS

        /// The renderer of a JSFX slot's embedded view (mixer slots): the plugin draws at the
        /// slot's size with `gfx_ext_flags & 1` set, like in REAPER's track and mixer panels.
        func embeddedGraphicsRenderer(_ slotID: UUID) -> JSFXGraphicsRenderer? {
            if let renderer = jsfxEmbeddedRenderers[slotID] {
                return renderer
            }
            guard let node = effectState.effectNodes[slotID] as? JSFXNode, node.info.hasGraphics else { return nil }
            let renderer = JSFXGraphicsRenderer(embedded: true) { [weak self] in self?.effectState.effectNodes[slotID] as? JSFXNode }
            jsfxEmbeddedRenderers[slotID] = renderer
            return renderer
        }
    #endif

    /// Whether an effect has its own window: plugins with graphics, and the 10-band EQ.
    func canOpenWindow(_ slotID: UUID) -> Bool {
        if jsfxInfo(slotID)?.hasGraphics == true || isRunningAudioUnit(slotID) || clapHasWindow(slotID) {
            return true
        }
        return locateSlot(slotID)?.slot.eqProfileID != nil
    }

    /// Opens (or brings to front) an effect's own window: the plugin's graphics, or the EQ.
    func openJSFXGraphics(_ slotID: UUID) {
        if let existing = viewState.jsfxGraphicsWindows[slotID] {
            existing.show()
            return
        }
        let onPlacementChange: (RackPlacement) -> Void = { [weak self] in self?.setPluginWindowPlacement($0, for: slotID) }
        let onGainStagingChange: (Bool) -> Void = { [weak self] on in
            if on {
                self?.viewState.pluginWindowGainStaging.insert(slotID)
            } else {
                self?.viewState.pluginWindowGainStaging.remove(slotID)
            }
        }
        let onHide: () -> Void = { [weak self] in self?.showPlacementInPluginWindows = false }
        let onClose: () -> Void = { [weak self] in
            guard let self else { return }
            viewState.jsfxGraphicsWindows[slotID] = nil
            // Quitting the app doesn't count as closing: those windows reopen at the next launch.
            if !isTerminating {
                forgetOpenWindow(slotID)
            }
        }
        var made: any EffectWindow?
        #if JSFX_GRAPHICS
            if let renderer = graphicsRenderer(slotID) {
                made = JSFXGraphicsWindowController(
                    title: pluginWindowTitle(slotID), renderer: renderer, slotID: slotID, model: self,
                    placement: pluginWindowPlacement(slotID),
                    showPlacementControls: showPlacementInPluginWindows,
                    showGainStaging: viewState.pluginWindowGainStaging.contains(slotID),
                    reflow: viewState.pluginWindowReflow.contains(slotID),
                    onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                    onReflowChange: { [weak self] on in
                        if on {
                            self?.viewState.pluginWindowReflow.insert(slotID)
                        } else {
                            self?.viewState.pluginWindowReflow.remove(slotID)
                        }
                    },
                    onHidePlacementControls: onHide, onClose: onClose,
                )
            }
        #endif
        if made == nil, locateSlot(slotID)?.slot.eqProfileID != nil {
            made = EQWindowController(
                title: pluginWindowTitle(slotID), slotID: slotID, model: self,
                placement: pluginWindowPlacement(slotID),
                showPlacementControls: showPlacementInPluginWindows,
                showGainStaging: viewState.pluginWindowGainStaging.contains(slotID),
                onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                onHidePlacementControls: onHide, onClose: onClose,
            )
        }
        #if AUDIO_UNITS
            if made == nil, let unit = (effectState.effectNodes[slotID] as? AUNode)?.unit {
                made = AUWindowController(
                    title: pluginWindowTitle(slotID), unit: unit, slotID: slotID, model: self,
                    placement: pluginWindowPlacement(slotID),
                    showPlacementControls: showPlacementInPluginWindows,
                    showGainStaging: viewState.pluginWindowGainStaging.contains(slotID),
                    onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                    onHidePlacementControls: onHide,
                    onClose: { [weak self] in
                        onClose()
                        self?.captureAudioUnitStates()
                    },
                )
            }
        #endif
        #if CLAP
            if made == nil, let node = clapNode(slotID), node.hasGUI {
                // The window takes the interface over (the place that showed it shows a note).
                claimCLAPInterface(slotID, place: "window")
                var error: String?
                made = CLAPWindowController(
                    title: pluginWindowTitle(slotID), node: node, slotID: slotID, model: self,
                    placement: pluginWindowPlacement(slotID),
                    showPlacementControls: showPlacementInPluginWindows,
                    showGainStaging: viewState.pluginWindowGainStaging.contains(slotID),
                    onPlacementChange: onPlacementChange, onGainStagingChange: onGainStagingChange,
                    onHidePlacementControls: onHide,
                    onClose: { [weak self] in
                        onClose()
                        self?.releaseCLAPInterface(slotID, place: "window")
                        self?.captureAudioUnitStates() // its settings into the slot
                    }, error: &error,
                )
                if made == nil {
                    releaseCLAPInterface(slotID, place: "window")
                    if let error {
                        audioState.errorMessage = error
                    }
                }
            }
        #endif
        guard let controller = made else { return }
        controller.onChange = { [weak self] in self?.rememberOpenWindow(slotID) }
        viewState.jsfxGraphicsWindows[slotID] = controller
        controller.show()
        rememberOpenWindow(slotID)
    }

    #if AUDIO_UNITS

        /// Registers the Audio Units of `auFolders` (at launch, before chains load them).
        func registerExtraAudioUnits() {
            effectState.extraAudioUnits = AUFolders.register(auFolders)
        }
    #endif
    #if AUDIO_UNITS

        func addAudioUnitFolder() {
            let panel = NSOpenPanel()
            panel.title = String(localized: "Add an Audio Unit folder")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            NSApp.activate()
            guard panel.runModal() == .OK else { return }
            let new = panel.urls.map(\.path).filter { !auFolders.contains($0) }
            if !new.isEmpty {
                auFolders += new
            }
        }
    #endif
    #if AUDIO_UNITS

        /// Takes a folder out of the list (its Audio Units stay registered until MasterChain quits).
        func removeAudioUnitFolder(_ folder: String) {
            auFolders.removeAll { $0 == folder }
        }
    #endif
    #if AUDIO_UNITS

        func revealAudioUnitFolder() {
            let folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Audio/Plug-Ins/Components", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }

        /// Where an Audio Unit (v2) is installed: the .component bundle whose Info.plist lists it, in
        /// the Audio Unit folders (the system's, yours, the ones added in Settings). Nil for one not
        /// found there (e.g. an AUv3 inside an app).
        func audioUnitBundleURL(_ component: AUComponent) -> URL? {
            func fourCC(_ value: UInt32) -> String {
                String(bytes: [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }, encoding: .macOSRoman) ?? ""
            }
            let wanted: (String?, String?, String?) = (fourCC(component.type), fourCC(component.subtype), fourCC(component.manufacturer))
            let home = FileManager.default.homeDirectoryForCurrentUser
            let folders = [home.appendingPathComponent("Library/Audio/Plug-Ins/Components"),
                           URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components")] + auFolders.map { URL(fileURLWithPath: $0) }
            for folder in folders {
                let bundles = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
                for bundle in bundles where bundle.pathExtension == "component" {
                    guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
                          let entries = info["AudioComponents"] as? [[String: Any]] else { continue }
                    if entries.contains(where: { ($0["type"] as? String, $0["subtype"] as? String, $0["manufacturer"] as? String) == wanted }) {
                        return bundle
                    }
                }
            }
            return nil
        }
    #endif
    #if AUDIO_UNITS

        /// Audio Unit effects installed on this Mac, by manufacturer and name.
        func availableAudioUnits() -> [AUComponent] {
            let manager = AVAudioUnitComponentManager.shared()
            let found = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect].flatMap { type in
                manager.components(matching: AudioComponentDescription(componentType: type, componentSubType: 0,
                                                                       componentManufacturer: 0, componentFlags: 0,
                                                                       componentFlagsMask: 0))
            }
            let known = found.map { c in
                let d = c.audioComponentDescription
                return AUComponent(type: d.componentType, subtype: d.componentSubType, manufacturer: d.componentManufacturer,
                                   name: c.name, manufacturerName: c.manufacturerName)
            }
            // And the ones of the extra folders macOS doesn't list (effects only).
            let effectTypes: Set<UInt32> = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect]
            let extra = effectState.extraAudioUnits.filter { unit in
                effectTypes.contains(unit.type) && !known.contains { $0.isSamePlugin(as: unit) }
            }
            return (known + extra)
                .sorted { ($0.manufacturerName.lowercased(), $0.name.lowercased()) < ($1.manufacturerName.lowercased(), $1.name.lowercased()) }
        }
    #endif
    #if AUDIO_UNITS

        @discardableResult
        func addAudioUnit(_ component: AUComponent, to pair: Int) -> UUID? {
            guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
            let slot = EffectSlot(kind: .audioUnit(component, state: nil))
            updateChain(for: pair) { $0.append(slot) }
            return slot.id
        }
    #endif
    #if AUDIO_UNITS

        /// The running Audio Unit of a slot (`nil` while loading or if it failed).
        /// Replaces an effect by an Audio Unit (keeping its place, bypass and gain staging).
        func replaceWithAudioUnit(_ slotID: UUID, in pair: Int, component: AUComponent) {
            updateSlot(slotID, in: pair) { $0.kind = .audioUnit(component, state: nil) }
        }
    #endif
    #if AUDIO_UNITS

        func audioUnit(_ slotID: UUID) -> AUAudioUnit? {
            (effectState.effectNodes[slotID] as? AUNode)?.unit
        }
    #endif
    #if AUDIO_UNITS

        /// The last render error of a running Audio Unit (`nil` if it renders fine).
        func audioUnitRenderError(_ slotID: UUID) -> OSStatus? {
            (effectState.effectNodes[slotID] as? AUNode)?.renderError
        }
    #endif
    #if AUDIO_UNITS

        func setAudioUnitInterfaceSize(_ size: CGSize, for slotID: UUID) {
            if effectState.auInterfaceSizes[slotID] != size {
                effectState.auInterfaceSizes[slotID] = size
            }
        }
    #endif
    #if AUDIO_UNITS

        /// A picture of the slot's interface where another place shows it (for a live preview);
        /// `nil` if none is on screen. Interfaces from another process (AUv3) may come out empty.
        func audioUnitInterfaceSnapshot(_ slotID: UUID, place: String) -> NSImage? {
            guard audioUnitInterfaceShownElsewhere(slotID, place: place), let kept = auInterfaces.controllers[slotID] else { return nil }
            if let last = auInterfaces.snapshots[slotID], Date().timeIntervalSince(last.time) < 1 {
                return last.image
            }
            let view = kept.controller.view
            // Only from a window that's actually on screen (no work for hidden or covered ones).
            guard let window = view.window, window.isVisible, window.occlusionState.contains(.visible),
                  view.bounds.width > 1, view.bounds.height > 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return auInterfaces.snapshots[slotID]?.image }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(rep)
            auInterfaces.snapshots[slotID] = (Date(), image)
            return image
        }
    #endif
    #if AUDIO_UNITS

        /// The place that shows the slot's interface now (nil: none).
        func audioUnitInterfaceOwner(_ slotID: UUID) -> String? {
            effectState.auInterfaceOwners[slotID]
        }
    #endif
    #if AUDIO_UNITS

        /// Whether another place than `place` shows the slot's interface right now.
        func audioUnitInterfaceShownElsewhere(_ slotID: UUID, place: String) -> Bool {
            guard auInterfaces.controllers[slotID] != nil, let owner = effectState.auInterfaceOwners[slotID] else { return false }
            return owner != place
        }
    #endif
    #if AUDIO_UNITS

        /// Brings a slot's interface to `place` (asked for there: opening its window, choosing
        /// "Interface", clicking a preview); the place that showed it then shows a preview.
        func claimAudioUnitInterface(_ slotID: UUID, place: String) {
            guard effectState.auInterfaceOwners[slotID] != place else { return }
            effectState.auInterfaceOwners[slotID] = place
            effectState.auInterfaceRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        /// Gives up a place's interface (its window closed): another place can show it then.
        func releaseAudioUnitInterface(_ slotID: UUID, place: String) {
            guard effectState.auInterfaceOwners[slotID] == place else { return }
            effectState.auInterfaceOwners[slotID] = nil
            effectState.auInterfaceRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        /// The slot's interface for `place`, if it is shown there: the place that asks first (or
        /// claims it) shows it; the others get `nil` and show a preview with a click to bring it.
        func audioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String,
                                completion: @escaping (NSViewController?) -> Void)
        {
            let unitID = ObjectIdentifier(unit) // not the unit itself: it isn't Sendable
            var closedHere = false
            if let kept = auInterfaces.controllers[slotID], kept.unit == unitID {
                if effectState.auInterfaceOwners[slotID] == nil {
                    effectState.auInterfaceOwners[slotID] = place
                }
                guard effectState.auInterfaceOwners[slotID] == place else {
                    completion(nil)
                    return
                }
                if !auInterfaces.handedOut.contains(slotID) {
                    auInterfaces.handedOut.insert(slotID)
                    completion(kept.controller)
                    return
                }
                // Shown somewhere already: it moves here directly, without leaving a window (the
                // place it leaves, or the parking window, gives it up as it is added here).
                if Self.movesAudioUnitInterfaces {
                    Log.plugins.note("Audio Unit interface moves to %@", place)
                    completion(kept.controller)
                    return
                }
                // Shown somewhere already: an interface never moves to another view – plugins
                // made with iPlug2 (e.g. Analog Obsession's) free their graphics when their view
                // leaves a window and crash when it's shown again. Close it, ask for a new one –
                // a moment later, once the place that showed it let it go (some units hand out a
                // new one only then).
                kept.controller.view.removeFromSuperview()
                auInterfaces.closedControllers[slotID] = WeakController(kept.controller)
                auInterfaces.controllers[slotID] = nil
                auInterfaces.handedOut.remove(slotID)
                closedHere = true
            }
            if auInterfaces.withoutInterface.contains(unitID) {
                completion(nil)
                return
            }
            if auInterfaces.requests[slotID] != nil {
                auInterfaces.requests[slotID]?.append((place, completion))
                return
            }
            auInterfaces.requests[slotID] = [(place, completion)]
            requestAudioUnitInterface(slotID, unit: unit, place: place, delay: closedHere ? 0.25 : 0, attempt: 0)
        }
    #endif
    #if AUDIO_UNITS

        /// Asks the unit for an interface and hands it to the places waiting. A unit that gave one
        /// before and gives none now (it may give out only one until the old one is gone) is asked
        /// again a little later, a few times – never marked as having none.
        func requestAudioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String, delay: Double, attempt: Int) {
            let unitID = ObjectIdentifier(unit)
            let ask = { [weak self] in
                // The slot got another unit (or none) meanwhile: nothing to ask.
                guard let self, let current = audioUnit(slotID), ObjectIdentifier(current) == unitID else {
                    for request in self?.auInterfaces.requests.removeValue(forKey: slotID) ?? [] {
                        request.completion(nil)
                    }
                    return
                }
                current.requestViewController { [weak self] controller in
                    onMainSoon {
                        guard let self else { return }
                        // The one closed before, handed out again: never shown again (iPlug2
                        // plugins crash when their view comes back) – as if none.
                        var controller = controller
                        if let controller0 = controller, self.auInterfaces.closedControllers[slotID]?.value === controller0 {
                            Log.plugins.note("the Audio Unit handed out its closed interface again")
                            controller = nil
                        }
                        if controller == nil, self.auInterfaces.hadInterface.contains(unitID) {
                            if attempt < 1 {
                                Log.plugins.note("the Audio Unit gave no interface (attempt %ld); asking again", attempt + 1)
                                self.requestAudioUnitInterface(slotID, unit: current, place: place, delay: 0.4, attempt: attempt + 1)
                                return
                            }
                            // It gives out only one: a fresh instance (same state) gives a new one.
                            if !self.auInterfaces.freshUnits.contains(unitID), self.reloadAudioUnitForInterface(slotID, place: place) {
                                for request in self.auInterfaces.requests.removeValue(forKey: slotID) ?? [] {
                                    request.completion(nil)
                                }
                                return
                            }
                        }
                        self.handOutAudioUnitInterface(slotID, unitID: unitID, controller: controller)
                    }
                }
            }
            if delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { ask() } }
            } else {
                ask()
            }
        }
    #endif
    #if AUDIO_UNITS

        /// Audio Unit interfaces move between places as they are (default), instead of being closed
        /// and asked for anew (`defaults write de.masterchain.app auMoveInterfaces -bool NO`).
        static var movesAudioUnitInterfaces: Bool {
            Stored.bool(Keys.auMoveInterfaces, true)
        }
    #endif
    #if AUDIO_UNITS

        /// Loads the slot's unit anew (its current state, same sample rate) – for a unit that gives
        /// out only one interface. A plugin window that asked opens again with the new unit.
        func reloadAudioUnitForInterface(_ slotID: UUID, place: String) -> Bool {
            guard let node = effectState.effectNodes[slotID] as? AUNode, !effectState.auReloads.contains(slotID) else { return false }
            Log.plugins.note("loading the Audio Unit anew for a new interface")
            effectState.auReloads.insert(slotID)
            if place == "window" {
                effectState.auReopenWindows.insert(slotID)
            }
            loadAudioUnit(slotID, component: node.component, state: node.stateData, sampleRate: node.sampleRate)
            return true
        }
    #endif
    #if AUDIO_UNITS

        /// The unit's answer: kept, and handed to the place that shows it (the others get nil).
        func handOutAudioUnitInterface(_ slotID: UUID, unitID: ObjectIdentifier, controller: NSViewController?) {
            let waiting = auInterfaces.requests.removeValue(forKey: slotID) ?? []
            if let controller {
                auInterfaces.controllers[slotID] = (unitID, controller)
                auInterfaces.hadInterface.insert(unitID)
                // A fresh instance gave its interface: when it gives none later, it may be loaded
                // anew again (only one that gives none at all isn't, so it can't go round in circles).
                auInterfaces.freshUnits.remove(unitID)
                if effectState.auInterfaceOwners[slotID] == nil {
                    effectState.auInterfaceOwners[slotID] = waiting.first?.place
                }
            } else if !auInterfaces.hadInterface.contains(unitID) {
                auInterfaces.withoutInterface.insert(unitID)
            }
            let owner = effectState.auInterfaceOwners[slotID]
            for request in waiting {
                let given = request.place == owner ? controller : nil
                if given != nil {
                    auInterfaces.handedOut.insert(slotID)
                }
                request.completion(given)
            }
        }
    #endif
    #if AUDIO_UNITS

        // MARK: Audio Unit presets

        /// Where user presets of an Audio Unit live: ~/Library/Audio/Presets/<manufacturer>/<name>,
        /// as `.aupreset` files (the unit's full state) – the folder Logic and GarageBand use too.
        func auPresetFolder(_ component: AUComponent) -> URL {
            func clean(_ s: String) -> String {
                s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Audio/Presets", isDirectory: true)
                .appendingPathComponent(clean(component.manufacturerName), isDirectory: true)
                .appendingPathComponent(clean(component.name), isDirectory: true)
        }
    #endif
    #if AUDIO_UNITS

        /// The unit's own presets and the user's `.aupreset` files, by name.
        func audioUnitPresets(_ slotID: UUID) -> (factory: [AUAudioUnitPreset], user: [URL]) {
            _ = viewState.fileRevision
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return ([], []) }
            let files = (try? FileManager.default.contentsOfDirectory(at: auPresetFolder(node.component), includingPropertiesForKeys: nil)) ?? []
            let user = files.filter { $0.pathExtension == "aupreset" }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            return (node.unit.factoryPresets ?? [], user)
        }
    #endif
    #if AUDIO_UNITS

        func applyAudioUnitPreset(_ preset: AUAudioUnitPreset, slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return }
            node.unit.currentPreset = preset
            node.notifyParametersChanged()
            captureAudioUnitStates()
            captureJSFXStates()
        }
    #endif
    #if AUDIO_UNITS

        func applyAudioUnitPreset(file url: URL, slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode,
                  let data = try? Data(contentsOf: url),
                  let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else {
                audioState.errorMessage = String(localized: "The preset could not be loaded.")
                return
            }
            node.unit.fullState = state
            node.notifyParametersChanged() // so the plugin's interface shows the new values
            captureAudioUnitStates()
            captureJSFXStates()
        }
    #endif
    #if AUDIO_UNITS

        /// Asks for a name and saves the unit's current settings as an `.aupreset` file.
        func saveAudioUnitPreset(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode, let state = node.unit.fullState, let name = Self.askForName(title: String(localized: "Save preset"),
                                                                                                                                     message: String(localized: "Saves the current settings of “\(node.component.name)”."),
                                                                                                                                     defaultName: "") else { return }
            let folder = auPresetFolder(node.component)
            let url = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".aupreset")
            if FileManager.default.fileExists(atPath: url.path),
               !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                return
            }
            var preset = state
            preset["name"] = name
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let data = try PropertyListSerialization.data(fromPropertyList: preset, format: .xml, options: 0)
                try data.write(to: url, options: .atomic)
                viewState.fileRevision += 1 // menus list the presets
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }
    #endif
    #if AUDIO_UNITS

        func deleteAudioUnitPreset(file url: URL) {
            guard Self.confirm(String(localized: "Delete the preset “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            viewState.fileRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        func revealAudioUnitPresets(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return }
            let folder = auPresetFolder(node.component)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    #endif
    #if AUDIO_UNITS

        func auNode(for slot: EffectSlot, component: AUComponent, state: Data?, sampleRate: Double) -> AUNode? {
            if let node = effectState.effectNodes[slot.id] as? AUNode, node.component.isSamePlugin(as: component), node.sampleRate == sampleRate,
               !(effectState.auReloads.contains(slot.id) && effectState.loadedAUs[slot.id] != nil)
            {
                return node
            }
            if let loaded = effectState.loadedAUs[slot.id], loaded.component.isSamePlugin(as: component), loaded.sampleRate == sampleRate {
                effectState.loadedAUs[slot.id] = nil
                if effectState.auReloads.remove(slot.id) != nil {
                    auInterfaces.freshUnits.insert(ObjectIdentifier(loaded.unit.auAudioUnit))
                }
                do {
                    let node = try AUNode(unit: loaded.unit, component: component, sampleRate: sampleRate, maxFrames: EffectEngine.maxFrames)
                    // Again after initializing: some units reset their state then.
                    if loaded.state != nil {
                        AUNode.applyState(loaded.state, to: node.unit)
                        node.notifyParametersChanged()
                    }
                    #if CLAP
                        // Moved from the plugin's other format without its state: its values by name.
                        if let source = effectState.pendingFormatParams.removeValue(forKey: slot.id) {
                            let parameters = (node.unit.parameterTree?.allParameters ?? []).filter { $0.flags.contains(.flag_IsWritable) }
                            let target = parameters.map { PluginFormats.Parameter(name: $0.displayName, min: Double($0.minValue),
                                                                                  max: Double($0.maxValue), value: Double($0.value)) }
                            let values = PluginFormats.transfer(from: source, to: target)
                            for (index, value) in values {
                                parameters[index].value = AUValue(value)
                            }
                            node.notifyParametersChanged()
                            effectState.formatNotes[slot.id] = String(localized: "Taken over from the other format: \(values.count) of \(source.count) parameters (by name); the rest of its settings start fresh.")
                        }
                    #endif
                    effectState.auErrors[slot.id] = nil
                    return node
                } catch {
                    effectState.auErrors[slot.id] = error.localizedDescription
                    effectState.failedAUs[slot.id] = (component, sampleRate)
                    return nil
                }
            }
            if let failed = effectState.failedAUs[slot.id], failed.component.isSamePlugin(as: component), failed.sampleRate == sampleRate {
                return nil
            }
            // A new sample rate needs a new instance; it takes over the current settings.
            let current = (effectState.effectNodes[slot.id] as? AUNode)?.stateData ?? state
            loadAudioUnit(slot.id, component: component, state: current, sampleRate: sampleRate)
            return nil
        }
    #endif
    #if AUDIO_UNITS

        /// Instantiates an Audio Unit in the background (AUv3 out of process, AUv2 in process);
        /// when it's ready, the chain is rebuilt with it.
        func loadAudioUnit(_ slotID: UUID, component: AUComponent, state: Data?, sampleRate: Double) {
            guard effectState.loadingAUs[slotID] != sampleRate else { return }
            effectState.loadingAUs[slotID] = sampleRate
            let description = AudioComponentDescription(componentType: component.type, componentSubType: component.subtype,
                                                        componentManufacturer: component.manufacturer,
                                                        componentFlags: 0, componentFlagsMask: 0)
            AVAudioUnit.instantiate(with: description, options: []) { [weak self] unit, error in
                onMainSoon {
                    guard let self, self.effectState.loadingAUs[slotID] == sampleRate else { return }
                    self.effectState.loadingAUs[slotID] = nil
                    guard let unit else {
                        // Loaded anew for an interface: the running one stays.
                        if self.effectState.auReloads.remove(slotID) != nil {
                            self.effectState.auReopenWindows.remove(slotID)
                            Log.plugins.note("the Audio Unit could not be loaded anew; it keeps running")
                            return
                        }
                        self.effectState.auErrors[slotID] = error?.localizedDescription
                            ?? String(localized: "The Audio Unit could not be loaded. Is it still installed?")
                        self.effectState.failedAUs[slotID] = (component, sampleRate)
                        return
                    }
                    AUNode.noteDefaults(of: unit.auAudioUnit, component: component)
                    AUNode.applyState(state, to: unit.auAudioUnit)
                    self.effectState.loadedAUs[slotID] = (unit, component, sampleRate, state)
                    self.pushEffects()
                }
            }
        }
    #endif

    var isEffectsEditorVisible: Bool {
        effectsWindow.isVisible
    }

    func hideEffectsEditor() {
        effectsWindow.hide()
    }

    /// Whether a rack window is open (`pair == nil`: the rack with all chains).
    func isRackOpen(pair: Int?) -> Bool {
        #if !MINIMAL
            viewState.rackWindows[Self.rackKey(pair: pair)] != nil
        #else
            false
        #endif
    }

    func closeRack(pair: Int?) {
        #if !MINIMAL
            viewState.rackWindows[Self.rackKey(pair: pair)]?.close()
        #endif
    }

    func showEffectsEditor(pair: Int? = nil, slot: UUID? = nil) {
        effectsWindow.show(pair: pair, slot: slot)
    }
}
