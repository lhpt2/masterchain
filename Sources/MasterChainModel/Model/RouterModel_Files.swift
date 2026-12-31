import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Saved chains (REAPER FX chains): where they are, saving, loading, the chains pairs start with.
extension RouterModel {
    // MARK: Saved chains (like REAPER's FX chains)

    /// MasterChain's own chains folder, named as REAPER's:
    /// ~/Library/Application Support/MasterChain/FXChains
    package var ownChainsFolder: URL {
        FolderOrder.chains.ownFolder
    }

    /// REAPER's FX chains folder, if REAPER is installed.
    package var reaperChainsFolder: URL? {
        FolderOrder.chains.reaperFolder
    }

    /// Where chains are saved: the first usable folder of the order set in Settings (REAPER's
    /// FX chains folder first unless changed).
    package var chainsFolder: URL {
        _ = effectState.chainFolderOrder
        return FolderOrder.chains.saveFolder
    }

    /// The saved chains: where they are saved, and the other folders read too, in order.
    package var chainLibrary: ChainLibrary {
        _ = effectState.chainFolderOrder
        let folders = FolderOrder.chains.folders
        return ChainLibrary(folder: folders.first ?? ownChainsFolder, otherFolders: Array(folders.dropFirst()))
    }

    // MARK: Folder order (Settings)

    package func folderOrder(_ presets: Bool) -> [String] {
        presets ? effectState.presetFolderOrder : effectState.chainFolderOrder
    }

    private func setFolderOrder(_ presets: Bool, _ entries: [String]) {
        if presets {
            effectState.presetFolderOrder = FolderOrder.normalized(entries)
        } else {
            effectState.chainFolderOrder = FolderOrder.normalized(entries)
        }
        viewState.fileRevision += 1
    }

    /// Lets the user add folders chains or presets are read from (and saved in, when first).
    package func addFolder(presets: Bool) {
        let title = presets ? String(localized: "Add a presets folder") : String(localized: "Add a chains folder")
        let order = folderOrder(presets)
        let new = Dialogs.chooseFolders(title: title).map(\.path).filter { !order.contains($0) }
        if !new.isEmpty { setFolderOrder(presets, order + new) }
    }

    package func removeFolder(_ entry: String, presets: Bool) {
        guard !FolderOrder.defaultEntries.contains(entry) else { return }
        setFolderOrder(presets, folderOrder(presets).filter { $0 != entry })
    }

    package func moveFolder(_ entry: String, by offset: Int, presets: Bool) {
        var list = folderOrder(presets)
        guard let index = list.firstIndex(of: entry), list.indices.contains(index + offset) else { return }
        list.swapAt(index, index + offset)
        setFolderOrder(presets, list)
    }

    /// Asks for a chain file anywhere on the disk and loads it into a pair (replacing its chain
    /// or appending to it).
    package func loadChainFromFile(into pair: Int, append: Bool) {
        guard let url = Dialogs.openFile(title: append ? String(localized: "Append a chain from a file") : String(localized: "Load a chain from a file"),
                                         types: [Reaper.chainExtension], folder: chainsFolder) else { return }
        loadChain(url, into: pair, append: append)
    }

    /// Saved chains (REAPER FX chains) in both folders, alphabetically; a name once (the folder
    /// chains are saved in wins).
    package func savedChains() -> [(name: String, url: URL)] {
        _ = viewState.fileRevision
        return chainLibrary.chains { FolderOrder.chains.title(of: $0) }
    }

    /// A saved chain by its file name (as launch settings and rules name it), in either folder.
    package func chainFile(named fileName: String) -> URL? {
        _ = viewState.fileRevision
        return chainLibrary.chain(fileName: fileName)
    }

    /// Reads a chain file (a REAPER FX chain), with how many effects were left out.
    package func readChainFile(_ url: URL) throws -> (preset: ChainPreset, skipped: Int) {
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        guard let imported = Reaper.chain(fromRfx: String(decoding: data, as: UTF8.self), name: name) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (fromReaper(imported.chain), imported.skipped)
    }

    /// Asks for a name and saves the pair's chain as a file.
    package func saveChain(of pair: Int) {
        guard !chain(for: pair).isEmpty else { return }
        captureAudioUnitStates()
        captureJSFXStates()
        guard let name = Self.askForName(title: String(localized: "Save effect chain"),
                                         message: String(localized: "Saves the chain of \(pairLabel(pair)) so you can load it on any pair later."),
                                         defaultName: loadedChains[String(pair)]?.name ?? chainSummary(for: pair)) else { return }
        let url = chainLibrary.url(forName: name)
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
    package func loadChain(_ url: URL, into pair: Int, append: Bool, restoreWindows: Bool? = nil, restoreRack: Bool = true) {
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
    package func startupChain(for pair: Int) -> String? {
        effectState.startupChains[String(pair)]
    }

    package func setStartupChain(_ fileName: String?, for pair: Int) {
        effectState.startupChains[String(pair)] = fileName
    }

    /// Display name of a pair's launch setting, for menus.
    package func startupChainName(for pair: Int) -> String? {
        startupChain(for: pair).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
    }

    package func applyStartupChains() {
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

    package func deleteChain(_ url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        guard Self.confirm(String(localized: "Delete the chain “\(name)”?")) else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    package func revealChainsFolder() {
        NSWorkspace.shared.open(chainLibrary.ensureFolder())
    }
}
