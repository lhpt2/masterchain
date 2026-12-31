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

/// Plugin windows that stay open across launches (and come back with a chain or scene).
extension RouterModel {
    // MARK: Open FX windows across launches

    /// Remembers an open plugin window (position, size, placement, gain staging), so it reopens
    /// at the next launch.
    package func rememberOpenWindow(_ slotID: UUID) {
        guard let state = viewState.jsfxGraphicsWindows[slotID]?.windowState else { return }
        viewState.openWindowStates[slotID] = state
        saveOpenWindowStates()
    }

    package func forgetOpenWindow(_ slotID: UUID) {
        guard viewState.openWindowStates.removeValue(forKey: slotID) != nil else { return }
        saveOpenWindowStates()
    }

    package func saveOpenWindowStates() {
        let raw = Dictionary(uniqueKeysWithValues: viewState.openWindowStates.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Keys.openPluginWindows)
        }
    }

    package static func loadOpenWindowStates(_ defaults: UserDefaults) -> [UUID: ChainPreset.WindowState] {
        guard let data = defaults.data(forKey: Keys.openPluginWindows),
              let raw = try? JSONDecoder().decode([String: ChainPreset.WindowState].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    /// Reopens the plugin windows that were open when the app quit (for the selected device's chains).
    package func reopenPluginWindows() {
        for (slotID, state) in viewState.openWindowStates {
            guard let found = locateSlot(slotID) else { continue }
            if canOpenWindow(slotID) {
                restorePluginWindow(slotID, state)
            } else if found.slot.audioUnit != nil {
                // Audio Units load in the background: their window opens once the unit runs.
                effectState.pendingAUWindows[slotID] = state
            }
        }
    }

    /// Opens the waiting Audio Unit windows whose units run now (after new chains are built).
    package func openPendingAUWindows() {
        #if AUDIO_UNITS
            guard !effectState.pendingAUWindows.isEmpty else { return }
            for (slotID, state) in effectState.pendingAUWindows {
                if locateSlot(slotID) == nil || effectState.failedAUs[slotID] != nil {
                    effectState.pendingAUWindows[slotID] = nil
                } else if isRunningAudioUnit(slotID) {
                    effectState.pendingAUWindows[slotID] = nil
                    restorePluginWindow(slotID, state)
                }
            }
        #endif
    }

    /// Opens a plugin's window at a saved position, with its saved placement and gain staging.
    package func restorePluginWindow(_ slotID: UUID, _ state: ChainPreset.WindowState) {
        if let placement = RackPlacement(rawValue: state.placement) {
            pluginWindowPlacements[slotID] = placement
        }
        if state.showsGainStaging {
            viewState.pluginWindowGainStaging.insert(slotID)
        } else {
            viewState.pluginWindowGainStaging.remove(slotID)
        }
        openJSFXGraphics(slotID)
        viewState.jsfxGraphicsWindows[slotID]?.restoreFrame(NSRect(x: state.x, y: state.y, width: state.width, height: state.height))
    }
}
