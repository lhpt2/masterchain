import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    #if JSFX

        // MARK: JSFX presets (as in REAPER: factory .rpl, your presets in presets/js-….ini)

        /// Factory presets (from the plugin's `.rpl`) and your own presets of a JSFX slot.
        package func jsfxPresets(_ slotID: UUID) -> (factory: [JSFXPreset], user: [JSFXPreset]) {
            _ = viewState.fileRevision
            guard let node = effectState.effectNodes[slotID] as? JSFXNode else { return ([], []) }
            return (JSFXPresets.load(bankPath: node.info.factoryBankPath), JSFXPresets.userPresets(forPlugin: node.path))
        }
    #endif
    #if JSFX

        package func applyJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID, in pair: Int) {
            effectState.lastPresetNames[slotID] = preset.name
            guard let node = effectState.effectNodes[slotID] as? JSFXNode,
                  let slot = chain(for: pair).first(where: { $0.id == slotID }),
                  case let .jsfx(path, _) = slot.kind else { return }
            // What the plugin changed itself (its graphics) into the slot first: otherwise the
            // node takes the preset's values for already sent and the plugin keeps its own.
            captureJSFXState(node, slot: slot, in: pair)
            // Its own data (`@serialize`), if it has any, loaded into the plugin with the sliders.
            if !preset.data.isEmpty {
                node.loadState(sliders: preset.sliders, data: preset.data)
            }
            // Every slider: those the preset doesn't name get their default.
            var sliders: [Int: Double] = [:]
            for definition in node.info.sliders {
                sliders[definition.index] = preset.sliders[definition.index] ?? definition.defaultValue
            }
            updateSlot(slotID, in: pair) { slot in
                slot.kind = .jsfx(path: path, sliders: sliders)
                if !preset.data.isEmpty {
                    slot.jsfxData = preset.data
                }
            }
        }
    #endif
    #if JSFX

        /// Asks for a name and saves the slot's current slider values as a user preset.
        package func saveJSFXPreset(slot slotID: UUID, in pair: Int) {
            guard let node = effectState.effectNodes[slotID] as? JSFXNode,
                  let slot = chain(for: pair).first(where: { $0.id == slotID }) else { return }
            // The plugin's values as they are now (also those it changed itself, in its graphics).
            captureJSFXState(node, slot: slot, in: pair)
            guard let current = chain(for: pair).first(where: { $0.id == slotID }),
                  case let .jsfx(_, values) = current.kind,
                  let name = Self.askForName(title: String(localized: "Save preset"),
                                             message: String(localized: "Saves the current settings of “\(node.info.name)”."),
                                             defaultName: effectState.lastPresetNames[slotID] ?? "") else { return }
            effectState.lastPresetNames[slotID] = name
            if JSFXPresets.userPresets(forPlugin: node.path).contains(where: { $0.name == name }),
               !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
            {
                return
            }
            // Store every slider, so the preset is complete even if defaults change – and the
            // plugin's own data (`@serialize`), where plugins like ReEQ keep their settings.
            var sliders: [Int: Double] = [:]
            for slider in node.info.sliders {
                sliders[slider.index] = values[slider.index] ?? slider.defaultValue
            }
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

        package func deleteJSFXPreset(_ preset: JSFXPreset, slot slotID: UUID) {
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
    package static var eqFactoryPresets: [JSFXPreset] {
        EQCurve.allCases.map { curve in
            var profile = EQProfile(name: "")
            profile.gains = curve.gains
            return JSFXPreset(name: curve.localizedName, sliders: EQPresetSliders.sliders(of: profile))
        }
    }

    /// Factory presets (the built-in curves) and your own presets of the 10-band EQ.
    package func eqPresets() -> (factory: [JSFXPreset], user: [JSFXPreset]) {
        _ = viewState.fileRevision
        return (Self.eqFactoryPresets, JSFXPresets.userPresets(forPlugin: JSFXPresets.eqPluginPath))
    }

    /// Sets an EQ profile's bands, Qs and preamp from a preset (its name stays).
    package func applyEQPreset(_ preset: JSFXPreset, to profileID: UUID) {
        effectState.lastPresetNames[profileID] = preset.name
        updateEQProfile(profileID) { EQPresetSliders.apply(preset.sliders, to: &$0) }
    }

    /// Asks for a name and saves an EQ profile's settings as a user preset.
    package func saveEQPreset(from profileID: UUID) {
        guard let profile = eqProfile(profileID), let name = Self.askForName(title: String(localized: "Save preset"),
                                                                             message: String(localized: "Saves the current settings of the 10-band EQ."),
                                                                             defaultName: effectState.lastPresetNames[profileID] ?? "") else { return }
        effectState.lastPresetNames[profileID] = name
        if JSFXPresets.userPresets(forPlugin: JSFXPresets.eqPluginPath).contains(where: { $0.name == name }),
           !Self.confirm(String(localized: "A preset named “\(name)” already exists. Replace it?"))
        {
            return
        }
        do {
            try JSFXPresets.save(JSFXPreset(name: name, sliders: EQPresetSliders.sliders(of: profile)), forPlugin: JSFXPresets.eqPluginPath)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    package func deleteEQPreset(_ preset: JSFXPreset) {
        guard Self.confirm(String(localized: "Delete the preset “\(preset.name)”?")) else { return }
        do {
            try JSFXPresets.delete(named: preset.name, forPlugin: JSFXPresets.eqPluginPath)
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    // MARK: Preset libraries (.rpl), as REAPER exports and imports them

    /// Your presets of a plugin (`path`: a JSFX's file, or `JSFXPresets.eqPluginPath`) saved as
    /// a preset library – REAPER's FX window imports it (Presets → Import preset library).
    package func exportPresetLibrary(forPlugin path: String) {
        let presets = JSFXPresets.userPresets(forPlugin: path)
        guard !presets.isEmpty else { return }
        let reaperName = Reaper.presetFileName(forJSFX: path).dropFirst(3).dropLast(4) // js-….ini
        guard let url = Dialogs.saveFile(title: String(localized: "Export preset library"),
                                         name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent + ".rpl",
                                         types: ["rpl"]) else { return }
        // named as REAPER names a plugin's library
        let name = "JS: " + (path.hasPrefix("/") ? String(reaperName).replacingOccurrences(of: "_", with: "/") : path)
        let text = Reaper.library(named: name, presets: presets.map { Reaper.Preset(name: $0.name, sliders: $0.sliders, data: $0.data) })
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// A preset library's presets taken into your presets of a plugin (those of the same name
    /// replaced), as REAPER imports one.
    package func importPresetLibrary(forPlugin path: String) {
        guard let url = Dialogs.openFile(title: String(localized: "Import preset library"), types: ["rpl"]),
              let data = try? Data(contentsOf: url) else { return }
        guard let library = Reaper.presets(fromLibrary: String(decoding: data, as: UTF8.self)) else {
            audioState.errorMessage = String(localized: "“\(url.lastPathComponent)” is no preset library.")
            return
        }
        do {
            for preset in library.presets {
                try JSFXPresets.save(JSFXPreset(name: preset.name, sliders: preset.sliders, data: preset.data), forPlugin: path)
            }
            viewState.fileRevision += 1
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    package func revealPresetsFolder() {
        try? FileManager.default.createDirectory(at: JSFXPresets.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(JSFXPresets.folder)
    }
}

extension EQCurve {
    /// The curve's name as the EQ's presets show it.
    package var localizedName: String {
        switch self {
        case .flat: String(localized: "Flat")
        case .bassBoost: String(localized: "Bass boost")
        case .trebleBoost: String(localized: "Treble boost")
        case .loudness: String(localized: "Loudness")
        case .vocal: String(localized: "Vocal")
        case .bassCut: String(localized: "Bass cut")
        }
    }
}
