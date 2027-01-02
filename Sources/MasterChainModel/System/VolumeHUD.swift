import AppKit
import SwiftUI

/// Small on-screen volume display, shown when the volume keys are used
/// (macOS doesn't show its own one when MasterChain swallows the keys).
@MainActor
package final class VolumeHUD {
    /// The linked strips that moved with it: by name, and short (numbers, abbreviations).
    package struct Linked: Equatable {
        package struct Item: Equatable {
            package var full: String
            package var short: String
            /// Its color (the mixer's color coding; nil: none): its name is shown in it.
            package var color: Color?
        }

        package var items: [Item]

        package var full: String { items.map(\.full).joined(separator: ", ") }

    }

    private final class State: ObservableObject {
        @Published package var level: Double = 0
        @Published package var muted = false
        @Published package var label = ""
        /// The linked strips whose faders moved with it (nil: none).
        @Published package var linked: Linked?
        /// What it shows's color (the mixer's color coding; nil: none).
        @Published package var color: Color?
        /// Mutes or unmutes what it shows (a click on its speaker); nil: not clickable.
        var toggleMute: (() -> Void)?
        /// A notice instead of a volume (undo, redo), with its symbol.
        @Published package var message: String?
        @Published package var symbol = ""
    }

    private let state = State()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    /// Incremented on every `show`, so a fade-out from an older call doesn't hide a newer one.
    private var generation = 0

    package func show(level: Double, muted: Bool, label: String, linked: Linked? = nil, color: Color? = nil,
                      toggleMute: (() -> Void)? = nil) {
        state.toggleMute = toggleMute
        state.message = nil
        state.level = level
        state.muted = muted
        state.label = label
        state.linked = linked
        state.color = color
        present()
    }

    /// A spinner while a window is made (until `hideLoading`): a panel of its own, plain AppKit –
    /// the volume overlay's SwiftUI view showed its last (or empty: 0 %, muted) state first.
    package func showLoading(_ title: String) {
        let panel = loadingPanel ?? makeLoadingPanel()
        loadingPanel = panel
        loadingLabel?.stringValue = title
        position(panel)
        panel.orderFrontRegardless()
        panel.display()
    }

    package func hideLoading() {
        loadingPanel?.orderOut(nil)
    }

    private var loadingPanel: NSPanel?
    private var loadingLabel: NSTextField?

    private func makeLoadingPanel() -> NSPanel {
        let size = NSSize(width: 220, height: 110)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true
        // The spinner above, what is opened below it.
        let spinner = NSProgressIndicator(frame: NSRect(x: (size.width - 32) / 2, y: 52, width: 32, height: 32))
        spinner.style = .spinning
        spinner.usesThreadedAnimation = true
        spinner.startAnimation(nil)
        background.addSubview(spinner)
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 12, y: 18, width: size.width - 24, height: 22)
        background.addSubview(label)
        loadingLabel = label
        panel.contentView = background
        return panel
    }

    /// A short notice (undo, redo) in the same place.
    package func show(message: String, symbol: String) {
        state.toggleMute = nil
        state.message = message
        state.symbol = symbol
        present()
    }

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel
        // As wide as its name needs (within bounds), higher for a second line or linked strips.
        let size = state.message == nil ? Self.volumeSize(label: state.label, linked: state.linked, colored: state.color != nil) : Self.size
        if panel.frame.size != size {
            panel.setContentSize(size)
        }
        position(panel)
        // Clickable only where its speaker mutes something.
        panel.ignoresMouseEvents = state.message != nil || state.toggleMute == nil
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        generation += 1
        let current = generation
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.fadeOut(generation: current)
        }
    }

    /// Its speaker clicked: mutes or unmutes what it shows, and stays a moment longer.
    private func muteClicked() {
        guard let toggle = state.toggleMute else { return }
        toggle()
        state.muted.toggle()
        present()
    }

    private func fadeOut(generation current: Int) {
        guard let panel, current == generation else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, current == self.generation else { return }
                panel.orderOut(nil)
            }
        }
    }

    fileprivate static let size = NSSize(width: 220, height: 110)

    // The volume overlay's measures (HUDView.volume lays them out).
    fileprivate static let padding: CGFloat = 20
    fileprivate static let nameFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    fileprivate static let minWidth: CGFloat = 260
    fileprivate static let badgePadding: CGFloat = 6
    fileprivate static let maxWidth: CGFloat = 460

    /// "7/8 Motion Boom Plus": the pair's number (shown apart, quieter) and its name.
    fileprivate static func split(_ label: String) -> (number: String?, name: String) {
        guard let space = label.firstIndex(of: " "),
              label[..<space].allSatisfy({ $0.isNumber || $0 == "/" }), label[..<space].contains(where: \.isNumber)
        else { return (nil, label) }
        return (String(label[..<space]), String(label[label.index(after: space)...]))
    }

    private static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The name on one line if the widest overlay holds it, else on two; linked strips a line more.
    fileprivate static func volumeSize(label: String, linked: Linked?, colored: Bool) -> NSSize {
        let parts = split(label)
        // the number (on its color: a badge) and the gap, or the color's dot
        let number = parts.number.map { textWidth($0, nameFont) + (colored ? 2 * badgePadding : 0) + 7 } ?? (colored ? 16 : 0)
        let name = number + textWidth(parts.name, nameFont)
        // Linked strips make it wider only as far as their short form needs (the names by the
        // name's width: shown in full where they fit, else short).
        let links = linked.map { linked in
            linked.items.reduce(CGFloat(22)) { width, item in
                width + textWidth(item.short, .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold))
                    + (item.color == nil ? 0 : 2 * badgePadding) + 4
            }
        } ?? 0
        let width = min(max(max(name, links) + 2 * padding, minWidth), maxWidth)
        let twoLines = name > width - 2 * padding
        // icon 34, name 20 (38), bar row 16, spacing 12 each, linked 18
        let height = 2 * padding + 34 + 12 + (twoLines ? 38 : 20) + 12 + 16 + (linked == nil ? 0 : 12 + 18)
        return NSSize(width: width, height: height)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 110),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(state: state) { [weak self] in self?.muteClicked() })
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.15))
    }

    private struct HUDView: View {
        @ObservedObject package var state: State
        let muteClicked: () -> Void

        package var body: some View {
            if let message = state.message {
                VStack(spacing: 10) {
                    Image(systemName: state.symbol)
                        .font(.system(size: 30, weight: .medium))
                        .frame(height: 34)
                    Text(message)
                        .font(.callout.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
                .frame(width: 220, height: 110)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            } else {
                volume
            }
        }

        private func linkedRow(_ linked: Linked, short: Bool) -> some View {
            HStack(spacing: 4) {
                ForEach(Array(linked.items.enumerated()), id: \.offset) { _, item in
                    Badge(text: short ? item.short : item.full, color: item.color, font: .caption)
                }
            }
            .lineLimit(1)
        }

        private var volume: some View {
            let parts = VolumeHUD.split(state.label)
            let size = VolumeHUD.volumeSize(label: state.label, linked: state.linked, colored: state.color != nil)
            return VStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 60, height: 34)
                    .contentShape(Rectangle())
                    // A click on the speaker: mute or unmute.
                    .onTapGesture { muteClicked() }
                    .help(state.toggleMute == nil ? "" : String(localized: "Click to mute or unmute"))
                // What it is, in full (two lines if need be): its number on its color (else a
                // dot of it), then its name.
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let number = parts.number {
                        Badge(text: number, color: state.color, font: Font(VolumeHUD.nameFont))
                    } else if let color = state.color {
                        Circle().fill(color).frame(width: 9, height: 9)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    }
                    Text(parts.name)
                        .font(Font(VolumeHUD.nameFont))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                // The level, with its number (or "Muted") beside it.
                HStack(spacing: 10) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.15))
                            // Muted: its level still shown, greyed out.
                            // In its color (colors on), else white/black.
                            Capsule().fill(state.muted ? Color.primary.opacity(0.35) : state.color ?? Color.primary)
                                .frame(width: geo.size.width * state.level)
                        }
                    }
                    .frame(height: 6)
                    Text(state.muted ? String(localized: "Muted") : "\(Int((state.level * 100).rounded())) %")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(state.muted ? .secondary : .primary)
                        .frame(minWidth: 44, alignment: .trailing)
                }
                .frame(height: 16)
                // What moved with it through its links: "🔗 Mix 2, Out 3/4" – short if need be,
                // all of them rather than the first few by name.
                if let linked = state.linked {
                    HStack(spacing: 4) {
                        Image(systemName: "link")
                        // In full if they fit, else short – each on its color.
                        ViewThatFits(in: .horizontal) {
                            linkedRow(linked, short: false)
                            linkedRow(linked, short: true)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(VolumeHUD.padding)
            .frame(width: size.width, height: size.height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }

        private var icon: String {
            if state.muted || state.level == 0 {
                return "speaker.slash.fill"
            }
            if state.level < 0.34 {
                return "speaker.wave.1.fill"
            }
            if state.level < 0.67 {
                return "speaker.wave.2.fill"
            }
            return "speaker.wave.3.fill"
        }
    }

    /// A number or name on its color (the mixer's), in white or black – whichever reads better
    /// on it; without a color, plain and quieter.
    fileprivate struct Badge: View {
        let text: String
        let color: Color?
        let font: Font

        var body: some View {
            if let color {
                Text(text)
                    .font(font.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Self.readable(on: color))
                    .padding(.horizontal, VolumeHUD.badgePadding)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            } else {
                Text(text)
                    .font(font.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }

        /// White on a dark color, black on a light one.
        private static func readable(on color: Color) -> Color {
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
            let luminance = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
            return luminance > 0.6 ? .black : .white
        }
    }
}
