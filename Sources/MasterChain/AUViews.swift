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
    let slotID: UUID
    let component: AUComponent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(component.name).font(.headline)
                Text(component.manufacturerName).foregroundStyle(.secondary)
                Spacer()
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
                AUParameterList(unit: unit)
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
