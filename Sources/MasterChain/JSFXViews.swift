import AppKit
import MasterChainCore
import SwiftUI

// The JSFX plugins' views: browser, editor, slider controls, presets menu
// (not built in the Minimal version).

/// Lists the JSFX plugins found in the search folders, with search and folder settings.
struct JSFXBrowser: View {
    @EnvironmentObject private var model: RouterModel
    let mode: JSFXBrowserMode
    let onPick: (String) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var category: BrowserCategory = .all
    @State private var selected: String?
    @State private var showFolders = false

    /// Catalog without the plugin types the user chose to hide.
    private var usable: [JSFXPluginEntry] {
        // With graphics support, plugins with graphics are usable (their UI opens in a window);
        // without it, plugins that only have graphics (no sliders) can be hidden.
        model.jsfxCatalog.filter { entry in
            !(model.hideNonAudioJSFX && !entry.isAudioEffect)
                && !(!Features.jsfxGraphics && model.hideGraphicsOnlyJSFX && entry.needsGraphics)
        }
    }
    /// Usable plugins in the chosen category.
    private var inCategory: [JSFXPluginEntry] {
        switch category {
        case .all: return usable
        case .tag(let tag): return usable.filter { $0.categories.contains(tag) }
        case .untagged: return usable.filter { $0.tags.isEmpty }
        case .folder(let folder): return usable.filter { $0.folder == folder }
        }
    }
    private var entries: [JSFXPluginEntry] { JSFXScanner.filter(inCategory, query: query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(mode == .add ? LocalizedStringKey("Add JSFX plugin") : LocalizedStringKey("Choose JSFX plugin")).font(.headline)
                Spacer()
                if model.isScanningJSFX { ProgressView().controlSize(.small) }
                Button { model.rescanJSFX() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Search the folders again")
            }

            TextField("Search by name, folder or tag", text: $query)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 16) {
                categoryPicker
                Spacer()
            }

            HStack(spacing: 16) {
                if !Features.jsfxGraphics {
                    Toggle("Hide plugins that need graphics", isOn: $model.hideGraphicsOnlyJSFX)
                        .help("Plugins with their own graphics but no sliders can't be operated in this version of MasterChain.")
                }
                Toggle("Only audio effects", isOn: $model.hideNonAudioJSFX)
                    .help("Hides plugins that don't process the incoming audio: MIDI tools, synths, samplers and generators.")
            }
            .toggleStyle(.checkbox)
            .font(.callout)

            if model.jsfxCatalog.isEmpty, !model.isScanningJSFX {
                VStack(spacing: 6) {
                    Text("No JSFX plugins found in the search folders.")
                    Text("Add a folder below, or choose a file directly.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selected) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.name)
                                if Features.jsfxGraphics {
                                    if entry.hasGraphics { badge("Graphics") }
                                } else if entry.needsGraphics {
                                    badge("Graphics only")
                                } else if entry.hasGraphics {
                                    badge("Graphics not shown")
                                }
                                if entry.isMIDIOnly { badge("MIDI only") }
                                if entry.isInstrument { badge("Instrument") }
                            }
                            Text(location(entry))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .tag(entry.path)
                        .help(entry.path)
                    }
                }
                // Double-click (or Return) picks the plugin.
                .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { paths in
                    if let path = paths.first { onPick(path) }
                })
                let hidden = model.jsfxCatalog.count - usable.count
                Group {
                    if hidden > 0 {
                        Text("\(entries.count) of \(model.jsfxCatalog.count) plugins, \(hidden) hidden by filters")
                    } else {
                        Text("\(entries.count) of \(model.jsfxCatalog.count) plugins")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            DisclosureGroup("Search folders", isExpanded: $showFolders) {
                folderList
            }

            HStack {
                Button("Other file…") {
                    if let path = model.chooseJSFXFileManually() { onPick(path) }
                }
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(mode == .add ? LocalizedStringKey("Add") : LocalizedStringKey("Choose")) {
                    if let selected { onPick(selected) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
        }
        .padding(16)
        .frame(width: 540, height: 560)
        .onAppear {
            // Show the folder settings right away if nothing was found.
            if model.jsfxCatalog.isEmpty { showFolders = true }
        }
    }

    private var folderList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.jsfxFolders, id: \.self) { folder in
                let exists = FileManager.default.fileExists(atPath: folder)
                HStack {
                    Image(systemName: exists ? "folder" : "questionmark.folder")
                        .foregroundStyle(exists ? Color.primary : Color.orange)
                    Text(folder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder)
                    if !exists {
                        Text("not found").font(.caption).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button { model.removeJSFXFolder(folder) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove from search folders")
                }
            }
            HStack {
                Button("Add folder…") { model.addJSFXFolder() }
                if !model.jsfxFolders.contains(JSFXScanner.reaperEffectsFolder()) {
                    Button("Add REAPER folder") { model.addReaperJSFXFolder() }
                }
            }
            .controlSize(.small)
        }
        .padding(.top, 4)
    }

    /// Filter by the plugins' tags (from their `tags:` lines) or by folder.
    private var categoryPicker: some View {
        let tags = JSFXScanner.categories(of: usable)
        let folders = JSFXScanner.folders(of: usable)
        let untagged = usable.filter { $0.tags.isEmpty }.count
        return Picker("Category", selection: $category) {
            Text("All plugins (\(usable.count))").tag(BrowserCategory.all)
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags, id: \.name) { tag in
                        Text("\(tag.name.capitalized) (\(tag.count))").tag(BrowserCategory.tag(tag.name))
                    }
                    if untagged > 0 {
                        Text("Without tags (\(untagged))").tag(BrowserCategory.untagged)
                    }
                }
            }
            if folders.count > 1 {
                Section("Folders") {
                    ForEach(folders, id: \.name) { folder in
                        Text("\(folder.name.isEmpty ? String(localized: "Top level") : folder.name) (\(folder.count))")
                            .tag(BrowserCategory.folder(folder.name))
                    }
                }
            }
        }
        .fixedSize()
        .onChange(of: model.jsfxCatalog) {
            // The chosen category may be gone after a rescan.
            if inCategory.isEmpty { category = .all }
        }
    }

    private func badge(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.18)))
            .foregroundStyle(.secondary)
    }

    private func location(_ entry: JSFXPluginEntry) -> String {
        let file = (entry.path as NSString).lastPathComponent
        return entry.folder.isEmpty ? file : "\(entry.folder) · \(file)"
    }
}

/// Presets like in REAPER: the plugin's own (factory) presets and your saved ones.
struct JSFXPresetsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID
    let pair: Int
    var compact = false

    var body: some View {
        let presets = model.jsfxPresets(slotID)
        return Menu {
            if presets.factory.isEmpty && presets.user.isEmpty {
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
            Button("Show presets folder") { model.revealJSFXPresetsFolder() }
        } label: {
            if compact { Image(systemName: "list.bullet.rectangle") } else { Text("Plugin presets") }
        }
        .fixedSize()
        .help("Presets")
    }
}


/// Settings of a JSFX plugin: file, status and one control per slider.
struct JSFXEditor: View {
    @EnvironmentObject private var model: RouterModel
    /// Height of the effects window's detail area: the plugin graphics fill its width, up to
    /// this height minus room for the header (and gain staging), so they scale with the window.
    @Environment(\.effectsDetailHeight) private var detailHeight
    /// For plugins with graphics and sliders: show the graphics (or else the sliders).
    @AppStorage("jsfxEditorShowsInterface") private var showsInterface = true
    let slotID: UUID
    let pair: Int
    let path: String
    let values: [Int: Double]
    /// Opens the plugin browser to pick a different file.
    let onChooseFile: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = model.jsfxErrors[slotID] {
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
            } else if let info = model.jsfxInfo(slotID) {
                #if JSFX_GRAPHICS
                let hasSliders = info.sliders.contains(where: \.isVisible)
                if info.hasGraphics, let renderer = model.graphicsRenderer(slotID) {
                    if hasSliders {
                        Picker("", selection: $showsInterface) {
                            Text("Interface").tag(true)
                            Text("Controls").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .help("Show the plugin's own graphics or its sliders")
                    }
                    if showsInterface || !hasSliders {
                        JSFXGraphicsPanel(renderer: renderer,
                                          maxHeight: max(160, detailHeight - (model.showGainStaging ? 220 : 100)))
                    } else {
                        sliders(info)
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
                if model.jsfxInfo(slotID) != nil {
                    JSFXPresetsMenu(slotID: slotID, pair: pair)
                }
                if model.jsfxInfo(slotID)?.hasGraphics == true {
                    Button("Open in window") { model.openJSFXGraphics(slotID) }
                        .help("Show the plugin's own user interface in a separate, resizable window")
                }
                Button("Reload") { model.reloadJSFX(slotID) }
                    .help("Load the file again, e.g. after editing it")
                Button("Choose file…") { onChooseFile() }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Image(systemName: "folder")
                }
                .help("Show in Finder")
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
    @EnvironmentObject private var model: RouterModel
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
                    set: { set(Double($0)) }
                )) {
                    ForEach(Array(slider.choices.enumerated()), id: \.offset) { i, name in
                        Text(name).tag(Int(slider.min) + i)
                    }
                }
                .labelsHidden()
            } else if slider.min != slider.max {
                Slider(value: Binding(get: { value }, set: set),
                       in: Swift.min(slider.min, slider.max)...Swift.max(slider.min, slider.max))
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
