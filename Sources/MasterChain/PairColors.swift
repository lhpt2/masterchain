import AppKit
import SwiftUI

/// Colors to mark which output pair an effect belongs to.
enum PairColor: String, CaseIterable, Identifiable {
    case blue, orange, green, pink, purple, teal, yellow, red

    var id: String { rawValue }

    var color: Color {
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

    var label: LocalizedStringKey {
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
    static func standard(for pair: Int) -> PairColor {
        allCases[pair % allCases.count]
    }

    /// "#RRGGBB" of a color (sRGB).
    static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(r, 255)), max(0, min(g, 255)), max(0, min(b, 255)))
    }

    /// The color of "#RRGGBB", or `nil` for anything else.
    static func color(hex: String) -> Color? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB,
                     red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

/// Receives the color panel's changes (it needs an Objective-C target).
final class ColorPanelTarget: NSObject {
    var onChange: ((NSColor) -> Void)?
    @objc func colorChanged(_ sender: NSColorPanel) { onChange?(sender.color) }
}

/// A pair's color dot; a menu to change the color.
struct PairColorDot: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        Menu {
            // Turning color coding on and off right here, so it's easy to find.
            Toggle("Color by output pair", isOn: $model.colorCodePairs)
            Divider()
            Button("Custom color…") {
                model.colorCodePairs = true
                model.chooseCustomPairColor(for: pair)
            }
            ForEach(PairColor.allCases) { choice in
                Button {
                    model.setPairColor(choice, for: pair)
                    model.colorCodePairs = true
                } label: {
                    Label {
                        Text(choice.label)
                    } icon: {
                        Image(systemName: model.pairColorChoice(pair) == choice ? "checkmark.circle.fill" : "circle.fill")
                            .foregroundStyle(choice.color)
                    }
                }
            }
            Divider()
            Button("Reset colors") { model.resetPairColors() }
        } label: {
            // Filled in the pair's color when color coding is on; an empty ring otherwise.
            if model.colorCodePairs {
                Circle()
                    .fill(model.pairColorValue(pair))
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.2)
                    .frame(width: 10, height: 10)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(model.colorCodePairs
              ? Text("Color of the outputs \(model.pairLabel(pair))")
              : Text("Color coding by output pair (off) – click to choose a color"))
    }
}

/// A thin bar in the pair's color, to mark effects (nothing if color coding is off).
struct PairColorBar: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    var width: CGFloat = 3

    var body: some View {
        if let color = model.pairColor(pair) {
            RoundedRectangle(cornerRadius: width / 2)
                .fill(color)
                .frame(width: width)
        }
    }
}

/// Title bar badge of a plugin window: the outputs it belongs to, in their color.
struct PluginPairBadge: View {
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID

    var body: some View {
        if let pair = model.locateSlot(slotID)?.pair {
            HStack(spacing: 4) {
                if let color = model.pairColor(pair) {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Text(model.pairLabel(pair))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .help(Text("Outputs \(model.pairLabel(pair))"))
        }
    }
}

/// Tints a window in an output pair's color: title bar and, optionally, a frame around the content.
@MainActor
enum PairWindowTint {
    /// How strongly a window shows its pair color.
    enum Style {
        /// FX windows: clearly tinted title bar, thin frame – to tell them apart at a glance.
        case strong
        /// Rack of one chain: a hint of color in the title bar, hairline frame.
        case subtle
        /// Effects window: a hint of color in the title bar only.
        case titleBarOnly

        var titleBarTint: CGFloat {
            switch self {
            case .strong: 0.3
            case .subtle, .titleBarOnly: 0.12
            }
        }

        var frameWidth: CGFloat {
            switch self {
            case .strong: 1.5
            case .subtle: 1
            case .titleBarOnly: 0
            }
        }
    }

    static func apply(_ color: Color?, to window: NSWindow, style: Style) {
        guard let contentView = window.contentView else { return }
        contentView.wantsLayer = true
        if let color {
            let tint = NSColor(color)
            // A transparent title bar shows the window's background color: a tint of the pair color.
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor.windowBackgroundColor.blended(withFraction: style.titleBarTint, of: tint) ?? tint
            // Drawn above the window's content (layer borders sit on top of sublayers).
            contentView.layer?.borderWidth = style.frameWidth
            contentView.layer?.borderColor = tint.withAlphaComponent(0.8).cgColor
        } else {
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            contentView.layer?.borderWidth = 0
        }
    }
}
