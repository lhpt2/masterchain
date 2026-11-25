#if CLAP
import MasterChainCore
import SwiftUI

/// A CLAP effect in the effects window: name, a button to pick another one, its parameters.
/// (Its own window isn't supported on the Mac yet.)
struct CLAPEditor: View {
    @EnvironmentObject private var model: RouterModel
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
                Button("Replace…", action: onReplace)
            }
            if let error = model.jsfxErrors[slotID] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Audio passes through unchanged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let node = model.clapNode(slotID) {
                CLAPParameterList(slotID: slotID, node: node, compact: false)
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
#endif
