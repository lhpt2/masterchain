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
    // MARK: JSFX presets (RPL, like REAPER)

    /// Factory presets (from the plugin's `.rpl`) and the user's own presets of a JSFX slot.
    func jsfxPresets(_ slotID: UUID) -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = viewState.fileRevision
        guard let node = effectState.effectNodes[slotID] as? JSFXNode else { return ([], []) }
        return (JSFXPresets.load(bankPath: node.info.factoryBankPath),
                JSFXPresets.load(bankPath: JSFXPresets.userBankPath(forPlugin: node.path)))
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
        let bank = JSFXPresets.userBankPath(forPlugin: node.path)
        if JSFXPresets.load(bankPath: bank).contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        // Store every slider, so the preset is complete even if defaults change – and the
        // plugin's own data (`@serialize`), where plugins like ReEQ keep their settings.
        var sliders: [Int: Double] = [:]
        for slider in node.info.sliders { sliders[slider.index] = values[slider.index] ?? slider.defaultValue }
        let saved = node.savedState()
        do {
            try JSFXPresets.save(JSFXPreset(name: name, sliders: sliders, data: saved?.data ?? Data()), toBank: bank, bankName: node.info.name)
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
            try JSFXPresets.delete(named: preset.name, fromBank: JSFXPresets.userBankPath(forPlugin: node.path))
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }
    #endif

    // MARK: EQ presets (same RPL format)

    /// Factory presets (the built-in curves) and the user's own presets of the 10-band EQ.
    func eqPresets() -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = viewState.fileRevision
        let factory = EQCurve.allCases.map { curve in
            var profile = EQProfile(name: "")
            profile.gains = curve.gains
            return JSFXPreset(name: curve.localizedName, sliders: EQPresetSliders.sliders(of: profile))
        }
        let user = RPL.load(JSFXPresets.eqBankURL)?.presets.map { JSFXPreset(name: $0.name, sliders: $0.sliders) } ?? []
        return (factory, user)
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
        var bank = RPL.load(JSFXPresets.eqBankURL) ?? RPL.Bank(name: JSFXPresets.eqBankName)
        if bank.presets.contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?")) { return }
        bank.set(RPL.Preset(name: name, sliders: EQPresetSliders.sliders(of: profile)))
        do {
            try RPL.save(bank, to: JSFXPresets.eqBankURL)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    func deleteEQPreset(_ preset: JSFXPreset) {
        guard Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        guard var bank = RPL.load(JSFXPresets.eqBankURL) else { return }
        bank.remove(named: preset.name)
        do {
            try RPL.save(bank, to: JSFXPresets.eqBankURL)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    func revealJSFXPresetsFolder() {
        try? FileManager.default.createDirectory(at: JSFXPresets.userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(JSFXPresets.userFolder)
    }
}
