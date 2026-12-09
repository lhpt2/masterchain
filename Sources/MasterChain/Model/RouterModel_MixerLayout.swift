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

/// The mixer's layout (strip widths, fader height, which plugin views a strip shows) and the
/// windows that show it (overview, mixer, settings, graph …).
extension RouterModel {
    /// Whether a source counts as unassigned: an application or MasterChain device in no mix
    /// (inputs left out: there are always some in none).
    func isUnassigned(_ kind: MixSource.Kind) -> Bool {
        switch kind {
        case .app, .device: !inputMixes.contains { $0.sources.contains { $0.kind.key == kind.key } }
        default: false
        }
    }

    /// The applications playing and MasterChain devices that are in no mix.
    var hasUnassignedSources: Bool {
        appsInNoMix().contains { isUnassigned($0.kind) }
            || MasterChainDevices.usable().contains { isUnassigned(.device(uid: $0.uid, name: $0.name)) }
    }

    /// The matrix tab, with the sources in no mix marked (for 8 seconds).
    func showUnassignedSources() {
        mixerState.mixerTab = .matrix
        mixerState.highlightsUnassigned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.mixerState.highlightsUnassigned = false
        }
    }

    /// A fader's height in a panel of this height at this share (at least 120 points).
    static func mixerFaderHeight(panel: CGFloat, share: Double) -> CGFloat {
        let share = min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
        // Low panels (the overview's mixer) get short faders rather than strips cut at the bottom.
        return max(40, panel * CGFloat(share) - faderControlsHeight)
    }

    /// The share that gives a fader this height in a panel of this height.
    static func mixerFaderShare(height: CGFloat, panel: CGFloat) -> Double {
        guard panel > 0 else { return defaultMixerFaderShare }
        let share = Double((height + faderControlsHeight) / panel)
        return min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
    }

    /// A strip's width: the one it was given, or `default`.
    func mixerStripWidth(_ key: String, default width: CGFloat) -> CGFloat {
        mixerState.mixerStripWidths[key].map { CGFloat($0) } ?? width
    }

    /// A strip's width (nil: its usual one).
    func setMixerStripWidth(_ width: Double?, for key: String) {
        mixerState.mixerStripWidths[key] = width
    }

    func resetMixerStripWidths() {
        mixerState.mixerStripWidths = [:]
    }

    /// Every plugin view in the mixer shown again.
    func resetMixerViews() {
        mixerState.mixerHiddenViews = []
    }

    /// Whether a mix is folded in the mixer (only its own strip shows).
    func isCollapsed(mix: UUID) -> Bool {
        mixerState.mixerCollapsedMixes.contains(mix.uuidString)
    }

    func setCollapsed(_ collapsed: Bool, mix: UUID) {
        if collapsed {
            mixerState.mixerCollapsedMixes.insert(mix.uuidString)
        } else {
            mixerState.mixerCollapsedMixes.remove(mix.uuidString)
        }
    }

    /// Every mix folded or unfolded.
    func setAllMixesCollapsed(_ collapsed: Bool) {
        mixerState.mixerCollapsedMixes = collapsed ? Set(inputMixes.map(\.id.uuidString)) : []
    }

    /// Whether an effect's small view is shown in a mixer strip (it is unless hidden there).
    func showsMixerView(_ slotID: UUID, in strip: UUID) -> Bool {
        !mixerState.mixerHiddenViews.contains("\(strip.uuidString)/\(slotID.uuidString)")
    }

    func setShowsMixerView(_ shown: Bool, _ slotID: UUID, in strip: UUID) {
        let key = "\(strip.uuidString)/\(slotID.uuidString)"
        if shown {
            mixerState.mixerHiddenViews.remove(key)
        } else {
            mixerState.mixerHiddenViews.insert(key)
        }
    }

    /// Whether an effect has a small view for the mixer: the EQ's curve, a JSFX plugin's
    /// graphics, an Audio Unit's interface (not with "Reduce graphics load").
    func hasMixerView(_ slot: EffectSlot) -> Bool {
        switch slot.kind {
        case let .eq(profileID): eqProfile(profileID) != nil
        case .jsfx:
            #if JSFX_GRAPHICS
                jsfxInfo(slot.id)?.hasGraphics == true
            #else
                false
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
                audioUnit(slot.id) != nil && !viewState.reduceGraphics
            #else
                false
            #endif
        case .clap:
            clapHasWindow(slot.id) && !viewState.reduceGraphics
        }
    }

    /// Columns of plugins with their graphics on top, the mixer below.
    func showOverview() {
        overviewWindow.show(model: self)
    }

    /// The overview as an overlay over everything (like Spotlight), or hidden again.
    func toggleOverviewOverlay() {
        overviewWindow.toggleOverlay(model: self)
    }

    func updateOverviewHotKey() {
        overviewHotKey?.unregister()
        overviewHotKey = nil
        guard overviewHotKeyEnabled else { return }
        overviewHotKey = GlobalHotKey(keyCode: overviewShortcut.keyCode, modifiers: overviewShortcut.carbonModifiers) { [weak self] in
            self?.toggleOverviewOverlay()
        }
    }

    func showRules() {
        showMixer(.rules)
    }

    /// The mixer window, showing `tab` (else what it showed last).
    /// The mixer window, showing `tab` (each view's button opens its own).
    func showMixer(_ tab: MixerTab = .mixer) {
        mixerState.mixerTab = tab
        mixerState.mixerFitRequest += 1
        mixerWindow.show(model: self)
    }

    /// All settings in one window, by category.
    func showSettings() {
        settingsWindow.show(model: self)
    }

    /// The routing as a matrix (as in REAPER): sources down, output channels across.
    func showRoutingMatrix() {
        showMixer(.matrix)
    }

    /// The audio flow as a graph: sources → mixes → outputs, to reroute by dragging.
    func showGraph() {
        showMixer(.graph)
    }
}
