#if CLAP
import MasterChainCore
import SwiftUI

/// A CLAP effect in the effects window: name, a button to pick another one, its parameters.
/// (Its own window isn't supported on the Mac yet.)
struct CLAPEditor: View {
    @EnvironmentObject private var model: RouterModel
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
            if let error = model.jsfxErrors[slotID] {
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
    @EnvironmentObject private var model: RouterModel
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
                    set: { model.setCLAPParam(param.id, to: Double($0), slot: slotID) }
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
                    set: { model.setCLAPParam(param.id, to: param.stepped ? $0.rounded() : $0, slot: slotID) }
                ), in: param.min...max(param.max, param.min + 0.000_001))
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
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID
    let node: CLAPNode
    /// "effects", "rack", a mixer strip's place.
    let place: String
    var maxHeight: CGFloat = 600
    @State private var size = CGSize(width: 400, height: 240)
    @State private var error: String?

    var body: some View {
        let owner = model.clapGUIOwners[slotID]
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
        } else if owner == place {
            ScrollView([.horizontal, .vertical]) {
                CLAPInterfaceEmbed(node: node, slotID: slotID, place: place, model: model,
                                   onSize: { size = $0 }, onError: { error = $0 })
                    .frame(width: size.width, height: size.height)
            }
            .frame(height: min(size.height, maxHeight) + 2)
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

private struct CLAPInterfaceEmbed: NSViewRepresentable {
    let node: CLAPNode
    let slotID: UUID
    let place: String
    let model: RouterModel
    let onSize: (CGSize) -> Void
    let onError: (String) -> Void

    final class Coordinator {
        var timer: Timer?
        var release: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FlippedView {
        let view = FlippedView()
        let (node, onSize, onError) = (self.node, self.onSize, self.onError)
        // Never inside the SwiftUI update that makes the view.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                switch node.openGUI(in: view) {
                case .success(let size): onSize(size)
                case .failure(let error): onError(error.message)
                }
            }
        }
        // The plugin asking for another size.
        context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let requested = node.takeGUIResizeRequest() { onSize(node.setGUISize(requested) ?? requested) }
            }
        }
        // Gone while it still showed the interface (not taken by another place): it closes.
        let (model, slotID, place) = (self.model, self.slotID, self.place)
        context.coordinator.release = {
            guard model.clapGUIOwners[slotID] == place else { return }
            node.closeGUI()
            DispatchQueue.main.async { MainActor.assumeIsolated { model.releaseCLAPInterface(slotID, place: place) } }
        }
        return view
    }

    func updateNSView(_ view: FlippedView, context: Context) {}

    static func dismantleNSView(_ view: FlippedView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
        coordinator.timer = nil
        MainActor.assumeIsolated { coordinator.release?() }
    }
}

#if AUDIO_UNITS
/// "Use the CLAP version" / "Use the Audio Unit version" – when the same plugin is installed in
/// the other format (a menu entry; nothing otherwise).
struct OtherFormatButton: View {
    @EnvironmentObject private var model: RouterModel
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
    @EnvironmentObject private var model: RouterModel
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
                  let alternative = model.formatAlternative(for: slot) {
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
