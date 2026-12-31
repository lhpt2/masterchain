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
        let new = Dialogs.chooseFolders(title: String(localized: "Add a JSFX folder")).map(\.path).filter { !jsfxFolders.contains($0) }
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

    #if JSFX && !MINIMAL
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
    #if JSFX && !MINIMAL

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
        var made: (any EffectWindow)?
        #if JSFX && !MINIMAL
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

    var isEffectsEditorVisible: Bool {
        ui?.isEffectsEditorVisible ?? false
    }

    func hideEffectsEditor() {
        ui?.hideEffectsEditor()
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
        ui?.showEffectsEditor(pair: pair, slot: slot)
    }
}
