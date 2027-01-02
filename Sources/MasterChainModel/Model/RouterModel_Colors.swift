import AppKit
import MasterChainCore
import SwiftUI

/// The colors of output pairs and mixes: chosen (a preset or any color) or automatic, and
/// whether color coding shows them.
extension RouterModel {
    /// The color panel's target (one for the app: the panel is shared).
    package static let colorPanelTarget = ColorPanelTarget()

    /// Whose color a chain index stands for: an output pair (its index) or a mix ("mix:<ID>",
    /// the stereo mix included). Mix sources' chains have none of their own.
    package func colorKey(_ pair: Int) -> String {
        if let output = self.pair(ofPostChain: pair) {
            return String(output)
        }
        return (mix(ofChain: pair) ?? mix(ofPostChain: pair)).map { "mix:" + $0.id.uuidString } ?? String(pair)
    }

    /// All routing entities with a color, in order (pairs, mixes, the stereo mix): by chain index.
    package var colorEntities: [Int] {
        Array(0 ..< pairCount) + mixChainIndices
    }

    /// An entity's place among all colored entities, and how many there are.
    private func colorPlace(_ pair: Int) -> (index: Int, count: Int) {
        let entities = colorEntities
        return (entities.firstIndex(of: pair) ?? pair, entities.count)
    }

    /// An entity's color when none was chosen (`PairColoring.automatic`).
    package func automaticColor(_ pair: Int) -> Color {
        let place = colorPlace(pair)
        _ = audioState.colorsForColorBlindness // redrawn when they change
        return PairColoring.automatic(index: place.index, count: place.count, distinct: audioState.distinctColors).color
    }

    /// The preset color of a pair, or `nil` if it has a custom or an automatic distinct one.
    package func pairColorChoice(_ pair: Int) -> PairColor? {
        PairColoring.presetChoice(saved: audioState.pairColors[colorKey(pair)], index: colorPlace(pair).index,
                                  distinct: audioState.distinctColors)
            .flatMap(PairColor.init(rawValue:))
    }

    /// The entity's color (preset, custom or automatic), whether or not color coding is on.
    package func pairColorValue(_ pair: Int) -> Color {
        let place = colorPlace(pair)
        _ = audioState.colorsForColorBlindness // redrawn when they change
        return PairColoring.shade(saved: audioState.pairColors[colorKey(pair)], index: place.index, count: place.count,
                                  distinct: audioState.distinctColors).color
    }

    /// The pair's color, or `nil` if color coding is off.
    package func pairColor(_ pair: Int) -> Color? {
        audioState.colorCodePairs ? pairColorValue(pair) : nil
    }

    package func setPairColor(_ color: PairColor, for pair: Int) {
        audioState.pairColors[colorKey(pair)] = color.rawValue
    }

    /// Any color, e.g. from the color panel (saved as "#RRGGBB").
    package func setCustomPairColor(_ color: NSColor, for pair: Int) {
        audioState.pairColors[colorKey(pair)] = PairColor.hex(color)
    }

    /// Opens the macOS color panel to pick any color for a pair; changes apply live.
    package func chooseCustomPairColor(for pair: Int) {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(pairColorValue(pair))
        Self.colorPanelTarget.onChange = { [weak self] color in self?.setCustomPairColor(color, for: pair) }
        panel.setTarget(Self.colorPanelTarget)
        panel.setAction(#selector(ColorPanelTarget.colorChanged(_:)))
        panel.title = mix(ofChain: pair) != nil ? String(localized: "Color of \(pairLabel(pair))")
            : String(localized: "Color of the outputs \(pairLabel(pair))")
        NSApp.activate()
        panel.orderFront(nil)
    }

    package func resetPairColors() {
        audioState.pairColors = [:]
    }
}

extension PairColoring.Shade {
    /// The color to draw.
    package var color: Color {
        switch self {
        case let .preset(name): (PairColor(rawValue: name) ?? .blue).color
        case let .rgb(red, green, blue): Color(.sRGB, red: red, green: green, blue: blue)
        case let .hsb(hue, saturation, brightness):
            // Automatic distinct colors: the nearest for color vision deficiencies, when those are on.
            PairColor.colorBlind ? PairColor.safe(nearHue: hue) : Color(hue: hue, saturation: saturation, brightness: brightness)
        }
    }
}

/// Receives the color panel's changes (it needs an Objective-C target).
package final class ColorPanelTarget: NSObject {
    package var onChange: ((NSColor) -> Void)?
    @objc package func colorChanged(_ sender: NSColorPanel) {
        onChange?(sender.color)
    }
}
