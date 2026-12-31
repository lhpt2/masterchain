import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CoreAudioKit
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Audio Units: their folders, components, windows and presets (only in the editions with them).
extension RouterModel {
    #if AUDIO_UNITS

        /// Registers the Audio Units of `auFolders` (at launch, before chains load them).
        package func registerExtraAudioUnits() {
            effectState.extraAudioUnits = AUFolders.register(auFolders)
        }
    #endif
    #if AUDIO_UNITS

        package func addAudioUnitFolder() {
            let new = Dialogs.chooseFolders(title: String(localized: "Add an Audio Unit folder")).map(\.path).filter { !auFolders.contains($0) }
            if !new.isEmpty {
                auFolders += new
            }
        }
    #endif
    #if AUDIO_UNITS

        /// Takes a folder out of the list (its Audio Units stay registered until MasterChain quits).
        package func removeAudioUnitFolder(_ folder: String) {
            auFolders.removeAll { $0 == folder }
        }
    #endif
    #if AUDIO_UNITS

        package func revealAudioUnitFolder() {
            let folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Audio/Plug-Ins/Components", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }

        /// Where an Audio Unit (v2) is installed: the .component bundle whose Info.plist lists it, in
        /// the Audio Unit folders (the system's, yours, the ones added in Settings). Nil for one not
        /// found there (e.g. an AUv3 inside an app).
        package func audioUnitBundleURL(_ component: AUComponent) -> URL? {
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
        package func availableAudioUnits() -> [AUComponent] {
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
        package func addAudioUnit(_ component: AUComponent, to pair: Int) -> UUID? {
            guard chain(for: pair).count < EffectChain.maxSlotsPerPair else { return nil }
            let slot = EffectSlot(kind: .audioUnit(component, state: nil))
            updateChain(for: pair) { $0.append(slot) }
            return slot.id
        }
    #endif
    #if AUDIO_UNITS

        /// The running Audio Unit of a slot (`nil` while loading or if it failed).
        /// Replaces an effect by an Audio Unit (keeping its place, bypass and gain staging).
        package func replaceWithAudioUnit(_ slotID: UUID, in pair: Int, component: AUComponent) {
            updateSlot(slotID, in: pair) { $0.kind = .audioUnit(component, state: nil) }
        }
    #endif
    #if AUDIO_UNITS

        package func audioUnit(_ slotID: UUID) -> AUAudioUnit? {
            (effectState.effectNodes[slotID] as? AUNode)?.unit
        }
    #endif
    #if AUDIO_UNITS

        /// The last render error of a running Audio Unit (`nil` if it renders fine).
        package func audioUnitRenderError(_ slotID: UUID) -> OSStatus? {
            (effectState.effectNodes[slotID] as? AUNode)?.renderError
        }
    #endif
    #if AUDIO_UNITS

        package func setAudioUnitInterfaceSize(_ size: CGSize, for slotID: UUID) {
            if effectState.auInterfaceSizes[slotID] != size {
                effectState.auInterfaceSizes[slotID] = size
            }
        }
    #endif
    #if AUDIO_UNITS

        /// A picture of the slot's interface where another place shows it (for a live preview);
        /// `nil` if none is on screen. Interfaces from another process (AUv3) may come out empty.
        package func audioUnitInterfaceSnapshot(_ slotID: UUID, place: String) -> NSImage? {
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
        package func audioUnitInterfaceOwner(_ slotID: UUID) -> String? {
            effectState.auInterfaceOwners[slotID]
        }
    #endif
    #if AUDIO_UNITS

        /// Whether another place than `place` shows the slot's interface right now.
        package func audioUnitInterfaceShownElsewhere(_ slotID: UUID, place: String) -> Bool {
            guard auInterfaces.controllers[slotID] != nil, let owner = effectState.auInterfaceOwners[slotID] else { return false }
            return owner != place
        }
    #endif
    #if AUDIO_UNITS

        /// Brings a slot's interface to `place` (asked for there: opening its window, choosing
        /// "Interface", clicking a preview); the place that showed it then shows a preview.
        package func claimAudioUnitInterface(_ slotID: UUID, place: String) {
            guard effectState.auInterfaceOwners[slotID] != place else { return }
            effectState.auInterfaceOwners[slotID] = place
            effectState.auInterfaceRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        /// Gives up a place's interface (its window closed): another place can show it then.
        package func releaseAudioUnitInterface(_ slotID: UUID, place: String) {
            guard effectState.auInterfaceOwners[slotID] == place else { return }
            effectState.auInterfaceOwners[slotID] = nil
            effectState.auInterfaceRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        /// The slot's interface for `place`, if it is shown there: the place that asks first (or
        /// claims it) shows it; the others get `nil` and show a preview with a click to bring it.
        package func audioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String,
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
        package func requestAudioUnitInterface(_ slotID: UUID, unit: AUAudioUnit, place: String, delay: Double, attempt: Int) {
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
        package static var movesAudioUnitInterfaces: Bool {
            Stored.bool(Keys.auMoveInterfaces, true)
        }
    #endif
    #if AUDIO_UNITS

        /// Loads the slot's unit anew (its current state, same sample rate) – for a unit that gives
        /// out only one interface. A plugin window that asked opens again with the new unit.
        package func reloadAudioUnitForInterface(_ slotID: UUID, place: String) -> Bool {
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
        package func handOutAudioUnitInterface(_ slotID: UUID, unitID: ObjectIdentifier, controller: NSViewController?) {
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
        package func auPresetFolder(_ component: AUComponent) -> URL {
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
        package func audioUnitPresets(_ slotID: UUID) -> (factory: [AUAudioUnitPreset], user: [URL]) {
            _ = viewState.fileRevision
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return ([], []) }
            let shared = Set(reaperAudioUnitPresets(slotID).map(\.name))
            let files = (try? FileManager.default.contentsOfDirectory(at: auPresetFolder(node.component), includingPropertiesForKeys: nil)) ?? []
            let user = files.filter { $0.pathExtension == "aupreset" && !shared.contains($0.deletingPathExtension().lastPathComponent) }
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            return (node.unit.factoryPresets ?? [], user)
        }
    #endif
    #if AUDIO_UNITS

        package func applyAudioUnitPreset(_ preset: AUAudioUnitPreset, slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return }
            effectState.lastPresetNames[slotID] = preset.name
            node.unit.currentPreset = preset
            node.notifyParametersChanged()
            captureAudioUnitStates()
            captureJSFXStates()
        }
    #endif
    #if AUDIO_UNITS

        package func applyAudioUnitPreset(file url: URL, slot slotID: UUID) {
            applyAudioUnitPreset(state: (try? Data(contentsOf: url)) ?? Data(), named: url.deletingPathExtension().lastPathComponent, slot: slotID)
        }

        /// Applies a preset's property list (an `.aupreset` file's, a REAPER preset's).
        package func applyAudioUnitPreset(state data: Data, named name: String, slot slotID: UUID) {
            effectState.lastPresetNames[slotID] = name
            guard let node = effectState.effectNodes[slotID] as? AUNode,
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

        /// REAPER's preset file of a unit (`au-lkjb_Luftikus.ini`).
        package func auPresetFileName(_ component: AUComponent) -> String {
            Reaper.presetFileName(audioUnitManufacturer: component.manufacturerName, name: component.name)
        }

        /// Your presets of the unit in REAPER's preset file (shared with REAPER).
        package func reaperAudioUnitPresets(_ slotID: UUID) -> [Reaper.StatePreset] {
            _ = viewState.fileRevision
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return [] }
            return PluginStatePresets.presets(.audioUnit, file: auPresetFileName(node.component))
        }

        /// The unit's settings as a preset's property list, named.
        private func audioUnitPresetState(_ node: AUNode, named name: String) -> Data? {
            guard var state = node.unit.fullState else { return nil }
            state["name"] = name
            return try? PropertyListSerialization.data(fromPropertyList: state, format: .xml, options: 0)
        }

        /// Whether a preset (its property list) is one of this unit's; tells you if not.
        private func isPreset(_ data: Data, of node: AUNode) -> Bool {
            guard (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] else {
                audioState.errorMessage = String(localized: "The preset could not be loaded.")
                return false
            }
            if let codes = Reaper.componentCodes(inState: data),
               codes.subtype != node.component.subtype || codes.manufacturer != node.component.manufacturer
            {
                audioState.errorMessage = String(localized: "This preset belongs to another plugin.")
                return false
            }
            return true
        }

        /// Exports your presets of the unit as a REAPER preset library (`.rpl`).
        package func exportAudioUnitLibrary(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return }
            let presets = reaperAudioUnitPresets(slotID)
            guard !presets.isEmpty else { return }
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset library"),
                                             message: String(localized: "Saves your presets of “\(node.component.name)” as a REAPER preset library."),
                                             name: node.component.name.replacingOccurrences(of: "/", with: "-") + ".RPL", types: ["rpl", "RPL"]) else { return }
            let text = Reaper.library(.audioUnit, named: "AU: \(node.component.name) (\(node.component.manufacturerName))", presets: presets)
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { audioState.errorMessage = error.localizedDescription }
        }
    #endif
    #if AUDIO_UNITS

        /// Asks for a name and saves the unit's current settings as a preset in REAPER's preset
        /// file of the unit (REAPER lists it too).
        package func saveAudioUnitPreset(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode, node.unit.fullState != nil,
                  let name = Self.askForName(title: String(localized: "Save preset"),
                                             message: String(localized: "Saves the current settings of “\(node.component.name)”."),
                                             defaultName: effectState.lastPresetNames[slotID] ?? "") else { return }
            if reaperAudioUnitPresets(slotID).contains(where: { $0.name == name }),
               !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                return
            }
            effectState.lastPresetNames[slotID] = name
            guard let state = audioUnitPresetState(node, named: name) else { return }
            do {
                try PluginStatePresets.save(.audioUnit, [Reaper.StatePreset(name: name, state: state)], file: auPresetFileName(node.component))
                viewState.fileRevision += 1 // menus list the presets
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }

        package func deleteAudioUnitPreset(named name: String, slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode,
                  Self.confirm(String(localized: "Delete the preset “\(name)”?")) else { return }
            do { try PluginStatePresets.delete(.audioUnit, named: name, file: auPresetFileName(node.component)) } catch {
                audioState.errorMessage = error.localizedDescription
            }
            viewState.fileRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        /// Saves the unit's current settings as an `.aupreset` file anywhere (to pass on, or
        /// for another computer).
        package func exportAudioUnitPreset(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode, var state = node.unit.fullState else { return }
            let name = effectState.lastPresetNames[slotID] ?? node.component.name
            guard let url = Dialogs.saveFile(title: String(localized: "Export preset"),
                                             message: String(localized: "Saves the current settings of “\(node.component.name)” as a preset file."),
                                             name: name.replacingOccurrences(of: "/", with: "-") + ".aupreset", types: ["aupreset"]) else { return }
            state["name"] = url.deletingPathExtension().lastPathComponent
            do {
                let data = try PropertyListSerialization.data(fromPropertyList: state, format: .xml, options: 0)
                try data.write(to: url, options: .atomic)
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
        }

        /// Takes an `.aupreset` file or a REAPER preset library (`.rpl`) from anywhere: into your
        /// presets of the unit (REAPER's preset file); a single preset is applied too. Presets of
        /// another unit are refused.
        package func importAudioUnitPreset(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode,
                  let url = Dialogs.openFile(title: String(localized: "Import preset"), types: ["aupreset", "rpl", "RPL"]),
                  let data = try? Data(contentsOf: url) else { return }
            var presets: [Reaper.StatePreset]
            if url.pathExtension.lowercased() == "rpl" {
                guard let library = Reaper.statePresets(.audioUnit, fromLibrary: String(decoding: data, as: UTF8.self)), !library.presets.isEmpty else {
                    audioState.errorMessage = String(localized: "The preset could not be loaded.")
                    return
                }
                presets = library.presets
            } else {
                presets = [Reaper.StatePreset(name: url.deletingPathExtension().lastPathComponent, state: data)]
            }
            guard presets.allSatisfy({ isPreset($0.state, of: node) }) else { return }
            let existing = Set(reaperAudioUnitPresets(slotID).map(\.name))
            let clashing = presets.filter { existing.contains($0.name) }
            if !clashing.isEmpty,
               !Self.confirm(String(localized: "A preset named “\(clashing[0].name)” already exists. Replace it?"))
            {
                presets.removeAll { existing.contains($0.name) }
            }
            do {
                try PluginStatePresets.save(.audioUnit, presets, file: auPresetFileName(node.component))
                viewState.fileRevision += 1
            } catch {
                audioState.errorMessage = error.localizedDescription
            }
            if url.pathExtension.lowercased() != "rpl" {
                applyAudioUnitPreset(state: data, named: url.deletingPathExtension().lastPathComponent, slot: slotID)
            }
        }

        package func deleteAudioUnitPreset(file url: URL) {
            guard Self.confirm(String(localized: "Delete the preset “\(url.deletingPathExtension().lastPathComponent)”?")) else { return }
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            viewState.fileRevision += 1
        }
    #endif
    #if AUDIO_UNITS

        package func revealAudioUnitPresets(slot slotID: UUID) {
            guard let node = effectState.effectNodes[slotID] as? AUNode else { return }
            let folder = auPresetFolder(node.component)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
    #endif
    #if AUDIO_UNITS

        package func auNode(for slot: EffectSlot, component: AUComponent, state: Data?, sampleRate: Double) -> AUNode? {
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
        package func loadAudioUnit(_ slotID: UUID, component: AUComponent, state: Data?, sampleRate: Double) {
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
}
