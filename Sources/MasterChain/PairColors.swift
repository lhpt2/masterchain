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
}

/// A pair's color dot; a menu to change the color.
struct PairColorDot: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        if model.colorCodePairs {
            Menu {
                ForEach(PairColor.allCases) { choice in
                    Button {
                        model.setPairColor(choice, for: pair)
                    } label: {
                        Label {
                            Text(choice.label)
                        } icon: {
                            Image(systemName: model.pairColorChoice(pair) == choice ? "checkmark.circle.fill" : "circle.fill")
                                .foregroundStyle(choice.color)
                        }
                    }
                }
            } label: {
                Circle()
                    .fill(model.pairColorChoice(pair).color)
                    .frame(width: 10, height: 10)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Color of the outputs \(model.pairLabel(pair))"))
        }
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

/// Tints a window in an output pair's color: title bar and a frame around the content.
@MainActor
enum PairWindowTint {
    static func apply(_ color: Color?, to window: NSWindow) {
        guard let contentView = window.contentView else { return }
        contentView.wantsLayer = true
        if let color {
            let tint = NSColor(color)
            // A transparent title bar shows the window's background color: a light tint of the pair color.
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor.windowBackgroundColor.blended(withFraction: 0.35, of: tint) ?? tint
            // Drawn above the window's content (layer borders sit on top of sublayers).
            contentView.layer?.borderWidth = 3
            contentView.layer?.borderColor = tint.cgColor
        } else {
            window.titlebarAppearsTransparent = false
            window.backgroundColor = .windowBackgroundColor
            contentView.layer?.borderWidth = 0
        }
    }
}
