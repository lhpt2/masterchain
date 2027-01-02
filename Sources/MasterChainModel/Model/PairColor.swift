import AppKit
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// Colors to mark which output pair an effect belongs to.
package enum PairColor: String, CaseIterable, Identifiable {
    case blue, orange, green, pink, purple, teal, yellow, red

    package var id: String {
        rawValue
    }

    /// The colors for color vision deficiencies (`RouterState.colorsForColorBlindness`).
    nonisolated(unsafe) package static var colorBlind = false

    package var color: Color {
        if Self.colorBlind {
            return safe
        }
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

    /// Okabe & Ito's colors (told apart with red–green and blue–yellow deficiencies), one for
    /// each standard color; purple, which has none of its own there, grey.
    package var safe: Color {
        let rgb: (Double, Double, Double) = switch self {
        case .blue: (0, 0x72, 0xB2)
        case .orange: (0xE6, 0x9F, 0)
        case .green: (0, 0x9E, 0x73)
        case .pink: (0xCC, 0x79, 0xA7)
        case .purple: (0x99, 0x99, 0x99)
        case .teal: (0x56, 0xB4, 0xE9)
        case .yellow: (0xF0, 0xE4, 0x42)
        case .red: (0xD5, 0x5E, 0)
        }
        return Color(.sRGB, red: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255)
    }

    /// Of the colors for color vision deficiencies, the one nearest a hue (0…1): what an
    /// automatic distinct color becomes.
    package static func safe(nearHue hue: Double) -> Color {
        let hues: [(PairColor, Double)] = [(.red, 0.06), (.orange, 0.11), (.yellow, 0.15), (.green, 0.45),
                                           (.teal, 0.56), (.blue, 0.61), (.purple, 0.75), (.pink, 0.89)]
        let distance = { (a: Double) in min(abs(a - hue), 1 - abs(a - hue)) }
        return (hues.min { distance($0.1) < distance($1.1) }?.0 ?? .blue).safe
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
        PairColor(rawValue: PairColoring.standard(for: pair)) ?? .blue
    }

    /// "#RRGGBB" of a color (sRGB).
    package static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return PairColoring.hex(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
    }

    /// The color of "#RRGGBB", or `nil` for anything else.
    package static func color(hex: String) -> Color? {
        PairColoring.rgb(hex: hex).map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) }
    }
}
