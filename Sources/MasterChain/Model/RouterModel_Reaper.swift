import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Foundation
import MasterChainCore
import UniformTypeIdentifiers

/// REAPER interoperability beyond the chain files (which are REAPER FX chains anyway): the input
/// mixer as a track template or project (mixes as folder tracks, their sources inside) and back –
/// so a live setup continues in REAPER, and a REAPER mix can be taken over for live use; and
/// MasterChain's JSFX in REAPER's Effects folder.
extension RouterModel {
    // MARK: The mixer

    /// Saves the input mixer as a REAPER track template (or a whole project): a folder track per
    /// mix, its sources inside, with their chains, levels and the outputs they play on.
    func exportReaperMixer(project: Bool) {
        guard !inputMixes.isEmpty else { return }
        captureAudioUnitStates()
        captureJSFXStates()
        let ext = project ? Reaper.projectExtension : Reaper.trackTemplateExtension
        let panel = NSSavePanel()
        panel.title = project ? String(localized: "Export the mixes as a REAPER project") : String(localized: "Export the mixes as a REAPER track template")
        panel.message = String(localized: "Each mix becomes a folder track with its sources inside; inputs of the interface become the tracks' inputs. Applications can't play into REAPER this way – their tracks keep their effects and levels.")
        panel.nameFieldStringValue = String(localized: "MasterChain mixes") + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext)].compactMap(\.self)
        panel.directoryURL = project ? nil : Reaper.folder("TrackTemplates")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var mixer = mixerSnapshot(windows: [:])
        mixer.chains = mixer.chains.map { var c = $0; c.chain = reaperReady(c.chain); return c }
        guard let text = Reaper.tracks(for: mixer, project: project) else {
            audioState.errorMessage = String(localized: "The mixes could not be exported.")
            return
        }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            installReaperJSFX(for: mixer.chains.map(\.chain))
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// Takes the mixes of a REAPER track template or project: folder tracks become mixes, the
    /// tracks inside their sources (by MasterChain's data, or the track's audio input). Replaces
    /// the mixes, or adds them.
    func importReaperMixer() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import mixes from REAPER")
        panel.message = String(localized: "Folder tracks become mixes, the tracks in them their sources: tracks exported by MasterChain as they were, others by their audio input.")
        panel.allowedContentTypes = [Reaper.trackTemplateExtension, Reaper.projectExtension, "rpp"].compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = Reaper.folder("TrackTemplates")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url,
              let data = try? Data(contentsOf: url) else { return }
        let name = url.deletingPathExtension().lastPathComponent
        guard let imported = Reaper.mixer(fromTracks: String(decoding: data, as: UTF8.self), name: name),
              !imported.mixer.mixes.isEmpty
        else {
            audioState.errorMessage = String(localized: "“\(name)” holds no tracks MasterChain can take as mixes or sources.")
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Import \(imported.mixer.mixes.count) mix(es) from “\(name)”")
        alert.informativeText = String(localized: "Replace your mixes with them, or add them to your mixes?")
        alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        let answer = alert.runModal()
        guard answer != .alertThirdButtonReturn else { return }
        var mixer = imported.mixer
        mixer.chains = mixer.chains.map { var c = $0; c.chain = fromReaper(c.chain); return c }
        if answer == .alertFirstButtonReturn {
            mixer = addedToCurrentMixes(mixer)
        }
        let slots = applyMixer(mixer)
        audioState.errorMessage = reaperNotice(skippedEffects: imported.skippedEffects, skippedTracks: imported.skippedTracks, slots: slots)
    }

    /// An imported mixer as an addition to the current one: the mixes get IDs of their own
    /// where they clash, sources whose chain key is taken get chains of their own.
    private func addedToCurrentMixes(_ imported: MasterChainScene.Mixer) -> MasterChainScene.Mixer {
        var result = MasterChainScene.Mixer(mixes: inputMixes, chains: [], inputGains: [:])
        let takenKeys = Set(sourceChains.map(\.key))
        var renamed: [String: String] = [:]
        for var mix in imported.mixes {
            if inputMixes.contains(where: { $0.id == mix.id }) {
                let old = Self.mixChainKey(mix.id)
                mix.id = UUID()
                renamed[old] = Self.mixChainKey(mix.id)
            }
            for index in mix.sources.indices {
                let key = mix.sources[index].chainKey
                guard takenKeys.contains(key), imported.chains.contains(where: { $0.key == key }) else { continue }
                let own = renamed[key] ?? MixSource.newChainKey(for: mix.sources[index].kind)
                renamed[key] = own
                mix.sources[index].chain = own
            }
            result.mixes.append(mix)
        }
        result.mixes = Array(result.mixes.prefix(InputMix.maxMixes))
        result.chains = imported.chains.map { var c = $0; c.key = renamed[c.key] ?? c.key; return c }
        for (key, gain) in imported.inputGains {
            result.inputGains[renamed[key] ?? key] = gain
        }
        return result
    }

    // MARK: Helpers

    /// A chain as REAPER keeps it: Audio Units' state as XML property lists.
    func reaperReady(_ preset: ChainPreset) -> ChainPreset {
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
    func fromReaper(_ preset: ChainPreset) -> ChainPreset {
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
    static func withoutParams(_ state: Data?) -> Data? {
        guard let state, var plist = try? PropertyListSerialization.propertyList(from: state, format: nil) as? [String: Any],
              plist.removeValue(forKey: ReadableChains.auParamsKey) != nil else { return state }
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    /// Puts MasterChain's JSFX (the built-in EQ, the gain staging) into REAPER's Effects folder
    /// when saved chains use them (and REAPER is installed), so REAPER plays them.
    func installReaperJSFX(for chains: [ChainPreset]) {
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

    /// What didn't come along from REAPER, as a note (`nil`: everything did).
    private func reaperNotice(skippedEffects: Int, skippedTracks: [String], slots: [EffectSlot]) -> String? {
        var notes: [String] = []
        if skippedEffects > 0 {
            notes.append(String(localized: "\(skippedEffects) effect(s) MasterChain doesn't run (VST and others) were left out."))
        }
        let missingJSFX = slots.compactMap(\.jsfxPath).filter { !$0.hasPrefix("/") }
        if !missingJSFX.isEmpty {
            notes.append(String(localized: "Not found in your JSFX folders: \(missingJSFX.joined(separator: ", "))."))
        }
        let missingAU = slots.compactMap(\.audioUnit).filter { $0.type == 0 }.map(\.name)
        if !missingAU.isEmpty {
            notes.append(String(localized: "Audio Units not installed here: \(missingAU.joined(separator: ", "))."))
        }
        if !skippedTracks.isEmpty {
            notes.append(String(localized: "Tracks without an audio input were left out: \(skippedTracks.joined(separator: ", "))."))
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}
