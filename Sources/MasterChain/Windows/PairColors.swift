import AppKit
import MasterChainFoundation
import SwiftUI

/// Colors to mark which output pair an effect belongs to.
enum PairColor: String, CaseIterable, Identifiable {
    case blue, orange, green, pink, purple, teal, yellow, red

    var id: String {
        rawValue
    }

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
    @objc func colorChanged(_ sender: NSColorPanel) {
        onChange?(sender.color)
    }
}

/// A pair's color dot; a menu to change the color.
struct PairColorDot: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    @State private var showsPicker = false

    var body: some View {
        // A plain button (not a Menu): macOS menus don't draw shapes in their labels, so a
        // colored circle there would be invisible.
        Button {
            showsPicker.toggle()
        } label: {
            ZStack {
                if model.audioState.colorCodePairs {
                    Circle().fill(model.pairColorValue(pair))
                    Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5)
                } else {
                    Circle().strokeBorder(Color.secondary, lineWidth: 1.2)
                }
            }
            .frame(width: 12, height: 12)
            .padding(3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.audioState.colorCodePairs
            ? (model.mix(ofChain: pair) != nil ? Text("Color of \(model.entityLabel(pair))") : Text("Color of the outputs \(model.entityLabel(pair))"))
            : Text("Color coding by output pair (off) – click to choose a color"))
        .popover(isPresented: $showsPicker, arrowEdge: .bottom) {
            PairColorPicker(pair: pair) { showsPicker = false }
                .environment(model)
        }
    }
}

/// The pair color choices: on/off, eight colors, a custom color, reset.
private struct PairColorPicker: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            (model.mix(ofChain: pair) != nil ? Text("Color of \(model.entityLabel(pair))") : Text("Color of the outputs \(model.entityLabel(pair))"))
                .font(.headline)
            Toggle("Color by output pair", isOn: Bindable(model.audioState).colorCodePairs)
                .toggleStyle(.checkbox)
            Toggle("Distinct colors automatically", isOn: Bindable(model.audioState).distinctColors)
                .toggleStyle(.checkbox)
                .disabled(!model.audioState.colorCodePairs)
                .help("Colors you didn't choose are spread evenly over all output pairs and mixes, so each looks different")
            HStack(spacing: 8) {
                ForEach(PairColor.allCases) { choice in
                    Button {
                        model.setPairColor(choice, for: pair)
                        model.audioState.colorCodePairs = true
                    } label: {
                        ZStack {
                            Circle().fill(choice.color)
                            if model.pairColorChoice(pair) == choice {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(Text(choice.label))
                }
            }
            HStack {
                Button("Custom color…") {
                    model.audioState.colorCodePairs = true
                    model.chooseCustomPairColor(for: pair)
                    onDone()
                }
                Spacer()
                Button("Reset colors") { model.resetPairColors() }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 260)
    }
}

/// A thin bar in the pair's color, to mark effects (nothing if color coding is off).
struct PairColorBar: View {
    @Environment(RouterModel.self) private var model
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
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        if let found = model.locateSlot(slotID) {
            let pair = found.pair
            HStack(spacing: 4) {
                // On/off (bypass), as in the effects window.
                EffectPowerButton(pair: pair, slot: found.slot)
                if let color = model.pairColor(pair) {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Text(model.entityLabel(pair))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .help(Text("Outputs \(model.entityLabel(pair))"))
        }
    }
}

/// Tints a window in an output pair's color: title bar and, optionally, a frame around the content.
@MainActor
enum PairWindowTint {
    /// How strongly a window shows its pair color.
    enum Style {
        /// Plugin windows: tinted title bar, thin frame – to tell them apart at a glance.
        case strong
        /// EQ windows: a light tint in the title bar, hairline frame.
        case subtle
        /// Effects window: the faintest tint in the title bar, no frame.
        case titleBarOnly

        var titleBarTint: CGFloat {
            switch self {
            case .strong: 0.15
            case .subtle: 0.08
            case .titleBarOnly: 0.05
            }
        }

        var frameWidth: CGFloat {
            switch self {
            case .strong: 1
            case .subtle: 1
            case .titleBarOnly: 0
            }
        }
    }

    /// UserDefaults key of "Minimal title bars": FX, EQ and rack windows hide their title and
    /// show a see-through title bar (controls and dragging stay), to look more like widgets.
    static let minimalTitleBarsKey = "minimalTitleBars"

    /// `widget`: a window that follows "Minimal title bars" (not the effects window).
    /// `minimal`: this window's own choice (a plugin's), instead of the setting for all.
    static func apply(_ color: Color?, to window: NSWindow, style: Style, widget: Bool = true, minimal own: Bool? = nil) {
        guard let contentView = window.contentView else { return }
        contentView.wantsLayer = true
        defer {
            let minimal = own ?? (widget && Stored.defaults.bool(forKey: minimalTitleBarsKey))
            window.titleVisibility = minimal ? .hidden : .visible
            // Only the close button stays.
            window.standardWindowButton(.miniaturizeButton)?.isHidden = minimal
            window.standardWindowButton(.zoomButton)?.isHidden = minimal
            if minimal {
                window.titlebarAppearsTransparent = true
            }
            // Plugin and rack windows: the content reaches under the title bar (not EQ windows).
            let underTitleBar = minimal && style != .subtle
            if underTitleBar != window.styleMask.contains(.fullSizeContentView) {
                if underTitleBar {
                    window.styleMask.insert(.fullSizeContentView)
                } else {
                    window.styleMask.remove(.fullSizeContentView)
                }
                // AppKit leaves the title bar's accessories (the outputs' badge, the controls)
                // where they were after this change: added again, they go back into the bar.
                let accessories = window.titlebarAccessoryViewControllers
                for index in accessories.indices.reversed() {
                    window.removeTitlebarAccessoryViewController(at: index)
                }
                for accessory in accessories {
                    window.addTitlebarAccessoryViewController(accessory)
                }
            }
            // Back from minimal without a tint or glass: a normal title bar again.
            if !minimal, color == nil, !Stored.defaults.bool(forKey: WindowGlass.defaultsKey) {
                window.titlebarAppearsTransparent = false
            }
        }
        if Stored.defaults.bool(forKey: WindowGlass.defaultsKey) {
            // Translucent background; the pair color tints the glass.
            WindowGlass.install(in: window, tint: color.map { NSColor($0).withAlphaComponent(style.titleBarTint * 1.5) })
            if let color {
                contentView.layer?.borderWidth = style.frameWidth
                contentView.layer?.borderColor = NSColor(color).withAlphaComponent(0.8).cgColor
            } else {
                contentView.layer?.borderWidth = 0
            }
            return
        }
        WindowGlass.remove(from: window)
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
