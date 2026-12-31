import Foundation

/// What a rack shows of an effect with an interface of its own.
package enum RackInterfaceMode: String, CaseIterable {
    case interface, controls, both

    package var title: String {
        switch self {
        case .interface: String(localized: "Interface")
        case .controls: String(localized: "Controls")
        case .both: String(localized: "Interface and controls")
        }
    }

    package var showsInterface: Bool {
        self != .controls
    }
}

/// How a plugin's interface is scaled to its place.
package enum AUScaling: String, CaseIterable, Identifiable {
    /// The standard way; a plugin in a process of its own at its own size.
    case automatic
    /// AppKit scales the view (drawing and mouse) – works for most plugins.
    case standard
    /// The picture is scaled, the mouse handed on in the plugin's own coordinates – for plugins
    /// that draw at their own size whatever AppKit says (JUCE's, e.g. Luftikus).
    case layer
    /// Not scaled: its own size, cut at the edges.
    case ownSize

    package var id: String {
        rawValue
    }

    package var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .standard: String(localized: "Standard")
        case .layer: String(localized: "As a picture (JUCE plugins)")
        case .ownSize: String(localized: "Own size (not scaled)")
        }
    }
}
