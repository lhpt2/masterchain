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

/// The mixer's layout (strip widths, fader height, which plugin views a strip shows) and the
/// windows that show it (overview, mixer, settings, graph …).
extension RouterModel {
    /// Whether a source counts as unassigned: an application or MasterChain device in no mix
    /// (inputs left out: there are always some in none).
    package func isUnassigned(_ kind: MixSource.Kind) -> Bool {
        switch kind {
        case .app, .device: !inputMixes.contains { $0.sources.contains { $0.kind.key == kind.key } }
        default: false
        }
    }

    /// The applications playing and MasterChain devices that are in no mix.
    package var hasUnassignedSources: Bool {
        appsInNoMix().contains { isUnassigned($0.kind) }
            || MasterChainDevices.usable().contains { isUnassigned(.device(uid: $0.uid, name: $0.name)) }
    }

    /// The matrix tab, with the sources in no mix marked (for 8 seconds).
    package func showUnassignedSources() {
        mixerState.mixerTab = .matrix
        mixerState.highlightsUnassigned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.mixerState.highlightsUnassigned = false
        }
    }

    /// A fader's height in a panel of this height at this share (at least 120 points).
    package static func mixerFaderHeight(panel: CGFloat, share: Double) -> CGFloat {
        let share = min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
        // Low panels (the overview's mixer) get short faders rather than strips cut at the bottom.
        return max(40, panel * CGFloat(share) - faderControlsHeight)
    }

    /// The share that gives a fader this height in a panel of this height.
    package static func mixerFaderShare(height: CGFloat, panel: CGFloat) -> Double {
        guard panel > 0 else { return defaultMixerFaderShare }
        let share = Double((height + faderControlsHeight) / panel)
        return min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
    }

    /// A strip's width: the one it was given, or `default`.
    package func mixerStripWidth(_ key: String, default width: CGFloat) -> CGFloat {
        // A width saved before the minimum grew is raised to it.
        mixerState.mixerStripWidths[key].map { max(CGFloat($0), Self.stripWidthRange.lowerBound) } ?? width
    }

    /// A strip's width (nil: its usual one).
    package func setMixerStripWidth(_ width: Double?, for key: String) {
        mixerState.mixerStripWidths[key] = width
    }

    package func resetMixerStripWidths() {
        mixerState.mixerStripWidths = [:]
    }

    /// The height of a JSFX plugin's embedded view in the strips: the one it was given, else the
    /// height its `@gfx` line asks for (within `mixerJSFXHeightRange`), else
    /// `defaultMixerJSFXHeight` – what a double-click on its handle goes back to.
    package func mixerJSFXHeight(_ slotID: UUID) -> CGFloat {
        let range = mixerJSFXHeightRange(slotID)
        return mixerState.mixerJSFXHeights[slotID.uuidString].map { min(max(CGFloat($0), range.lowerBound), range.upperBound) }
            ?? jsfxRequestedHeight(slotID)
    }

    /// The size a JSFX plugin asks for in its `@gfx` line (0: none named).
    private func jsfxRequestedSize(_ slotID: UUID) -> (width: Int, height: Int) {
        // (The minimal edition has no plugin graphics.)
        #if JSFX && !MINIMAL
            if let node = effectState.effectNodes[slotID] as? JSFXNode {
                return node.preferredGraphicsSize
            }
        #endif
        return (0, 0)
    }

    /// Whether a JSFX plugin is drawn as a mixer strip: its `@gfx` line asks for a size higher
    /// than wide (like REAPER's mixer panel) – it is shown at that width and height. Any other
    /// (a wide size, or none) is shown like in REAPER's track panel: the strip's width, flat.
    package func jsfxNamesSize(_ slotID: UUID) -> Bool {
        let size = jsfxRequestedSize(slotID)
        return size.width > 0 && size.height > size.width
    }

    /// How high a JSFX plugin's embedded view can be: `mixerJSFXHeightRange`, or – for a plugin
    /// that names no size – `mixerJSFXFlatHeightRange`.
    package func mixerJSFXHeightRange(_ slotID: UUID) -> ClosedRange<CGFloat> {
        jsfxNamesSize(slotID) || scalesJSFXFreely(slotID) ? Self.mixerJSFXHeightRange : Self.mixerJSFXFlatHeightRange
    }

    /// The height a JSFX plugin asks for in its `@gfx` line, kept within its range
    /// (`defaultMixerJSFXHeight` if it names none).
    package func jsfxRequestedHeight(_ slotID: UUID) -> CGFloat {
        let height = jsfxRequestedSize(slotID).height
        guard jsfxNamesSize(slotID) else { return Self.defaultMixerJSFXHeight }
        let range = mixerJSFXHeightRange(slotID)
        return min(max(CGFloat(height), range.lowerBound), range.upperBound)
    }

    /// "Free scaling" of a JSFX plugin's embedded view in the strips (off by default): without
    /// the plugin's own width (a plugin drawn as a mixer strip takes the strip's width) or the
    /// flat one's height limit (as high as any other).
    package func scalesJSFXFreely(_ slotID: UUID) -> Bool {
        mixerState.mixerJSFXFreeScaling.contains(slotID.uuidString)
    }

    package func setScalesJSFXFreely(_ on: Bool, for slotID: UUID) {
        if on {
            mixerState.mixerJSFXFreeScaling.insert(slotID.uuidString)
        } else {
            mixerState.mixerJSFXFreeScaling.remove(slotID.uuidString)
        }
    }

    /// The width of a JSFX plugin's embedded view: the width in its `@gfx` line; nil – the
    /// strip's width – when it fills the strip or names no width (then it is shown like in
    /// REAPER's track panel: wide and `defaultMixerJSFXHeight` high).
    package func jsfxEmbeddedWidth(_ slotID: UUID) -> CGFloat? {
        guard !scalesJSFXFreely(slotID), jsfxNamesSize(slotID) else { return nil }
        return CGFloat(jsfxRequestedSize(slotID).width)
    }

    /// A JSFX plugin's embedded view height (nil: the one it asks for), kept within its range.
    package func setMixerJSFXHeight(_ height: Double?, for slotID: UUID) {
        let range = mixerJSFXHeightRange(slotID)
        mixerState.mixerJSFXHeights[slotID.uuidString] = height.map {
            min(max($0, Double(range.lowerBound)), Double(range.upperBound))
        }
    }

    /// Every plugin view in the mixer closed again (the default).
    package func resetMixerViews() {
        mixerState.mixerShownViews = []
    }

    /// A stable strip ID for an output pair's plugin views.
    package nonisolated static func outputStripID(_ pair: Int) -> UUID {
        OutputStripID.id(pair)
    }

    /// The output pair a strip ID stands for (an output in a mute group or fader link), nil for
    /// a mix.
    package static func outputPair(ofStrip id: UUID) -> Int? {
        OutputStripID.pair(of: id)
    }

    /// Every mixer strip with its effects: the outputs', the mixes' own and their sources'.
    package func mixerStripEffects() -> [(UUID, [EffectSlot])] {
        var strips = chainPairs.map { (Self.outputStripID($0), chain(for: $0)) }
        for mix in inputMixes {
            strips.append((mix.id, sourceChainEntry(Self.mixChainKey(mix.id)).effects))
            for source in mix.sources {
                strips.append((source.id, sourceChainEntry(source.chainKey).effects))
            }
        }
        return strips
    }

    /// Every plugin view in every mixer strip opened or closed.
    package func setAllMixerViews(_ shown: Bool) {
        guard shown else {
            mixerState.mixerShownViews = []
            return
        }
        var keys = Set<String>()
        func add(_ strip: UUID, _ effects: [EffectSlot]) {
            for slot in effects where hasMixerView(slot) {
                keys.insert("\(strip.uuidString)/\(slot.id.uuidString)")
            }
        }
        for (strip, effects) in mixerStripEffects() {
            add(strip, effects)
        }
        mixerState.mixerShownViews = keys
    }

    /// Whether a mix is folded in the mixer (only its own strip shows).
    package func isCollapsed(mix: UUID) -> Bool {
        mixerState.mixerCollapsedMixes.contains(mix.uuidString)
    }

    package func setCollapsed(_ collapsed: Bool, mix: UUID) {
        if collapsed {
            mixerState.mixerCollapsedMixes.insert(mix.uuidString)
        } else {
            mixerState.mixerCollapsedMixes.remove(mix.uuidString)
        }
    }

    /// Every mix folded or unfolded.
    package func setAllMixesCollapsed(_ collapsed: Bool) {
        mixerState.mixerCollapsedMixes = collapsed ? Set(inputMixes.map(\.id.uuidString)) : []
    }

    /// Whether an effect's small view is shown in a mixer strip (only once opened there).
    package func showsMixerView(_ slotID: UUID, in strip: UUID) -> Bool {
        mixerState.mixerShownViews.contains("\(strip.uuidString)/\(slotID.uuidString)")
    }

    package func setShowsMixerView(_ shown: Bool, _ slotID: UUID, in strip: UUID) {
        let key = "\(strip.uuidString)/\(slotID.uuidString)"
        if shown {
            mixerState.mixerShownViews.insert(key)
        } else {
            mixerState.mixerShownViews.remove(key)
        }
    }

    /// Whether an effect has a small view for the mixer: the EQ's curve, a JSFX plugin's
    /// graphics, an Audio Unit's interface (not with "Reduce graphics load").
    package func hasMixerView(_ slot: EffectSlot) -> Bool {
        switch slot.kind {
        case let .eq(profileID): eqProfile(profileID) != nil
        case .jsfx:
            #if JSFX && !MINIMAL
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
    package func showOverview() {
        ui?.showOverview()
    }

    /// The overview as an overlay over everything (like Spotlight), or hidden again.
    package func toggleOverviewOverlay() {
        ui?.toggleOverviewOverlay()
    }

    package func updateOverviewHotKey() {
        overviewHotKey?.unregister()
        overviewHotKey = nil
        guard overviewHotKeyEnabled else { return }
        overviewHotKey = GlobalHotKey(keyCode: overviewShortcut.keyCode, modifiers: overviewShortcut.carbonModifiers) { [weak self] in
            self?.toggleOverviewOverlay()
        }
    }

    package func showRules() {
        showMixer(.rules)
    }

    /// The mixer window, showing `tab` (else what it showed last).
    /// The mixer window, showing `tab` (each view's button opens its own).
    package func showMixer(_ tab: MixerTab = .mixer) {
        mixerState.mixerTab = tab
        mixerState.mixerFitRequest += 1
        ui?.showMixer()
    }

    /// All settings in one window, by category.
    package func showSettings() {
        ui?.showSettings()
    }

    /// The routing as a matrix (as in REAPER): sources down, output channels across.
    package func showRoutingMatrix() {
        showMixer(.matrix)
    }

    /// The audio flow as a graph: sources → mixes → outputs, to reroute by dragging.
    package func showGraph() {
        showMixer(.graph)
    }
}
