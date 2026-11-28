import AppKit
import Carbon.HIToolbox
@preconcurrency import AudioToolbox
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import Observation
import MasterChainCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
#if JSFX
    // MARK: JSFX presets (as in REAPER: factory .rpl, your presets in presets/js-….ini)

    /// Factory presets (from the plugin's `.rpl`) and your own presets of a JSFX slot.
    func jsfxPresets(_ slotID: UUID) -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = viewState.fileRevision
        guard let node = effectState.effectNodes[slotID] as? JSFXNode else { return ([], []) }
        return (JSFXPresets.load(bankPath: node.info.factoryBankPath), JSFXPresets.userPresets(forPlugin: node.path))
    }
    #endif
#if JSFX

    func applyJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID, in pair: Int) {
        // Its own data (plugins like ReEQ keep their settings there): loaded into the plugin.
        if !preset.data.isEmpty, let node = effectState.effectNodes[slotID] as? JSFXNode {
            node.loadState(sliders: preset.sliders, data: preset.data)
        }
        updateSlot(slotID, in: pair) { slot in
            guard case .jsfx(let path, _) = slot.kind else { return }
            slot.kind = .jsfx(path: path, sliders: preset.sliders)
        }
    }
    #endif
#if JSFX

    /// Asks for a name and saves the slot's current slider values as a user preset.
    func saveJSFXPreset(slot slotID: UUID, in pair: Int) {
        guard let node = effectState.effectNodes[slotID] as? JSFXNode,
              let slot = chain(for: pair).first(where: { $0.id == slotID }),
              case .jsfx(_, let values) = slot.kind else { return }
        guard let name = Self.askForName(title: String(localized: "Save preset"),
                                         message: String(localized: "Saves the current settings of “\(node.info.name)”."),
                                         defaultName: "") else { return }
        if JSFXPresets.userPresets(forPlugin: node.path).contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        // Store every slider, so the preset is complete even if defaults change – and the
        // plugin's own data (`@serialize`), where plugins like ReEQ keep their settings.
        var sliders: [Int: Double] = [:]
        for slider in node.info.sliders { sliders[slider.index] = values[slider.index] ?? slider.defaultValue }
        let saved = node.savedState()
        do {
            try JSFXPresets.save(JSFXPreset(name: name, sliders: sliders, data: saved?.data ?? Data()), forPlugin: node.path)
            viewState.fileRevision += 1 // menus list the presets
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }
    #endif
#if JSFX

    func deleteJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID) {
        guard let node = effectState.effectNodes[slotID] as? JSFXNode,
              Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        do {
            try JSFXPresets.delete(named: preset.name, forPlugin: node.path)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }
    #endif

    // MARK: EQ presets (those of its JSFX in REAPER: presets/js-MasterChain_10-band EQ.ini)

    /// The built-in curves as presets (the EQ's factory presets; in REAPER the `.rpl` next to
    /// its JSFX).
    static var eqFactoryPresets: [JSFXPreset] {
        EQCurve.allCases.map { curve in
            var profile = EQProfile(name: "")
            profile.gains = curve.gains
            return JSFXPreset(name: curve.localizedName, sliders: EQPresetSliders.sliders(of: profile))
        }
    }

    /// Factory presets (the built-in curves) and your own presets of the 10-band EQ.
    func eqPresets() -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = viewState.fileRevision
        return (Self.eqFactoryPresets, JSFXPresets.userPresets(forPlugin: JSFXPresets.eqPluginPath))
    }

    /// Sets an EQ profile's bands, Qs and preamp from a preset (its name stays).
    func applyEQPreset(_ preset: JSFXPreset, to profileID: UUID) {
        updateEQProfile(profileID) { EQPresetSliders.apply(preset.sliders, to: &$0) }
    }

    /// Asks for a name and saves an EQ profile's settings as a user preset.
    func saveEQPreset(from profileID: UUID) {
        guard let profile = eqProfile(profileID) else { return }
        guard let name = Self.askForName(title: String(localized: "Save preset"),
                                         message: String(localized: "Saves the current settings of the 10-band EQ."),
                                         defaultName: "") else { return }
        if JSFXPresets.userPresets(forPlugin: JSFXPresets.eqPluginPath).contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        do {
            try JSFXPresets.save(JSFXPreset(name: name, sliders: EQPresetSliders.sliders(of: profile)), forPlugin: JSFXPresets.eqPluginPath)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    func deleteEQPreset(_ preset: JSFXPreset) {
        guard Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        do {
            try JSFXPresets.delete(named: preset.name, forPlugin: JSFXPresets.eqPluginPath)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    func revealPresetsFolder() {
        try? FileManager.default.createDirectory(at: JSFXPresets.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(JSFXPresets.folder)
    }
}
