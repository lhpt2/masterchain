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
