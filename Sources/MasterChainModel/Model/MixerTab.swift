import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// What the mixer window shows: the mixer, or the same routing as a matrix or a graph, or the
/// rules for applications – one window for all of them.
package enum MixerTab: String, CaseIterable, Identifiable {
    case mixer, matrix, effects, graph, rules
    /// The audio settings (interface, combined interfaces, channels), as in the settings window.
    case audio

    package var id: String {
        rawValue
    }

    package var title: LocalizedStringKey {
        switch self {
        case .mixer: "Mixer"
        case .matrix: "Matrix"
        case .effects: "Effects"
        case .graph: "Graph"
        case .rules: "Rules"
        case .audio: "Audio"
        }
    }

    /// The window's title on the tab.
    package var windowTitle: String {
        switch self {
        case .mixer: String(localized: "Mixer")
        case .matrix: String(localized: "Matrix")
        case .effects: String(localized: "Effects")
        case .graph: String(localized: "Graph")
        case .rules: String(localized: "Rules")
        case .audio: String(localized: "Audio")
        }
    }

    /// The window's content never smaller than this on the tab (tab bar included): smaller, its
    /// content would stick out at both sides.
    package var minimumContentSize: CGSize {
        switch self {
        case .mixer: CGSize(width: 560, height: 500)
        case .matrix: CGSize(width: 470, height: 360)
        case .effects: CGSize(width: 760, height: 460)
        case .graph: CGSize(width: 480, height: 360)
        case .rules: CGSize(width: 680, height: 330)
        case .audio: CGSize(width: 560, height: 420)
        }
    }

    package var symbol: String {
        switch self {
        case .mixer: "slider.vertical.3"
        case .matrix: "square.grid.3x3"
        case .effects: "slider.horizontal.3"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .rules: "list.bullet.rectangle"
        case .audio: "hifispeaker"
        }
    }
}
