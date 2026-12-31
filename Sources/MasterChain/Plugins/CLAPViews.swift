#if CLAP
    import MasterChainCore
    import MasterChainModel
    import SwiftUI

    /// A CLAP effect in the effects window: name, a button to pick another one, its parameters.
    /// (Its own window isn't supported on the Mac yet.)
    struct CLAPEditor: View {
        @Environment(RouterModel.self) private var model
        /// Its own interface here (or else the parameters as sliders), like for Audio Units.
        @AppStorage("clapEditorShowsInterface") private var showsInterface = true
        let slotID: UUID
        let pluginID: String
        let name: String
        /// Opens the plugin browser to pick another effect.
        let onReplace: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(name).font(.headline)
                    Text("CLAP").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    CLAPPresetsMenu(slotID: slotID)
                    if model.clapHasWindow(slotID) {
                        Picker("", selection: $showsInterface) {
                            Text("Interface").tag(true)
                            Text("Controls").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .help("Show the plugin's own interface or its parameters as sliders")
                        Button("Open in window") { model.openJSFXGraphics(slotID) }
                            .help("Show the plugin's own interface in a window")
                    }
                    Button("Replace…", action: onReplace)
                }
                if let error = model.effectState.jsfxErrors[slotID] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Audio passes through unchanged.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let node = model.clapNode(slotID) {
                    if showsInterface, node.hasGUI {
                        CLAPInterfacePanel(slotID: slotID, node: node, place: "effects")
                            .id(ObjectIdentifier(node)) // another instance → a new view
                    } else {
                        CLAPParameterList(slotID: slotID, node: node, compact: false)
                    }
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                }
                Text(pluginID)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
    }

    /// A CLAP effect's parameters: sliders (menus for stepped ones with named values), grouped by
    /// their module; refreshed twice a second, so changes the plugin makes itself show up.
    struct CLAPParameterList: View {
        @Environment(RouterModel.self) private var model
        let slotID: UUID
        let node: CLAPNode
        var compact = false
        private static let maxShown = 256

        var body: some View {
            let params = Array(node.params.prefix(Self.maxShown))
            if params.isEmpty {
                Text("This CLAP effect has no adjustable parameters.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: GraphicsLoad.reduced ? 2 : 0.5)) { _ in
                        LazyVStack(alignment: .leading, spacing: compact ? 4 : 6) {
                            ForEach(params) { param in
                                row(param)
                            }
                        }
                    }
                    .padding(.trailing, 8)
                }
                .frame(maxHeight: compact ? 240 : 420)
            }
        }

        private func row(_ param: CLAPParam) -> some View {
            let value = node.value(param.id) ?? param.defaultValue
            return HStack(spacing: 8) {
                Text(param.module.isEmpty ? param.name : "\(param.module) · \(param.name)")
                    .lineLimit(1)
                    .frame(width: compact ? 110 : 180, alignment: .leading)
                    .help(param.module.isEmpty ? param.name : "\(param.module) / \(param.name)")
                if param.stepped, !param.choices.isEmpty {
                    Picker("", selection: Binding(
                        get: { Int(value.rounded()) },
                        set: { model.setCLAPParam(param.id, to: Double($0), slot: slotID) },
                    )) {
                        ForEach(Array(param.choices.enumerated()), id: \.offset) { index, choice in
                            Text(choice).tag(Int(param.min.rounded()) + index)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Slider(value: Binding(
                        get: { value },
                        set: { model.setCLAPParam(param.id, to: param.stepped ? $0.rounded() : $0, slot: slotID) },
                    ), in: param.min ... max(param.max, param.min + 0.000_001))
                    Text(param.stepped ? String(Int(value.rounded())) : String(format: "%.3g", value))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
            }
            .font(compact ? .caption : .body)
            // Double-click on the name: back to its default.
            .contextMenu {
                Button("Reset to default") { model.setCLAPParam(param.id, to: param.defaultValue, slot: slotID) }
            }
        }
    }

    /// A CLAP effect's own interface in a place (effects window, rack, mixer strip), at its own size
    /// (scrolling where it is bigger), following the plugin when it resizes itself. One place at a
    /// time shows it; the others offer to show it there.
    struct CLAPInterfacePanel: View {
        @Environment(RouterModel.self) private var model
        let slotID: UUID
        let node: CLAPNode
        /// "effects", "rack", a mixer strip's place.
        let place: String
        var maxHeight: CGFloat = 600
        /// The plugin's size (its own, or the one it took).
        @State private var size = CGSize(width: 400, height: 240)
        /// The width the place has for it.
        @State private var width: CGFloat = 0
        @State private var error: String?
        /// The plugin draws with OpenGL: shown at its own size (AppKit can't scale it).
        @State private var unscaled = false

        var body: some View {
            let owner = model.clapGUIOwners[slotID]
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
            } else if owner == place {
                // Fills the width (keeping its proportions, up to `maxHeight`): a resizable plugin
                // gets that size, the others are scaled to it.
                let scale = unscaled ? 1 : width > 0 ? min(width / max(size.width, 1), maxHeight / max(size.height, 1)) : 1
                ScrollView(unscaled && size.width > width ? .horizontal : []) {
                    CLAPInterfaceEmbed(node: node, slotID: slotID, place: place, model: model, pluginSize: size,
                                       onSize: { size = $0 }, onError: { error = $0 }, onUnscaled: { unscaled = true })
                        .frame(width: size.width * scale, height: size.height * scale)
                }
                .frame(height: size.height * scale)
                .frame(maxWidth: .infinity)
                    .background(GeometryReader { geo in
                        Color.clear
                            .onAppear { width = geo.size.width }
                            .onChange(of: geo.size.width) { width = geo.size.width; fitResizable() }
                    })
                    .onChange(of: size) { fitResizable() }
            } else if owner == nil {
                // Free: it comes here.
                Color.clear.frame(height: 30)
                    .onAppear { model.claimCLAPInterface(slotID, place: place) }
            } else {
                VStack(spacing: 4) {
                    Text(owner == "window" ? "The interface is shown in its window." : "The interface is shown in another place.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Show it here") { model.claimCLAPInterface(slotID, place: place) }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            }
        }
    }

    /// The view a CLAP plugin's interface is put into in a place: its bounds are the plugin's size,
    /// its frame the place's – AppKit scales the plugin's drawing and mouse to it (plugins that draw
    /// with the GPU may not follow).
    final class ScaledPluginView: NSView {
        var pluginSize = CGSize(width: 400, height: 240) {
            didSet {
                if pluginSize != oldValue {
                    applyScale()
                }
            }
        }

        /// Whether AppKit scales the plugin (not for OpenGL plugins: their bounds stay their frame).
        var scales = true

        /// Called once, when it is first in a window that is on screen and has its size: OpenGL
        /// plugins take the screen's scale and their surface then (in a window not shown yet,
        /// e.g. the effects window opening, they draw twice as large).
        var onWindow: (() -> Void)? {
            didSet { callWhenReady() }
        }

        private var waiting: Timer?

        override var isFlipped: Bool {
            true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            callWhenReady()
        }

        private var isReady: Bool {
            guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return false }
            return frame.width > 1 && frame.height > 1
        }

        private func callWhenReady() {
            guard onWindow != nil, waiting == nil else { return }
            if isReady {
                let call = onWindow
                onWindow = nil
                call?()
                return
            }
            guard window != nil else { return }
            waiting = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { return timer.invalidate() }
                    guard self.window != nil else {
                        timer.invalidate()
                        self.waiting = nil
                        return
                    }
                    guard self.isReady else { return }
                    timer.invalidate()
                    self.waiting = nil
                    let call = self.onWindow
                    self.onWindow = nil
                    call?()
                }
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            if scales {
                applyScale()
            } else if bounds.size != newSize {
                setBoundsSize(newSize)
            }
            callWhenReady()
        }

        private func applyScale() {
            guard scales, pluginSize.width > 0, pluginSize.height > 0, bounds.size != pluginSize else { return }
            setBoundsSize(pluginSize)
        }
    }

    extension CLAPInterfacePanel {
        /// A resizable plugin takes the width there is (its height adjusted to what it can be).
        private func fitResizable() {
            guard width > 10, node.guiCanResize, model.clapGUIOwners[slotID] == place else { return }
            let target = CGSize(width: width, height: min(maxHeight, width * size.height / max(size.width, 1)))
            guard abs(target.width - size.width) > 2 || abs(target.height - size.height) > 2 else { return }
            if let taken = node.setGUISize(target), taken != size {
                size = taken
            }
        }
    }

    private struct CLAPInterfaceEmbed: NSViewRepresentable {
        let node: CLAPNode
        let slotID: UUID
        let place: String
        let model: RouterModel
        /// The plugin's own size: the view's bounds (its frame is what the place gives it, so the
        /// plugin is scaled to it).
        let pluginSize: CGSize
        let onSize: (CGSize) -> Void
        let onError: (String) -> Void
        let onUnscaled: () -> Void

        final class Coordinator {
            var timer: Timer?
            var release: (() -> Void)?
        }

        func makeCoordinator() -> Coordinator {
            Coordinator()
        }

        func makeNSView(context: Context) -> ScaledPluginView {
            let view = ScaledPluginView()
            view.pluginSize = pluginSize
            let (node, onSize, onError, onUnscaled) = (self.node, self.onSize, onError, onUnscaled)
            // Once it is in a window (OpenGL plugins take the screen's scale then), never inside
            // the SwiftUI update that makes the view.
            view.onWindow = { [weak view] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let view else { return }
                        switch node.openGUI(in: view) {
                        case let .success(size):
                            OpenGLView.fixSurfaces(in: view)
                            onSize(size)
                            if OpenGLView.contains(in: view) {
                                // Put in a scaled view it draws wrong: unscaled from now on, and
                                // put in again once the place has its own size.
                                view.scales = false
                                view.setBoundsSize(view.frame.size)
                                onUnscaled()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    MainActor.assumeIsolated {
                                        node.closeGUI()
                                        view.setBoundsSize(view.frame.size)
                                        if case .success = node.openGUI(in: view) {
                                            OpenGLView.fixSurfaces(in: view)
                                        }
                                    }
                                }
                            }
                        case let .failure(error): onError(error.message)
                        }
                    }
                }
            }
            // The plugin asking for another size.
            context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if let requested = node.takeGUIResizeRequest() {
                        onSize(node.setGUISize(requested) ?? requested)
                    }
                }
            }
            // Gone while it still showed the interface (not taken by another place): it closes.
            let (model, slotID, place) = (self.model, self.slotID, place)
            context.coordinator.release = {
                guard model.clapGUIOwners[slotID] == place else { return }
                node.closeGUI()
                DispatchQueue.main.async { MainActor.assumeIsolated { model.releaseCLAPInterface(slotID, place: place) } }
            }
            return view
        }

        func updateNSView(_ view: ScaledPluginView, context _: Context) {
            view.pluginSize = pluginSize
        }

        static func dismantleNSView(_: ScaledPluginView, coordinator: Coordinator) {
            coordinator.timer?.invalidate()
            coordinator.timer = nil
            MainActor.assumeIsolated { coordinator.release?() }
        }
    }

    #if AUDIO_UNITS
        /// "Use the CLAP version" / "Use the Audio Unit version" – when the same plugin is installed in
        /// the other format (a menu entry; nothing otherwise).
        struct OtherFormatButton: View {
            @Environment(RouterModel.self) private var model
            let slotID: UUID

            var body: some View {
                if let slot = model.locateSlot(slotID)?.slot, let alternative = model.formatAlternative(for: slot) {
                    Button(String(localized: "Use the \(alternative.formatName) version")) { model.useOtherFormat(slotID) }
                        .help("The same plugin in its other format, in this place – with its settings where they carry over")
                }
            }
        }

        /// In the effects window: the offer to use the other format when the plugin couldn't be loaded,
        /// and what was taken over after a change.
        struct OtherFormatNotice: View {
            @Environment(RouterModel.self) private var model
            let slotID: UUID

            var body: some View {
                if let note = model.formatNotes[slotID] {
                    HStack(alignment: .firstTextBaseline) {
                        Label(note, systemImage: "arrow.left.arrow.right")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { model.formatNotes[slotID] = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Hide this note")
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
                } else if model.pluginFailed(slotID), let slot = model.locateSlot(slotID)?.slot,
                          let alternative = model.formatAlternative(for: slot)
                {
                    HStack(alignment: .firstTextBaseline) {
                        Label(String(localized: "This plugin is installed as \(alternative.formatName) – use that instead?"),
                              systemImage: "arrow.left.arrow.right")
                            .font(.callout)
                        Spacer()
                        Button(String(localized: "Use the \(alternative.formatName) version")) { model.useOtherFormat(slotID) }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
                }
            }
        }
    #endif
#endif
