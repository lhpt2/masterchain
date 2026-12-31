import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// MasterChain's settings as a scene file: exported, imported, applied.
extension RouterModel {
    // MARK: Settings as a scene

    /// Takes the settings from a scene file: all its settings (`allSettings`), display settings
    /// and colors – nothing of its routing, volumes, chains or mixes.
    /// What a scene keeps of the display: the window looks and the menu's effects view.
    package func sceneDisplay() -> MasterChainScene.Display {
        var display = MasterChainScene.Display(glassWindows: viewState.glassWindows, minimalTitleBars: minimalTitleBars,
                                               reduceGraphics: viewState.reduceGraphics,
                                               showGainStaging: effectState.showGainStaging, menuEffectsMode: viewState.menuEffectsMode.rawValue)
        display.menuSelectedEffects = viewState.menuSelectedSlots
        display.menuHiddenOutputs = defaults.string(forKey: Keys.menuHiddenEffectPairs) ?? ""
        display.menuEffectsModes = viewState.menuEffectsModes
        return display
    }

    /// A scene's display settings (scenes and settings scenes alike).
    package func applyDisplay(_ display: MasterChainScene.Display) {
        viewState.glassWindows = display.glassWindows
        minimalTitleBars = display.minimalTitleBars
        viewState.reduceGraphics = display.reduceGraphics
        effectState.showGainStaging = display.showGainStaging
        if let mode = MenuEffectsMode(rawValue: display.menuEffectsMode) {
            viewState.menuEffectsMode = mode
        }
        if let selected = display.menuSelectedEffects {
            viewState.menuSelectedSlots = selected
        }
        viewState.menuEffectsModes = display.menuEffectsModes ?? [:]
        if let hidden = display.menuHiddenOutputs {
            defaults.set(hidden, forKey: Keys.menuHiddenEffectPairs)
        }
    }

    package func applySettings(from scene: MasterChainScene) {
        if let display = scene.display {
            applyDisplay(display)
        }
        audioState.colorCodePairs = scene.colorCoding
        audioState.pairColors = scene.pairColors
        if let settings = scene.allSettings {
            SettingsFile.apply(sceneSettings: settings)
        }
    }

    /// Saves MasterChain's settings as a settings scene (in the scenes folder, or where you
    /// choose): only the settings, display settings and colors – no routing, volumes, chains or
    /// mixes. Loading it (Scene menu, or "Import settings") changes only the settings.
    package func exportSettings() {
        sceneLibrary.ensureFolder()
        guard let url = Dialogs.saveFile(
            title: String(localized: "Export settings"),
            message: String(localized: "Only MasterChain's settings go into this scene file – no routing, volumes, chains or mixes."),
            name: MasterChainScene.fileName(for: String(localized: "MasterChain settings")), folder: scenesFolder,
        ) else { return }
        var scene = MasterChainScene(name: url.deletingPathExtension().lastPathComponent, deviceName: "",
                                     routes: [], volumes: [], chains: [], chainBypassed: [], autoGain: [],
                                     colorCoding: audioState.colorCodePairs, pairColors: audioState.pairColors,
                                     display: sceneDisplay())
        scene.allSettings = SettingsFile.sceneSettings()
        scene.channelNames = ChannelNaming.exported
        scene.settingsOnly = true
        do {
            try scene.readableFileData(updating: try? String(contentsOf: url, encoding: .utf8)).write(to: url, options: .atomic)
        } catch {
            audioState.errorMessage = error.localizedDescription
        }
    }

    /// Takes only the settings from a scene file (a settings scene, or any scene: its display
    /// settings and colors); the routing, volumes, chains and mixes stay as they are.
    package func importSettings() {
        guard let url = Dialogs.openFile(
            title: String(localized: "Import settings"),
            message: String(localized: "Only the settings are taken from the scene file – your routing, volumes, chains and mixes stay as they are."),
            types: [MasterChainScene.fileExtension], folder: scenesFolder,
        ) else { return }
        do {
            try applySettings(from: MasterChainScene.readable(Data(contentsOf: url)))
        } catch {
            audioState.errorMessage = String(localized: "The settings could not be imported: \(error.localizedDescription)")
        }
    }
}
