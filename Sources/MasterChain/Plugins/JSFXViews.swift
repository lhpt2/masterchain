import AppKit
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

// The JSFX plugins' views: editor, slider controls, presets menu
// (not built in the Minimal version).

/// Lists the JSFX plugins found in the search folders, with search and folder settings.
/// Presets like in REAPER: the plugin's own (factory) presets and your saved ones.
struct JSFXPresetsMenu: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID
    let pair: Int
    var compact = false

    var body: some View {
        let presets: (factory: [JSFXPreset], user: [JSFXPreset]) = model.jsfxPresets(slotID)
        return Menu {
            if presets.factory.isEmpty, presets.user.isEmpty {
                Text("No presets yet")
            }
            if !presets.user.isEmpty {
                Section("Your presets") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.applyJSFXPreset(preset, slot: slotID, in: pair) }
                    }
                }
            }
            if !presets.factory.isEmpty {
                Section("Factory presets") {
                    ForEach(presets.factory) { preset in
                        Button(preset.name) { model.applyJSFXPreset(preset, slot: slotID, in: pair) }
                    }
                }
            }
            Divider()
            Button("Save preset…") { model.saveJSFXPreset(slot: slotID, in: pair) }
            if !presets.user.isEmpty {
                Menu("Delete preset") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.deleteJSFXPreset(preset, slot: slotID) }
                    }
                }
            }
            Button("Reset to defaults") { model.resetJSFXSliders(slot: slotID, in: pair) }
            Divider()
            if let path = model.chain(for: pair).first(where: { $0.id == slotID })?.jsfxPath {
                Button("Import preset library…") { model.importPresetLibrary(forPlugin: path) }
                Button("Export preset library…") { model.exportPresetLibrary(forPlugin: path) }
                    .disabled(presets.user.isEmpty)
            }
            Button("Show presets folder") { model.revealPresetsFolder() }
        } label: {
            if compact {
                Image(systemName: "list.bullet.rectangle")
            } else {
                Text("Plugin presets")
            }
        }
        .fixedSize()
        .help("Presets")
    }
}

/// Settings of a JSFX plugin: file, status and one control per slider.
struct JSFXEditor: View {
    @Environment(RouterModel.self) private var model
    /// Height of the effects window's detail area: the plugin graphics fill its width, up to
    /// this height minus room for the header (and gain staging), so they scale with the window.
    @Environment(\.effectsDetailHeight) private var detailHeight
    /// For plugins with graphics and sliders: the graphics, the sliders, or both (the same
    /// choice for every plugin in the effects window).
    @AppStorage(Keys.effectsDetailMode) private var mode: RackInterfaceMode = .interface
    @AppStorage(Keys.effectsControlsCollapsed) private var controlsCollapsed = false
    let slotID: UUID
    let pair: Int
    let path: String
    let values: [Int: Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = model.effectState.jsfxErrors[slotID] {
                JSFXLoadErrorNote(error: error)
            } else if let info = model.jsfxInfo(slotID) {
                #if JSFX && !MINIMAL
                    let hasSliders = info.sliders.contains(where: \.isVisible)
                    if info.hasGraphics, let renderer = model.graphicsRenderer(slotID) {
                        let shown = hasSliders ? mode : .interface
                        if shown.showsInterface {
                            JSFXGraphicsPanel(renderer: renderer,
                                              maxHeight: max(160, detailHeight - (model.effectState.showGainStaging ? 220 : 100)) * (shown == .both && !controlsCollapsed ? 0.6 : 1))
                        }
                        if shown == .controls {
                            sliders(info)
                        } else if shown == .both {
                            CollapsibleControls { sliders(info) }
                        }
                    } else {
                        sliders(info)
                    }
                #else
                    sliders(info)
                #endif
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let info = model.jsfxInfo(slotID) {
                    Text(info.name).font(.headline)
                    if !info.author.isEmpty {
                        Text(info.author).foregroundStyle(.secondary)
                    }
                } else {
                    Text(URL(fileURLWithPath: path).lastPathComponent).font(.headline)
                }
                Spacer()
                if let info = model.jsfxInfo(slotID) {
                    ABButton(slotID: slotID)
                    JSFXPresetsMenu(slotID: slotID, pair: pair)
                    #if JSFX && !MINIMAL
                        if info.hasGraphics, info.sliders.contains(where: \.isVisible) {
                            PluginDetailModePicker(mode: $mode)
                        }
                    #else
                        let _ = info
                    #endif
                }
                if model.jsfxInfo(slotID)?.hasGraphics == true {
                    Button("Open in window") { model.openJSFXGraphics(slotID) }
                        .help("Show the plugin's own user interface in a separate, resizable window")
                }
                PluginReloadButton(slotID: slotID)
                PluginRevealButton(slotID: slotID)
            }
            Text(path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func sliders(_ info: JSFXInfo) -> some View {
        let visible = info.sliders.filter(\.isVisible)
        if visible.isEmpty {
            Text("This plugin has no adjustable sliders.")
                .foregroundStyle(.secondary)
        } else {
            ScrollView {
                JSFXSliderControls(slotID: slotID, pair: pair, sliders: visible, values: values, compact: false)
                    .padding(.trailing, 8)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: visible.count <= 10)

            HStack {
                Spacer()
                Button("Reset to defaults") { model.resetJSFXSliders(slot: slotID, in: pair) }
            }
        }
    }
}

/// One control per JSFX slider: a slider for numbers, a menu for choices.
/// Used in the effects editor and, `compact`, in the rack.
struct JSFXSliderControls: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID
    let pair: Int
    let sliders: [JSFXSlider]
    let values: [Int: Double]
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            ForEach(sliders) { slider in
                row(slider)
            }
        }
    }

    private func row(_ slider: JSFXSlider) -> some View {
        let value = values[slider.index] ?? slider.defaultValue
        let set: (Double) -> Void = { model.setJSFXSlider(slider.index, to: slider.constrain($0), slot: slotID, in: pair) }
        return HStack(spacing: compact ? 6 : 10) {
            Text(slider.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: compact ? 110 : 170, alignment: .leading)
                .help(slider.name)

            if !slider.choices.isEmpty {
                Picker("", selection: Binding(
                    get: { Int(value.rounded()) },
                    set: { set(Double($0)) },
                )) {
                    ForEach(Array(slider.choices.enumerated()), id: \.offset) { i, name in
                        Text(name).tag(Int(slider.min) + i)
                    }
                }
                .labelsHidden()
            } else if slider.min != slider.max {
                Slider(value: Binding(get: { value }, set: set),
                       in: Swift.min(slider.min, slider.max) ... Swift.max(slider.min, slider.max))
                    .accessibilityLabel(Text(verbatim: slider.name))
                    .accessibilityValue(Text(format(value, step: slider.step)))
                Text(format(value, step: slider.step))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 56 : 70, alignment: .trailing)
            } else {
                Text(format(value, step: slider.step)).foregroundStyle(.secondary)
            }
        }
        .font(compact ? .callout : .body)
        .controlSize(compact ? .small : .regular)
        .contextMenu {
            Button("Reset to default") { set(slider.defaultValue) }
        }
    }

    private func format(_ value: Double, step: Double) -> String {
        // Show as many decimals as the step size needs (e.g. step 0.01 → 2 decimals).
        let decimals = step > 0 ? max(0, min(4, Int((-log10(step)).rounded(.up)))) : 2
        return String(format: "%.\(decimals)f", value)
    }
}

/// A JSFX that could not be loaded: why (the compiler's message).
private struct JSFXLoadErrorNote: View {
    let error: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("The plugin could not be loaded. Audio passes through unchanged.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            ScrollView {
                Text(error)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
        }
    }
}
