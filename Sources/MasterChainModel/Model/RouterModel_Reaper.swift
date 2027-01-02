import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Foundation
import MasterChainCore
import UniformTypeIdentifiers

/// REAPER interoperability beyond the chain files (which are REAPER FX chains anyway): chains
/// made ready for REAPER and taken from it, and MasterChain's JSFX in REAPER's Effects folder.
extension RouterModel {
    // MARK: Helpers

    /// A chain as REAPER keeps it: Audio Units' state as XML property lists.
    package func reaperReady(_ preset: ChainPreset) -> ChainPreset {
        var preset = preset
        preset.slots = preset.slots.map { slot in
            var slot = slot
            if case let .audioUnit(component, state) = slot.effect {
                slot.effect = .audioUnit(component, state: Reaper.xmlState(Self.withoutParams(state)))
            }
            return slot
        }
        return preset
    }

    /// A chain from REAPER: JSFX found in the JSFX folders, Audio Units found among the
    /// installed ones (by the codes in their state, else by maker and name).
    package func fromReaper(_ preset: ChainPreset) -> ChainPreset {
        var preset = preset
        preset.slots = preset.slots.map { slot in
            var slot = slot
            switch slot.effect {
            case let .jsfx(path, sliders):
                slot.effect = .jsfx(path: Reaper.resolveJSFX(path, in: jsfxFolders), sliders: sliders)
            case .audioUnit(var component, let state) where component.type == 0:
                if let codes = Reaper.componentCodes(inState: state) {
                    component.type = codes.type
                    component.subtype = codes.subtype
                    component.manufacturer = codes.manufacturer
                } else if let found = AVAudioUnitComponentManager.shared().components(passingTest: { c, _ in
                    c.name == component.name && c.manufacturerName == component.manufacturerName
                }).first {
                    component.type = found.audioComponentDescription.componentType
                    component.subtype = found.audioComponentDescription.componentSubType
                    component.manufacturer = found.audioComponentDescription.componentManufacturer
                }
                slot.effect = .audioUnit(component, state: state)
            default:
                break
            }
            return slot
        }
        return preset
    }

    /// An Audio Unit's state without MasterChain's note of its changed parameters (REAPER gives
    /// the state to the unit as it is; the values are in the state anyway).
    package static func withoutParams(_ state: Data?) -> Data? {
        guard let state, var plist = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any],
              plist.removeValue(forKey: ReadableChains.auParamsKey) != nil else { return state }
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    /// Puts MasterChain's JSFX (the built-in EQ, the gain staging) into REAPER's Effects folder
    /// when saved chains use them (and REAPER is installed), so REAPER plays them.
    package func installReaperJSFX(for chains: [ChainPreset]) {
        guard let effects = Reaper.folder("Effects") else { return }
        let slots = chains.flatMap(\.slots)
        let usesEQ = slots.contains { slot in
            if case .eq = slot.effect {
                return true
            }
            return false
        }
        let usesGain = slots.contains { $0.inputGain != 0 || $0.outputGain != 0 }
        for (path, text, used) in [(Reaper.eqJSFXPath, Reaper.eqJSFX, usesEQ), (Reaper.gainJSFXPath, Reaper.gainJSFX, usesGain)] where used {
            let url = effects.appendingPathComponent(path)
            guard (try? String(contentsOf: url, encoding: .utf8)) != text else { continue }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url, options: .atomic)
        }
        // The EQ's built-in curves next to it, as its factory presets (your own are in the
        // presets folder, shared when saved in REAPER's).
        if usesEQ {
            let bank = RPL.Bank(name: "JS: " + Reaper.eqJSFXPath,
                                presets: Self.eqFactoryPresets.map { RPL.Preset(name: $0.name, sliders: $0.sliders) })
            let url = effects.appendingPathComponent(Reaper.eqJSFXPath + ".rpl")
            if RPL.load(url) != bank {
                try? RPL.save(bank, to: url)
            }
        }
    }

}
