import AppKit
import AudioToolbox
import AVFoundation
import MasterChainCore
import SwiftUI

/// Lists the Audio Unit effects installed on this Mac, with search.
struct AUBrowser: View {
    @EnvironmentObject private var model: RouterModel
    let onPick: (AUComponent) -> Void
    let onCancel: () -> Void

    @State private var all: [AUComponent] = []
    @State private var query = ""
    @State private var selected: AUComponent?

    private var shown: [AUComponent] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) || $0.manufacturerName.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Audio Unit").font(.headline)
            TextField("Search by name or manufacturer", text: $query)
                .textFieldStyle(.roundedBorder)
            if all.isEmpty {
                Text("No Audio Unit effects found.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown, id: \.self, selection: $selected) { component in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(component.name)
                        Text(component.manufacturerName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(component)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { onPick(component) }
                    .onTapGesture { selected = component }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add") { if let selected { onPick(selected) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil)
            }
        }
        .padding(16)
        .frame(width: 460, height: 480)
        .onAppear { all = model.availableAudioUnits() }
    }
}

/// An Audio Unit in the effects window: name, state, its window, and its parameters.
struct AUEditor: View {
    @EnvironmentObject private var model: RouterModel
    @Environment(\.effectsDetailHeight) private var detailHeight
    /// Show the plugin's own interface here instead of the parameter sliders.
    @AppStorage("auEditorShowsInterface") private var showsInterface = true
    let slotID: UUID
    let component: AUComponent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(component.name).font(.headline)
                Text(component.manufacturerName).foregroundStyle(.secondary)
                Spacer()
                AUPresetsMenu(slotID: slotID)
                Picker("", selection: $showsInterface) {
                    Text("Interface").tag(true)
                    Text("Controls").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Show the Audio Unit's own interface or its parameters as sliders")
                Button("Open in window") { model.openJSFXGraphics(slotID) }
                    .disabled(model.audioUnit(slotID) == nil)
                    .help("Show the Audio Unit's own user interface in a separate window")
            }
            if let error = model.auErrors[slotID] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Audio passes through unchanged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let unit = model.audioUnit(slotID) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let status = model.audioUnitRenderError(slotID) {
                        Label("The Audio Unit reports an error while processing (\(Int(status))); audio passes through unchanged.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if showsInterface {
                    AUInterfacePanel(unit: unit, slotID: slotID, maxHeight: max(200, detailHeight - (model.showGainStaging ? 190 : 70)))
                        .id(ObjectIdentifier(unit)) // another instance (e.g. new sample rate) → new view
                } else {
                    AUParameterList(unit: unit)
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading…").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The unit's parameters as sliders (refreshed twice a second, so changes made in the plugin's
/// own window show up).
struct AUParameterList: View {
    let unit: AUAudioUnit
    private static let maxShown = 128

    var body: some View {
        let parameters = Array((unit.parameterTree?.allParameters ?? [])
            .filter { $0.flags.contains(.flag_IsWritable) }
            .prefix(Self.maxShown))
        if parameters.isEmpty {
            Text("This Audio Unit has no adjustable parameters here. Use its window.")
                .foregroundStyle(.secondary)
        } else {
            ScrollView {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(parameters, id: \.address) { parameter in
                            row(parameter)
                        }
                    }
                }
                .padding(.trailing, 8)
            }
            .frame(maxHeight: 420)
        }
    }

    /// The parameter's value as the plugin shows it. Always with an explicit value: passing
    /// `nil` ("current value") reaches some AUv2 plugins (e.g. JUCE-based ones) as a null
    /// pointer and crashes them.
    private static func valueText(_ parameter: AUParameter) -> String {
        var value = parameter.value
        return parameter.string(fromValue: &value)
    }

    private func row(_ parameter: AUParameter) -> some View {
        HStack(spacing: 8) {
            Text(parameter.displayName)
                .lineLimit(1)
                .frame(width: 160, alignment: .leading)
            Slider(value: Binding(
                get: { Double(parameter.value) },
                set: { parameter.value = AUValue($0) }
            ), in: Double(parameter.minValue)...Double(max(parameter.maxValue, parameter.minValue + 0.0001)))
            Text(Self.valueText(parameter))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
    }
}

/// The Audio Unit's own interface embedded in the effects window, scaled to the space
/// (keeping its proportions). It asks the unit for an interface of its own, so the plugin
/// window can be open at the same time.
struct AUInterfacePanel: View {
    @EnvironmentObject private var model: RouterModel
    let unit: AUAudioUnit
    let slotID: UUID
    let maxHeight: CGFloat
    @State private var pluginSize: CGSize?

    var body: some View {
        AUInterfaceEmbed(unit: unit, slotID: slotID, model: model) { size in pluginSize = size }
            .aspectRatio(pluginSize.map { $0.width / max($0.height, 1) } ?? 1.6, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: min(maxHeight, max(pluginSize?.height ?? 300, 120) * 2))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct AUInterfaceEmbed: NSViewRepresentable {
    let unit: AUAudioUnit
    let slotID: UUID
    let model: RouterModel
    let onSize: (CGSize) -> Void

    final class Coordinator {
        var viewController: NSViewController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AUWindowContentView {
        let content = AUWindowContentView(slotID: slotID, model: model, showStrips: false)
        let report = onSize
        model.audioUnitInterface(slotID, unit: unit) { [weak content] controller in
            // Never inside the SwiftUI update that creates this view (a kept interface comes back at once).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let content else { return }
                    let view: NSView
                    if let controller {
                        context.coordinator.viewController = controller
                        view = controller.view
                    } else {
                        let label = NSTextField(labelWithString: String(localized: "This Audio Unit has no user interface of its own."))
                        label.alignment = .center
                        view = label
                    }
                    var size = controller?.preferredContentSize ?? .zero
                    if size.width < 50 || size.height < 50 { size = view.frame.size }
                    if size.width < 50 || size.height < 50 { size = view.fittingSize }
                    if size.width < 50 || size.height < 50 { size = NSSize(width: 480, height: 300) }
                    content.pluginSize = size
                    content.pluginView = view
                    report(size)
                    content.onPluginResize = { [weak content] in
                        guard let content else { return }
                        let size = content.pluginSize
                        DispatchQueue.main.async { report(size) }
                    }
                }
            }
        }
        return content
    }

    func updateNSView(_ view: AUWindowContentView, context: Context) {}
}

/// Presets of an Audio Unit: its own (factory) presets and your `.aupreset` files.
struct AUPresetsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID
    var compact = false

    var body: some View {
        let presets = model.audioUnitPresets(slotID)
        return Menu {
            if presets.factory.isEmpty && presets.user.isEmpty {
                Text("No presets yet")
            }
            if !presets.user.isEmpty {
                Section("Your presets") {
                    ForEach(presets.user, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.applyAudioUnitPreset(file: url, slot: slotID) }
                    }
                }
            }
            if !presets.factory.isEmpty {
                Section("Factory presets") {
                    ForEach(presets.factory, id: \.number) { preset in
                        Button(preset.name) { model.applyAudioUnitPreset(preset, slot: slotID) }
                    }
                }
            }
            Divider()
            Button("Save preset…") { model.saveAudioUnitPreset(slot: slotID) }
            if !presets.user.isEmpty {
                Menu("Delete preset") {
                    ForEach(presets.user, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.deleteAudioUnitPreset(file: url) }
                    }
                }
            }
            Divider()
            Button("Show presets folder") { model.revealAudioUnitPresets(slot: slotID) }
        } label: {
            if compact { Image(systemName: "list.bullet.rectangle") } else { Text("Presets") }
        }
        .fixedSize()
        .disabled(model.audioUnit(slotID) == nil)
        .help("Presets")
    }
}
