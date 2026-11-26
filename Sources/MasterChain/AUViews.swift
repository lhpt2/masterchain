import AppKit
import AudioToolbox
import AVFoundation
import MasterChainCore
import SwiftUI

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
                // How its interface is scaled (here, in the rack, its window, the overview).
                PluginScaleToggle(slotID: slotID)
                // Switching to the interface brings it here (from a plugin window or the rack).
                Picker("", selection: Binding(
                    get: { showsInterface },
                    set: { show in
                        showsInterface = show
                        if show { model.claimAudioUnitInterface(slotID, place: "effects") }
                    }
                )) {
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
                    AUInterfacePanel(unit: unit, slotID: slotID, place: "effects",
                                     maxHeight: max(200, detailHeight - (model.showGainStaging ? 190 : 70)))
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
                TimelineView(.periodic(from: .now, by: GraphicsLoad.reduced ? 2 : 0.5)) { _ in
                    // Lazy: only the rows on screen ask the plugin for their value texts.
                    LazyVStack(alignment: .leading, spacing: 6) {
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

/// An Audio Unit's own interface embedded in the effects window or the rack, scaled to the
/// space (keeping its proportions). Each place asks the unit for an interface of its own, so
/// several can show it at once. If the unit hands out only one, a place without it shows a
/// button that brings the interface there.
struct AUInterfacePanel: View {
    @EnvironmentObject private var model: RouterModel
    @Environment(\.rackCapsWidth) private var capsWidth
    let unit: AUAudioUnit
    let slotID: UUID
    /// Where it is shown ("effects", "rack"); each place has an interface of its own.
    let place: String
    let maxHeight: CGFloat
    /// `nil`: fit (up to `maxHeight`); `0`: fill the width; otherwise a fixed zoom of the
    /// interface's own size.
    var zoom: Double? = nil
    /// Shown at the bottom-right corner (e.g. the rack's resize handle).
    var corner: AnyView? = nil
    /// Without an interface of its own here (it's shown elsewhere): nothing at all instead of a
    /// preview (the compact rack). It comes back when the interface is free.
    var hidesWhenUnavailable = false
    @State private var pluginSize: CGSize?
    @State private var available = true

    var body: some View {
        let aspect = pluginSize.map { $0.width / max($0.height, 1) } ?? 1.6
        Group {
            if !available && hidesWhenUnavailable {
                // Kept (invisible), so a freed interface can come back (the rack offers
                // "Show interface here" itself).
                embed.frame(width: 1, height: 1).opacity(0).allowsHitTesting(false)
            } else if !available {
                VStack(spacing: 6) {
                    if model.audioUnitInterfaceShownElsewhere(slotID, place: place) {
                        livePreview
                    } else {
                        Text("This Audio Unit has no user interface of its own.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 70)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                // Still embedded (hidden), so a freed interface can come back.
                .background(embed.opacity(0).allowsHitTesting(false))
            } else if !model.audioUnitScales(slotID), let size = pluginSize {
                // At its own size (it draws wrongly when scaled), cut at the panel's edges.
                embed
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: .infinity)
                    .clipped()
            } else if let zoom, zoom > 0, let size = pluginSize, capsWidth {
                // Its zoom, but no wider than the panel (smaller there, in proportion).
                embed
                    .aspectRatio(aspect, contentMode: .fit)
                    .frame(maxWidth: size.width * zoom, maxHeight: size.height * zoom)
                    .frame(maxWidth: .infinity)
            } else if let zoom, zoom > 0, let size = pluginSize {
                embed
                    .frame(width: size.width * zoom, height: size.height * zoom)
                    .frame(maxWidth: .infinity)
            } else if zoom == 0 {
                embed
                    .aspectRatio(aspect, contentMode: .fit)
                    .frame(maxWidth: .infinity)
            } else {
                embed
                    .aspectRatio(aspect, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: min(maxHeight, max(pluginSize?.height ?? 300, 120) * 2))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottomTrailing) {
            if available, let corner { corner }
        }
        // A plugin in a process of its own: a note why it isn't scaled.
        .overlay(alignment: .topTrailing) {
            if available, model.remoteAudioUnits.contains(slotID) {
                RemotePluginBadge()
            }
        }
    }

    /// A picture of the interface where it is shown, refreshed a few times a second (not
    /// operable); a click brings the real interface here.
    private var livePreview: some View {
        // A click anywhere on it brings the interface here.
        TimelineView(.periodic(from: .now, by: model.reduceGraphics ? 2 : 1)) { _ in
            Group {
                if let image = model.audioUnitInterfaceSnapshot(slotID, place: place) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: maxHeight)
                        .overlay(alignment: .bottom) { AUPreviewNotice() }
                } else {
                    VStack(spacing: 6) {
                        Text("The interface is shown in another place.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Show interface here") { model.claimAudioUnitInterface(slotID, place: place) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 70)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.claimAudioUnitInterface(slotID, place: place) }
            .help("Live preview of the interface shown in another place. Click to use it here.")
        }
    }

    private var embed: some View {
        AUInterfaceEmbed(unit: unit, slotID: slotID, place: place, model: model,
                         onSize: { size in
                             pluginSize = size
                             model.setAudioUnitInterfaceSize(size, for: slotID)
                         },
                         onAvailable: { available = $0 },
                         scaling: model.audioUnitScaling(slotID))
            // An interface moved between places: ask again.
            .id(model.auInterfaceRevision)
    }
}

/// The notice on an Audio Unit's live preview: it isn't the real interface, a click brings it.
struct AUPreviewNotice: View {
    var body: some View {
        Label("Preview – click to use the interface here", systemImage: "hand.tap.fill")
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.accentColor.opacity(0.9)))
            .shadow(radius: 3)
            .padding(10)
    }
}

private struct AUInterfaceEmbed: NSViewRepresentable {
    let unit: AUAudioUnit
    let slotID: UUID
    let place: String
    let model: RouterModel
    let onSize: (CGSize) -> Void
    let onAvailable: (Bool) -> Void
    var scaling: AUScaling = .automatic

    final class Coordinator {
        var viewController: NSViewController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AUWindowContentView {
        let content = AUWindowContentView(slotID: slotID, model: model, showStrips: false)
        content.scaling = scaling
        let report = onSize
        let available = onAvailable
        model.audioUnitInterface(slotID, unit: unit, place: place) { [weak content] controller in
            // Never inside the SwiftUI update that creates this view (a kept interface comes back at once).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let content else { return }
                    guard let controller else {
                        available(false)
                        return
                    }
                    context.coordinator.viewController = controller
                    let view = controller.view
                    var size = controller.preferredContentSize
                    if size.width < 50 || size.height < 50 { size = view.frame.size }
                    if size.width < 50 || size.height < 50 { size = view.fittingSize }
                    if size.width < 50 || size.height < 50 { size = NSSize(width: 480, height: 300) }
                    content.pluginSize = size
                    content.pluginView = view
                    available(true)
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

    func updateNSView(_ view: AUWindowContentView, context: Context) {
        view.scaling = scaling
    }

    /// Gone (the interface moved elsewhere, the place closed): lets go of the interface, so the
    /// unit can close it and give out a new one.
    static func dismantleNSView(_ view: AUWindowContentView, coordinator: Coordinator) {
        view.onPluginResize = nil
        view.pluginView = nil
        coordinator.viewController = nil
    }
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

/// A small note on a plugin that runs in a process of its own (shown at its own size).
struct RemotePluginBadge: View {
    var body: some View {
        Image(systemName: "info.circle.fill")
            .font(.caption)
            .foregroundStyle(.white, Color.orange)
            .padding(4)
            .help(RouterModel.remoteAudioUnitNote)
    }
}
