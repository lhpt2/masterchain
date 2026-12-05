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

/// Saved chains (REAPER FX chains): where they are, saving, loading, the chains pairs start with.
extension RouterModel {
    // MARK: Saved chains (like REAPER's FX chains)

    /// MasterChain's own chains folder, named as REAPER's:
    /// ~/Library/Application Support/MasterChain/FXChains
    var ownChainsFolder: URL {
        AppFolders.folder("FXChains")
    }

    /// REAPER's FX chains folder, if REAPER is installed.
    var reaperChainsFolder: URL? {
        Reaper.folder("FXChains")
    }

    /// Where chains are saved (Settings → Chains & presets): REAPER's FX chains folder, or
    /// MasterChain's own.
    var chainsFolder: URL {
        effectState.chainsInReaper ? reaperChainsFolder ?? ownChainsFolder : ownChainsFolder
    }

    /// Saved chains (REAPER FX chains) in both folders, alphabetically; a name once (the folder
    /// chains are saved in wins).
    func savedChains() -> [(name: String, url: URL)] {
        _ = viewState.fileRevision
        // in steps with their types: one chained expression took the type checker 150 ms
        var folders: [URL] = [chainsFolder]
        for folder in [ownChainsFolder, reaperChainsFolder] {
            if let folder, folder != chainsFolder {
                folders.append(folder)
            }
        }
        var seen = Set<String>()
        var chains: [(name: String, url: URL)] = []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.pathExtension == Reaper.chainExtension && seen.insert(url.lastPathComponent.lowercased()).inserted {
                chains.append((name: url.deletingPathExtension().lastPathComponent, url: url))
            }
        }
        chains.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return chains
    }

    /// A saved chain by its file name (as launch settings and rules name it), in either folder.
    func chainFile(named fileName: String) -> URL? {
        savedChains().first { $0.url.lastPathComponent == fileName }?.url
    }

    /// Reads a chain file (a REAPER FX chain), with how many effects were left out.
    func readChainFile(_ url: URL) throws -> (preset: ChainPreset, skipped: Int) {
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        guard let imported = Reaper.chain(fromRfx: String(decoding: data, as: UTF8.self), name: name) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (fromReaper(imported.chain), imported.skipped)
    }

    /// Asks for a name and saves the pair's chain as a file.
    func saveChain(of pair: Int) {
        guard !chain(for: pair).isEmpty else { return }
        captureAudioUnitStates()
        captureJSFXStates()
        guard let name = Self.askForName(title: String(localized: "Save effect chain"),
                                         message: String(localized: "Saves the chain of \(pairLabel(pair)) so you can load it on any pair later."),
                                         defaultName: chainSummary(for: pair)) else { return }
        let url = chainsFolder.appendingPathComponent(Reaper.chainFileName(for: name))
        if FileManager.default.fileExists(atPath: url.path),
           !Self.confirm(String(localized: "A chain named “\(name)” already exists. Replace it?"))
        {
            return
        }
        do {
            try FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
            let windows = effectState.saveWindowsWithChains ? viewState.jsfxGraphicsWindows : [:]
            let withRack = effectState.rackWindowsWithChains
            let preset = ChainPreset(name: name, chain: chain(for: pair), profiles: eqProfiles,
                                     window: { windows[$0]?.windowState },
                                     rack: withRack ? openRackStates()[Self.rackKey(pair: pair)] : nil)
            // A REAPER FX chain that holds all of it (REAPER reads it as it is).
            guard let text = Reaper.rfx(for: reaperReady(preset)) else { throw CocoaError(.fileWriteUnknown) }
            try Data(text.utf8).write(to: url, options: .atomic)
            installReaperJSFX(for: [preset])
            viewState.fileRevision += 1
            rememberLoadedChain(name, for: pair)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// Loads a saved chain into a pair, replacing its chain or appending to it.
    /// `restoreWindows` overrides the "restore FX window positions" option (e.g. at launch).
    func loadChain(_ url: URL, into pair: Int, append: Bool, restoreWindows: Bool? = nil, restoreRack: Bool = true) {
        do {
            let (preset, skipped) = try readChainFile(url)
            let result = preset.instantiate()
            if !result.newProfiles.isEmpty {
                eqProfiles += result.newProfiles
            }
            updateChain(for: pair) { chain in
                chain = append ? chain + result.slots : result.slots
            }
            // Replacing names the pair's chain; appending leaves it (now shown as modified).
            if !append {
                rememberLoadedChain(preset.name, for: pair)
            }
            if let notice = versionNotice(kind: String(localized: "chain"), slots: result.slots, skipped: skipped) {
                audioState.errorMessage = notice
            }
            if restoreWindows ?? effectState.restoreWindowsWithChains {
                // Same order as in the file; slots that didn't fit into the chain are skipped.
                for (saved, slot) in zip(preset.slots, result.slots) {
                    guard let window = saved.window, locateSlot(slot.id) != nil else { continue }
                    restorePluginWindow(slot.id, window)
                }
            }
            if effectState.rackWindowsWithChains, !append, restoreRack, let rack = preset.rack {
                self.restoreRack(pair: pair, rack)
            }
        } catch {
            audioState.errorMessage = String(localized: "The chain could not be loaded: \(error.localizedDescription)")
        }
    }

    // MARK: Chain at launch

    /// File name of the saved chain a pair loads at launch, or `nil`
    /// to restore the last state.
    func startupChain(for pair: Int) -> String? {
        effectState.startupChains[String(pair)]
    }

    func setStartupChain(_ fileName: String?, for pair: Int) {
        effectState.startupChains[String(pair)] = fileName
    }

    /// Display name of a pair's launch setting, for menus.
    func startupChainName(for pair: Int) -> String? {
        startupChain(for: pair).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    func applyStartupChains() {
        for pair in 0 ..< pairCount {
            guard let fileName = startupChain(for: pair) else { continue }
            guard let url = chainFile(named: fileName) else {
                audioState.errorMessage = String(localized: "The chain “\(URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent)” for \(pairLabel(pair)) was not found; the last state was kept.")
                continue
            }
            // The replaced effects' windows don't reopen.
            for slot in chain(for: pair) {
                forgetOpenWindow(slot.id)
            }
            // A rack that was open at quit reopens where it was, not where the file says.
            let rackWasOpen = (defaults.stringArray(forKey: Keys.rackOpen) ?? []).contains(Self.rackKey(pair: pair))
            loadChain(url, into: pair, append: false, restoreWindows: true, restoreRack: !rackWasOpen)
        }
    }

    func deleteChain(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        guard Self.confirm(String(localized: "Delete the chain “\(name)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    func revealChainsFolder() {
        try? FileManager.default.createDirectory(at: chainsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(chainsFolder)
    }
}
