import AppKit
import SwiftUI

/// Small on-screen volume display, shown when the volume keys are used
/// (macOS doesn't show its own one when MasterChain swallows the keys).
@MainActor
package final class VolumeHUD {
    /// The linked strips that moved with it: by name, and short (numbers, abbreviations).
    package struct Linked: Equatable {
        package var full: String
        package var short: String
    }

    private final class State: ObservableObject {
        @Published package var level: Double = 0
        @Published package var muted = false
        @Published package var label = ""
        /// The linked strips whose faders moved with it (nil: none).
        @Published package var linked: Linked?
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

    package func show(level: Double, muted: Bool, label: String, linked: Linked? = nil,
                      toggleMute: (() -> Void)? = nil) {
        state.toggleMute = toggleMute
        state.message = nil
        state.level = level
        state.muted = muted
        state.label = label
        state.linked = linked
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
        // Wider and higher with linked strips (their names on a line of their own).
        let size = state.message == nil && state.linked != nil ? Self.linkedSize : Self.size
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
    fileprivate static let linkedSize = NSSize(width: 320, height: 134)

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

        private var volume: some View {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .medium))
                    .frame(width: 60, height: 34)
                    .contentShape(Rectangle())
                    // A click on the speaker: mute or unmute.
                    .onTapGesture { muteClicked() }
                    .help(state.toggleMute == nil ? "" : String(localized: "Click to mute or unmute"))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.15))
                        // Muted: its level still shown, greyed out.
                        Capsule().fill(state.muted ? Color.primary.opacity(0.35) : Color.primary)
                            .frame(width: geo.size.width * state.level)
                    }
                }
                .frame(height: 6)
                HStack(spacing: 6) {
                    Text(state.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    // The level as a number too.
                    Text(state.muted ? String(localized: "Muted") : "\(Int((state.level * 100).rounded())) %")
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
                // What moved with it through its links, on a line of its own: "🔗 Mix 2, Out 3/4".
                if let linked = state.linked {
                    HStack(spacing: 4) {
                        Image(systemName: "link")
                        // Their names if they fit, else short – all of them, rather than
                        // the first few by name.
                        ViewThatFits(in: .horizontal) {
                            Text(linked.full).lineLimit(1)
                            Text(linked.short).lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(width: state.linked == nil ? VolumeHUD.size.width : VolumeHUD.linkedSize.width,
                   height: state.linked == nil ? VolumeHUD.size.height : VolumeHUD.linkedSize.height)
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
}
