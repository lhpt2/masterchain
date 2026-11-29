import Foundation

/// What a rack shows of an effect with an interface of its own.
enum RackInterfaceMode: String, CaseIterable {
    case interface, controls, both

    var title: String {
        switch self {
        case .interface: return String(localized: "Interface")
        case .controls: return String(localized: "Controls")
        case .both: return String(localized: "Interface and controls")
        }
    }

    var showsInterface: Bool { self != .controls }
}

/// How a plugin's interface is scaled to its place.
enum AUScaling: String, CaseIterable, Identifiable {
    /// The standard way; a plugin in a process of its own at its own size.
    case automatic
    /// AppKit scales the view (drawing and mouse) – works for most plugins.
    case standard
    /// The picture is scaled, the mouse handed on in the plugin's own coordinates – for plugins
    /// that draw at their own size whatever AppKit says (JUCE's, e.g. Luftikus).
    case layer
    /// Not scaled: its own size, cut at the edges.
    case ownSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .standard: return String(localized: "Standard")
        case .layer: return String(localized: "As a picture (JUCE plugins)")
        case .ownSize: return String(localized: "Own size (not scaled)")
        }
    }
}
