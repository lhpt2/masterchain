import AppKit
import MasterChainFoundation
import SwiftUI

/// Colors to mark which output pair an effect belongs to.
package enum PairColor: String, CaseIterable, Identifiable {
    case blue, orange, green, pink, purple, teal, yellow, red

    package var id: String {
        rawValue
    }

    package var color: Color {
        switch self {
        case .blue: .blue
        case .orange: .orange
        case .green: .green
        case .pink: .pink
        case .purple: .purple
        case .teal: .teal
        case .yellow: .yellow
        case .red: .red
        }
    }

    package var label: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .orange: "Orange"
        case .green: "Green"
        case .pink: "Pink"
        case .purple: "Purple"
        case .teal: "Teal"
        case .yellow: "Yellow"
        case .red: "Red"
        }
    }

    /// Default color of a pair: a different one for each pair.
    package static func standard(for pair: Int) -> PairColor {
        allCases[pair % allCases.count]
    }

    /// "#RRGGBB" of a color (sRGB).
    package static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(r, 255)), max(0, min(g, 255)), max(0, min(b, 255)))
    }

    /// The color of "#RRGGBB", or `nil` for anything else.
    package static func color(hex: String) -> Color? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB,
                     red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}
