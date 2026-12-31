import Foundation

/// The colors of output pairs and mixes, worked out without AppKit or SwiftUI: what an entity's
/// saved choice ("blue", "#RRGGBB" or none) and its place among all colored entities give. The
/// model turns a `Shade` into a `Color`.
public enum PairColoring {
    /// The preset colors, in the order entities get them when none was chosen. (The app's
    /// `PairColor` has the same cases, in the same order.)
    public static let presets = ["blue", "orange", "green", "pink", "purple", "teal", "yellow", "red"]

    /// A color as the app draws it.
    public enum Shade: Equatable, Sendable {
        /// One of `presets`.
        case preset(String)
        /// sRGB, each 0…1 (a color chosen in the color panel).
        case rgb(red: Double, green: Double, blue: Double)
        /// Hue, saturation, brightness, each 0…1 (an automatic distinct color).
        case hsb(hue: Double, saturation: Double, brightness: Double)
    }

    /// The preset an entity gets when none was chosen: the presets in turn.
    public static func standard(for index: Int) -> String {
        presets[((index % presets.count) + presets.count) % presets.count]
    }

    /// An entity's color when none was chosen: the presets in turn, or (`distinct`) evenly
    /// spread hues – a second, darker round after twelve, so neighbours differ too.
    /// - Parameters:
    ///   - index: the entity's place among all colored entities.
    ///   - count: how many there are.
    public static func automatic(index: Int, count: Int, distinct: Bool) -> Shade {
        guard distinct else { return .preset(standard(for: index)) }
        let count = max(count, 1)
        // Every other one half a step further on, so that neighbours aren't next to each other on
        // the color wheel.
        let ordered = index % 2 == 0 ? index / 2 : (count + 1) / 2 + index / 2
        let dark = count > 12 && index % 3 == 2
        return .hsb(hue: Double(ordered) / Double(count), saturation: dark ? 0.85 : 0.7, brightness: dark ? 0.65 : 0.9)
    }

    /// The entity's color: the saved custom or preset color, else the automatic one.
    public static func shade(saved: String?, index: Int, count: Int, distinct: Bool) -> Shade {
        if let saved {
            if let rgb = rgb(hex: saved) {
                return .rgb(red: rgb.red, green: rgb.green, blue: rgb.blue)
            }
            if presets.contains(saved) {
                return .preset(saved)
            }
        }
        return automatic(index: index, count: count, distinct: distinct)
    }

    /// The preset the entity shows (to tick in a menu), or `nil` if it has a custom color or an
    /// automatic distinct one.
    public static func presetChoice(saved: String?, index: Int, distinct: Bool) -> String? {
        guard let saved else { return distinct ? nil : standard(for: index) }
        return presets.contains(saved) ? saved : nil
    }

    /// "#RRGGBB" of sRGB components (0…1, clamped).
    public static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ value: Double) -> Int {
            max(0, min(Int((value * 255).rounded()), 255))
        }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    /// The sRGB components (0…1) of "#RRGGBB", or `nil` for anything else.
    public static func rgb(hex: String) -> (red: Double, green: Double, blue: Double)? {
        guard hex.hasPrefix("#"), hex.count == 7, hex.dropFirst().allSatisfy(\.isHexDigit),
              let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}
