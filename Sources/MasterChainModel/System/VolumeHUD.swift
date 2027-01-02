import AppKit
import SwiftUI

/// Small on-screen volume display, shown when the volume keys are used
/// (macOS doesn't show its own one when MasterChain swallows the keys).
@MainActor
package final class VolumeHUD {
    private final class State: ObservableObject {
        @Published package var level: Double = 0
        @Published package var muted = false
        @Published package var label = ""
        /// The linked strips whose faders moved with it (nil: none).
        @Published package var linked: String?
        /// A window being made: a spinner.
        @Published package var loading = false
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

    package func show(level: Double, muted: Bool, label: String, linked: String? = nil,
                      toggleMute: (() -> Void)? = nil) {
        state.toggleMute = toggleMute
        state.loading = false
        state.message = nil
        state.level = level
        state.muted = muted
        state.label = label
        state.linked = linked
        present()
    }

    /// A spinner while a window is made (until `hideLoading`).
    package func showLoading() {
        state.toggleMute = nil
        state.message = nil
        state.loading = true
        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.ignoresMouseEvents = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.display()
        generation += 1
        hideTask?.cancel()
    }

    package func hideLoading() {
        guard state.loading else { return }
        // Gone at once, and only then not loading: fading out, it showed the volume view
        // behind the spinner (0 %, muted) for a moment.
        generation += 1
        panel?.orderOut(nil)
        state.loading = false
    }

    /// A short notice (undo, redo) in the same place.
    package func show(message: String, symbol: String) {
        state.loading = false
        state.toggleMute = nil
        state.message = message
        state.symbol = symbol
        present()
    }

    private func present() {
        let panel = panel ?? makePanel()
        self.panel = panel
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
            if state.loading {
                Spinner()
                    .frame(width: 32, height: 32)
                    .frame(width: 220, height: 110)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            } else if let message = state.message {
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
                    // What moved with it through its links: "(🔗 Mix 2, Out 3/4)".
                    (Text(state.label) + (state.linked.map { Text(" (") + Text(Image(systemName: "link")) + Text(" \($0))") } ?? Text("")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    // The level as a number too.
                    Text(state.muted ? String(localized: "Muted") : "\(Int((state.level * 100).rounded())) %")
                        .font(.caption.weight(.semibold).monospacedDigit())
                }
            }
            .padding(16)
            .frame(width: 220, height: 110)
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

    /// AppKit's spinner: its animation runs on a thread of its own, so it turns while the main
    /// thread builds a window.
    private struct Spinner: NSViewRepresentable {
        func makeNSView(context _: Context) -> NSProgressIndicator {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .regular
            spinner.usesThreadedAnimation = true
            spinner.startAnimation(nil)
            return spinner
        }

        func updateNSView(_ spinner: NSProgressIndicator, context _: Context) {
            spinner.startAnimation(nil)
        }
    }
}
