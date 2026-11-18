import Combine
import AppKit
import AVFoundation
import MasterChainCore
import SwiftUI

/// Opens the effects editor in a regular window (the menu bar popover is too small for it).
@MainActor
final class EffectsWindowController {
    private unowned let model: RouterModel
    private var window: NSWindow?
    private let selection = EffectsSelection()
    private var tintObservers: [AnyCancellable] = []

    init(model: RouterModel) {
        self.model = model
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() {
        window?.orderOut(nil)
    }

    func show(pair: Int?, slot: UUID?) {
        if let pair { selection.pair = pair }
        if let slot { selection.slotID = slot }
        if window == nil {
            let view = EffectsEditorView(selection: selection).environmentObject(model)
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Effects")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 960, height: 680))
            window.setFrameAutosaveName("MasterChainEffects")
            window.isReleasedWhenClosed = false
            window.center()
            // Gain staging in the title bar, like the rack and plugin windows.
            let bar = NSHostingView(rootView: EffectsTitleBarAccessory().environmentObject(model))
            bar.frame.size = bar.fittingSize
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = bar
            accessory.layoutAttribute = .trailing
            window.addTitlebarAccessoryViewController(accessory)
            self.window = window
            // Tinted in the color of the selected pair (when color coding is on).
            for publisher in [model.objectWillChange.eraseToAnyPublisher(), selection.objectWillChange.eraseToAnyPublisher()] {
                tintObservers.append(publisher.sink { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateTint() } }
                })
            }
            updateTint()
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func updateTint() {
        guard let window else { return }
        PairWindowTint.apply(model.pairColor(selection.pair), to: window, style: .titleBarOnly, widget: false)
    }
}

/// Effects window title bar: the gain staging toggle (same button as in the rack).
private struct EffectsTitleBarAccessory: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Toggle(isOn: $model.showGainStaging) {
            Image(systemName: "gauge.with.needle")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .help("Show input/output gain and level meters for each effect")
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// Which pair and which slot the editor shows.
@MainActor
final class EffectsSelection: ObservableObject {
    @Published var pair = 0
    @Published var slotID: UUID?
    /// Open plugin browser, if any.
    @Published var jsfxBrowser: JSFXBrowserMode?
}

/// Category filter of the plugin browser.
enum BrowserCategory: Hashable {
    case all
    case builtIn
    case jsfxAll
    case tag(String)
    case untagged
    case folder(String)
    case auAll
    case auManufacturer(String)
}

/// What the plugin browser is used for.
enum JSFXBrowserMode: Identifiable, Equatable {
    case add
    case replace(slotID: UUID)

    var id: String {
        switch self {
        case .add: return "add"
        case .replace(let slotID): return slotID.uuidString
        }
    }
}

/// Chain editor for one output pair, plus the settings of the selected effect.
struct EffectsEditorView: View {
    @EnvironmentObject private var model: RouterModel
    @ObservedObject var selection: EffectsSelection

    private var chain: [EffectSlot] { model.chain(for: selection.pair) }
    private var selectedSlot: EffectSlot? { chain.first { $0.id == selection.slotID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.pairCount == 0 {
                Text("Select an output device first.")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                pairPicker
                // Like REAPER's FX window: the chain on the left, the selected effect on the right.
                HStack(alignment: .top, spacing: 0) {
                    sidebar
                        .frame(width: 260)
                        .frame(maxHeight: .infinity, alignment: .top)
                    Divider()
                    // The detail's size goes to the plugin graphics, which scale with the window.
                    // Its width leaves room for a scroll bar, so one appearing can't shrink the
                    // graphics (and make itself disappear again, in a loop).
                    GeometryReader { geo in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) { detail }
                                .padding(.leading, 16)
                                .padding(.trailing, 4)
                                .frame(width: max(geo.size.width - RackView.scrollerReserve, 200), alignment: .topLeading)
                        }
                        .environment(\.effectsDetailHeight, geo.size.height)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: fixSelection)
        .onChange(of: selection.pair) { fixSelection() }
        .onChange(of: model.pairEffects) { fixSelection() }
        .onChange(of: model.routes) { fixSelection() }
        .sheet(item: $selection.jsfxBrowser) { mode in
            PluginBrowser(mode: mode) { choice in
                pick(choice, mode: mode)
            } onCancel: {
                selection.jsfxBrowser = nil
            }
            .environmentObject(model)
        }
    }

    private func pick(_ choice: PluginChoice, mode: JSFXBrowserMode) {
        selection.jsfxBrowser = nil
        let pair = selection.pair
        switch (mode, choice) {
        case (.add, .eq):
            if let id = model.addEQ(to: pair) { selection.slotID = id }
        case (.add, .jsfx(let path)):
            if let id = model.addJSFX(path: path, to: pair) { selection.slotID = id }
        case (.add, .audioUnit(let component)):
            if let id = model.addAudioUnit(component, to: pair) { selection.slotID = id }
        case (.replace(let slotID), .eq):
            model.replaceWithEQ(slotID, in: pair)
        case (.replace(let slotID), .jsfx(let path)):
            model.replaceJSFX(slotID, in: pair, path: path)
        case (.replace(let slotID), .audioUnit(let component)):
            model.replaceWithAudioUnit(slotID, in: pair, component: component)
        }
    }

    private func fixSelection() {
        let active = model.chainPairs
        if !active.contains(selection.pair), let first = active.first { selection.pair = first }
        if selectedSlot == nil { selection.slotID = chain.first?.id }
    }

    // MARK: Pair and chain

    private var pairPicker: some View {
        HStack {
            Picker("Output pair", selection: $selection.pair) {
                ForEach(model.chainPairs, id: \.self) { pair in
                    Text(model.pairLabel(pair)).tag(pair)
                }
            }
            .pickerStyle(.segmented)
            PairColorDot(pair: selection.pair)
            Toggle("Bypass chain", isOn: Binding(
                get: { model.isChainBypassed(selection.pair) },
                set: { model.setChainBypassed($0, for: selection.pair) }
            ))
            .toggleStyle(.checkbox)
            .fixedSize()
            AutoGainToggle(pair: selection.pair)
        }
    }

    /// The chain, top to bottom, with buttons to add, remove and reorder effects.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chain").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ChainsMenu(pair: selection.pair)
            }

            ScrollView {
                VStack(spacing: 3) {
                    if chain.isEmpty {
                        Text("No effects on this pair.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    ForEach(Array(chain.enumerated()), id: \.element.id) { index, slot in
                        slotRow(slot, index: index)
                    }
                }
                .padding(.trailing, 4)
            }
            // Double-click the empty space (below the effects) to add one.
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if chain.count < EffectChain.maxSlotsPerPair { selection.jsfxBrowser = .add }
                    }
            )
            .help("Double-click the empty space to add an effect")

            Text("Signal flow: routing → effects (top to bottom) → volume")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 8) {
                // Like REAPER: one button, the browser lists every kind of effect.
                Button { selection.jsfxBrowser = .add } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                .disabled(chain.count >= EffectChain.maxSlotsPerPair)
                .help("Add effect")

                Button { if let id = selection.slotID { model.removeSlot(id, from: selection.pair) } } label: {
                    Image(systemName: "minus")
                }
                .disabled(selectedSlot == nil)
                .help("Remove from chain")

                Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(selectedIndex.map { $0 == 0 } ?? true)
                    .help("Move up")
                Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(selectedIndex.map { $0 >= chain.count - 1 } ?? true)
                    .help("Move down")
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(.trailing, 12)
    }

    private var selectedIndex: Int? { chain.firstIndex { $0.id == selection.slotID } }

    private func move(by offset: Int) {
        if let id = selection.slotID { model.moveSlot(id, in: selection.pair, by: offset) }
    }

    private func slotRow(_ slot: EffectSlot, index: Int) -> some View {
        let pair = selection.pair
        let isSelected = slot.id == selection.slotID
        let failed = model.jsfxErrors[slot.id] != nil
        return HStack(spacing: 6) {
            PairColorBar(pair: pair)
            EffectPowerButton(pair: pair, slot: slot)

            Image(systemName: failed ? "exclamationmark.triangle.fill" : slot.eqProfileID != nil ? "slider.vertical.3" : "puzzlepiece.extension")
                .foregroundStyle(failed ? Color.orange : Color.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.slotName(slot))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.showGainStaging, !slot.bypassed {
                    EffectMeters(slotID: slot.id, compact: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5)
            .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear))
        .opacity(slot.bypassed ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { selection.slotID = slot.id }
        .contextMenu {
            Button("Move up") { model.moveSlot(slot.id, in: pair, by: -1) }
                .disabled(index == 0)
            Button("Move down") { model.moveSlot(slot.id, in: pair, by: 1) }
                .disabled(index == chain.count - 1)
            Divider()
            Button("Replace…") {
                selection.slotID = slot.id
                selection.jsfxBrowser = .replace(slotID: slot.id)
            }
            Divider()
            Button("Remove from chain") { model.removeSlot(slot.id, from: pair) }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let slot = selectedSlot, model.showGainStaging {
            GainStagingStrip(slot: slot, pair: selection.pair)
            Divider()
        }
        if let slot = selectedSlot {
            switch slot.kind {
            case .eq(let profileID):
                HStack {
                    Text("10-band EQ").font(.headline)
                    Spacer()
                    if model.eqProfile(profileID) != nil {
                        EQPresetsMenu(profileID: profileID)
                    }
                    Button("Open in window") { model.openJSFXGraphics(slot.id) }
                        .help("Show the EQ curve in its own window, with gain staging and band controls on request")
                }
                if model.eqProfile(profileID) != nil {
                    EQProfileEditor(profileID: profileID)
                }
            case .jsfx(let path, let sliders):
                JSFXEditor(slotID: slot.id, pair: selection.pair, path: path, values: sliders) {
                    selection.jsfxBrowser = .replace(slotID: slot.id)
                }
            case .audioUnit(let component, _):
                AUEditor(slotID: slot.id, component: component)
            }
        } else {
            Text("Select an effect to edit it.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }
}

/// Lists the JSFX plugins found in the search folders, with search and folder settings.
/// What the plugin browser picked.
enum PluginChoice {
    case eq
    case jsfx(path: String)
    case audioUnit(AUComponent)
}

/// One plugin in the browser's list.
private struct PluginRow: Identifiable {
    let id: String
    let choice: PluginChoice
    let name: String
    let detail: String
    let format: String
    var badges: [LocalizedStringKey] = []
}

/// Plugin browser like REAPER's: all formats in one list (the built-in EQ, JSFX plugins, Audio
/// Units), with categories on the left, search, and the JSFX folder settings.
struct PluginBrowser: View {
    @EnvironmentObject private var model: RouterModel
    let mode: JSFXBrowserMode
    let onPick: (PluginChoice) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var category: BrowserCategory = .all
    @State private var selected: String?
    @State private var showFolders = false
    @State private var allAudioUnits: [AUComponent] = []
    /// Hide the Audio Units macOS brings along (AUDelay, AUReverb, …).
    @AppStorage("hideAppleAudioUnits") private var hideAppleAudioUnits = false

    private var audioUnits: [AUComponent] {
        hideAppleAudioUnits ? allAudioUnits.filter { !Self.isApple($0) } : allAudioUnits
    }

    private static func isApple(_ unit: AUComponent) -> Bool {
        unit.manufacturer == 0x6170_706C /* 'appl' */ || unit.manufacturerName == "Apple"
    }

    /// JSFX catalog without the plugin types the user chose to hide.
    private var usable: [JSFXPluginEntry] {
        guard Features.jsfx else { return [] }
        return model.jsfxCatalog.filter { entry in
            !(model.hideNonAudioJSFX && !entry.isAudioEffect)
                && !(!Features.jsfxGraphics && model.hideGraphicsOnlyJSFX && entry.needsGraphics)
        }
    }

    private var rows: [PluginRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var result: [PluginRow] = []
        // Built-in
        if [.all, .builtIn].contains(category) {
            let name = String(localized: "10-band EQ")
            if q.isEmpty || name.lowercased().contains(q) {
                result.append(PluginRow(id: "builtin:eq", choice: .eq, name: name, detail: "MasterChain", format: "Built-in"))
            }
        }
        // JSFX
        let jsfx: [JSFXPluginEntry]
        switch category {
        case .all, .jsfxAll: jsfx = usable
        case .tag(let tag): jsfx = usable.filter { $0.categories.contains(tag) }
        case .untagged: jsfx = usable.filter { $0.tags.isEmpty }
        case .folder(let folder): jsfx = usable.filter { $0.folder == folder }
        default: jsfx = []
        }
        for entry in JSFXScanner.filter(jsfx, query: query) {
            var badges: [LocalizedStringKey] = []
            if Features.jsfxGraphics {
                if entry.hasGraphics { badges.append("Graphics") }
            } else if entry.needsGraphics {
                badges.append("Graphics only")
            } else if entry.hasGraphics {
                badges.append("Graphics not shown")
            }
            if entry.isMIDIOnly { badges.append("MIDI only") }
            if entry.isInstrument { badges.append("Instrument") }
            result.append(PluginRow(id: "jsfx:" + entry.path, choice: .jsfx(path: entry.path), name: entry.name,
                                    detail: location(entry), format: "JS", badges: badges))
        }
        // Audio Units
        let units: [AUComponent]
        switch category {
        case .all, .auAll: units = audioUnits
        case .auManufacturer(let m): units = audioUnits.filter { $0.manufacturerName == m }
        default: units = []
        }
        for unit in units where q.isEmpty || unit.name.lowercased().contains(q) || unit.manufacturerName.lowercased().contains(q) {
            result.append(PluginRow(id: "au:\(unit.type)-\(unit.subtype)-\(unit.manufacturer)", choice: .audioUnit(unit),
                                    name: unit.name, detail: unit.manufacturerName, format: "AU"))
        }
        return result
    }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(mode == .add ? LocalizedStringKey("Add effect") : LocalizedStringKey("Replace effect")).font(.headline)
                Spacer()
                if model.isScanningJSFX { ProgressView().controlSize(.small) }
                if Features.jsfx {
                    Button { model.rescanJSFX() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Search the folders again")
                }
            }

            TextField("Search by name, manufacturer, folder or tag", text: $query)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 12) {
                Text("Audio Units:").font(.callout).foregroundStyle(.secondary)
                Toggle("Hide Apple's effects", isOn: $hideAppleAudioUnits)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .help("Hides the Audio Units that come with macOS (AUDelay, AUReverb, …)")
                Spacer()
                Button("Reload") { allAudioUnits = model.availableAudioUnits() }
                    .help("Read the installed Audio Units again (e.g. after installing a plugin)")
                Button("Show AU folder") { model.revealAudioUnitFolder() }
                    .help("Opens ~/Library/Audio/Plug-Ins/Components – put AUv2 plugins (.component) there. AUv3 plugins come with their app.")
            }
            .controlSize(.small)

            HStack(alignment: .top, spacing: 10) {
                categoryList
                    .frame(width: 170)
                VStack(alignment: .leading, spacing: 6) {
                    List(selection: $selected) {
                        ForEach(rows) { row in
                            HStack(spacing: 8) {
                                Text(row.format)
                                    .font(.caption2.weight(.semibold).monospaced())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 26, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(row.name)
                                        ForEach(Array(row.badges.enumerated()), id: \.offset) { badge($0.element) }
                                    }
                                    Text(row.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            .tag(row.id)
                        }
                    }
                    // Double-click (or Return) picks the plugin.
                    .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { ids in
                        if let id = ids.first, let row = rows.first(where: { $0.id == id }) { onPick(row.choice) }
                    })
                    Text("\(rows.count) plugins")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if Features.jsfx {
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

                DisclosureGroup("JSFX search folders", isExpanded: $showFolders) {
                    folderList
                }
            }


            HStack {
                if Features.jsfx {
                    Button("Other JSFX file…") {
                        if let path = model.chooseJSFXFileManually() { onPick(.jsfx(path: path)) }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(mode == .add ? LocalizedStringKey("Add") : LocalizedStringKey("Choose")) {
                    if let selected, let row = rows.first(where: { $0.id == selected }) { onPick(row.choice) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
        }
        .padding(16)
        .frame(width: 720, height: 600)
        .onAppear {
            allAudioUnits = model.availableAudioUnits()
            if Features.jsfx, model.jsfxCatalog.isEmpty { showFolders = true }
        }
        .onChange(of: model.jsfxCatalog) {
            // The chosen category may be gone after a rescan.
            if rows.isEmpty { category = .all }
        }
        // macOS registered or removed Audio Units (e.g. a plugin was installed): list them again.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioUnitComponentManager.registrationsChangedNotification)) { _ in
            allAudioUnits = model.availableAudioUnits()
        }
    }

    /// Categories like REAPER's FX browser: all, by format, JSFX tags and folders, AU makers.
    private var categoryList: some View {
        let tags = JSFXScanner.categories(of: usable)
        let folders = JSFXScanner.folders(of: usable)
        let untagged = usable.filter { $0.tags.isEmpty }.count
        let makers = Dictionary(grouping: audioUnits, by: \.manufacturerName)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return List(selection: Binding(get: { category }, set: { if let c = $0 { category = c } })) {
            Text("All plugins").tag(BrowserCategory.all)
            Text("Built-in").tag(BrowserCategory.builtIn)
            if Features.jsfx {
                Section("JS") {
                    Text("All JS (\(usable.count))").tag(BrowserCategory.jsfxAll)
                    ForEach(tags, id: \.name) { tag in
                        Text("\(tag.name.capitalized) (\(tag.count))").tag(BrowserCategory.tag(tag.name))
                    }
                    if untagged > 0, !tags.isEmpty {
                        Text("Without tags (\(untagged))").tag(BrowserCategory.untagged)
                    }
                    if folders.count > 1 {
                        ForEach(folders, id: \.name) { folder in
                            Label("\(folder.name.isEmpty ? String(localized: "Top level") : folder.name) (\(folder.count))",
                                  systemImage: "folder")
                                .tag(BrowserCategory.folder(folder.name))
                        }
                    }
                }
            }
            Section("AU") {
                Text("All AU (\(audioUnits.count))").tag(BrowserCategory.auAll)
                ForEach(makers, id: \.name) { maker in
                    Text("\(maker.name) (\(maker.count))").tag(BrowserCategory.auManufacturer(maker.name))
                }
            }
        }
        .listStyle(.sidebar)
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

/// Saved chains, like REAPER's FX chains: save, load (replace or append), delete.
struct ChainsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    var compact = false

    var body: some View {
        let saved = model.savedChains()
        return Menu {
            Button("Save chain…") { model.saveChain(of: pair) }
                .disabled(model.chain(for: pair).isEmpty)
            Divider()
            if saved.isEmpty {
                Text("No saved chains")
            } else {
                Section("Load (replaces the chain)") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.loadChain(item.url, into: pair, append: false) }
                    }
                }
                Menu("Append to the chain") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.loadChain(item.url, into: pair, append: true) }
                    }
                }
                Menu("Delete") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.deleteChain(item.url) }
                    }
                }
            }
            Divider()
            // What this pair starts with when the app launches.
            Menu {
                Button {
                    model.setStartupChain(nil, for: pair)
                } label: {
                    if model.startupChain(for: pair) == nil {
                        Label("Restore last state", systemImage: "checkmark")
                    } else {
                        Text("Restore last state")
                    }
                }
                if !saved.isEmpty {
                    Section("Load a saved chain with all its settings") {
                        ForEach(saved, id: \.url) { item in
                            Button {
                                model.setStartupChain(item.url.lastPathComponent, for: pair)
                            } label: {
                                if model.startupChain(for: pair) == item.url.lastPathComponent {
                                    Label(item.name, systemImage: "checkmark")
                                } else {
                                    Text(item.name)
                                }
                            }
                        }
                    }
                }
            } label: {
                if let name = model.startupChainName(for: pair) {
                    Text("At launch: \(name)")
                } else {
                    Text("At launch: last state")
                }
            }
            Divider()
            Toggle("Save FX window positions with the chain", isOn: $model.saveWindowsWithChains)
            Toggle("Restore FX window positions when loading", isOn: $model.restoreWindowsWithChains)
            Toggle("Save and restore the rack window and plugin sizes in the rack", isOn: $model.rackWindowsWithChains)
            Divider()
            Button("Show chains folder") { model.revealChainsFolder() }
        } label: {
            if compact { Image(systemName: "square.stack.3d.up") } else { Text("Chains") }
        }
        .fixedSize()
        .help("Save or load effect chains")
    }
}


/// Presets like in REAPER: the plugin's own (factory) presets and your saved ones.
/// Presets of the 10-band EQ, like the JSFX plugins' menu (same RPL format): the built-in
/// curves as factory presets, your own, save and delete.
struct EQPresetsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    var compact = false

    var body: some View {
        let presets = model.eqPresets()
        return Menu {
            if !presets.user.isEmpty {
                Section("Your presets") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.applyEQPreset(preset, to: profileID) }
                    }
                }
            }
            Section("Factory presets") {
                ForEach(presets.factory) { preset in
                    Button(preset.name) { model.applyEQPreset(preset, to: profileID) }
                }
            }
            Divider()
            Button("Save preset…") { model.saveEQPreset(from: profileID) }
            if !presets.user.isEmpty {
                Menu("Delete preset") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.deleteEQPreset(preset) }
                    }
                }
            }
            Button("Reset all Q values") {
                model.updateEQProfile(profileID) { $0.qs = GraphicEQ.defaultQs }
            }
            Divider()
            Button("Show presets folder") { model.revealJSFXPresetsFolder() }
        } label: {
            if compact { Image(systemName: "list.bullet.rectangle") } else { Text("Presets") }
        }
        .fixedSize()
        .help("Presets")
    }
}

extension EQCurve {
    var localizedName: String {
        switch self {
        case .flat: String(localized: "Flat")
        case .bassBoost: String(localized: "Bass boost")
        case .trebleBoost: String(localized: "Treble boost")
        case .loudness: String(localized: "Loudness")
        case .vocal: String(localized: "Vocal")
        case .bassCut: String(localized: "Bass cut")
        }
    }
}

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

/// The bands of an EQ profile (gain fader and Q knob each) and the preamp.
/// Used in the effects editor and, `compact`, in the rack.
struct EQBandControls: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    var compact = false

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: compact ? 8 : 14) {
                bandSliders(profile)
                preamp(profile)
                    .controlSize(compact ? .small : .regular)
            }
        }
    }

    private func bandSliders(_ profile: EQProfile) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<GraphicEQ.bandCount, id: \.self) { band in
                VStack(spacing: compact ? 3 : 6) {
                    Text(dbText(profile.gains[band]))
                        .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                        .foregroundStyle(.secondary)
                        // Double-click the value to reset the band.
                        .onTapGesture(count: 2) {
                            model.updateEQProfile(profile.id) { $0.gains[band] = 0 }
                        }
                        .help("Double-click to reset")
                    VerticalSlider(value: Binding(
                        get: { profile.gains[band] },
                        set: { value in
                            // Snap to 0.5 dB, and to exactly 0 near the middle.
                            let snapped = abs(value) < 0.25 ? 0 : (value * 2).rounded() / 2
                            model.updateEQProfile(profile.id) { $0.gains[band] = snapped }
                        }
                    ), range: GraphicEQ.gainRange, tickMarks: 9)
                    .frame(width: compact ? 22 : 28, height: compact ? 90 : 160)
                    Text(frequencyText(GraphicEQ.frequencies[band]))
                        .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                    Knob(value: Binding(
                        get: { profile.qs[band] },
                        set: { q in
                            let rounded = (q * 100).rounded() / 100
                            model.updateEQProfile(profile.id) { $0.qs[band] = GraphicEQ.clampQ(rounded) }
                        }
                    ), range: GraphicEQ.qRange, defaultValue: GraphicEQ.q, logarithmic: true)
                    .help(qHelp(profile.qs[band]))
                    Text(String(format: "Q %.2f", profile.qs[band]))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func preamp(_ profile: EQProfile) -> some View {
        HStack {
            Text("Preamp").font(compact ? .caption : .body)
            Slider(value: Binding(
                get: { profile.preamp },
                set: { value in model.updateEQProfile(profile.id) { $0.preamp = (value * 2).rounded() / 2 } }
            ), in: GraphicEQ.gainRange)
            Text(dbText(profile.preamp))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: compact ? 52 : 60, alignment: .trailing)
                .font(compact ? .caption : .body)
            Button("Reset") {
                model.updateEQProfile(profile.id) {
                    $0.gains = EQCurve.flat.gains
                    $0.qs = GraphicEQ.defaultQs
                    $0.preamp = 0
                }
            }
        }
    }

    private func qHelp(_ q: Double) -> String {
        let octaves = String(format: "%.2f", GraphicEQ.bandwidthInOctaves(q: q))
        return String(localized: "Q (filter width): drag up for narrower, down for wider. Bandwidth \(octaves) octaves. Double-click to reset.")
    }

    private func dbText(_ db: Double) -> String {
        db == 0 ? "0 dB" : String(format: "%+.1f dB", db)
    }

    private func frequencyText(_ f: Double) -> String {
        f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }
}

/// Editor for one EQ's settings: curve, band sliders, preamp.
struct EQProfileEditor: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    /// Height of the EQ curve in the effects window.
    @AppStorage("effectsWindowCurveHeight") private var curveHeight: Double = 110

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 2) {
                    EQCurveView(profile: profile)
                        .frame(height: curveHeight)
                    HeightResizeBar(height: $curveHeight, range: 60...600, defaultHeight: 110)
                }
                EQBandControls(profileID: profile.id)
            }
        }
    }

}

/// Native vertical slider (`NSSlider` with `isVertical`). SwiftUI's `Slider` can't be
/// vertical, and a rotated one renders unreliably on macOS (e.g. without a knob).
struct VerticalSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Number of tick marks along the track (0 = none).
    var tickMarks = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.numberOfTickMarks = tickMarks
        slider.tickMarkPosition = .trailing
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if slider.doubleValue != value { slider.doubleValue = value }
    }

    final class Coordinator: NSObject {
        var parent: VerticalSlider
        init(_ parent: VerticalSlider) { self.parent = parent }

        @objc func changed(_ sender: NSSlider) {
            parent.value = sender.doubleValue
        }
    }
}

/// Small rotary knob: drag up/down to change the value, double-click to reset it.
/// With `logarithmic`, equal drag distances change the value by equal ratios (good for Q).
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var logarithmic = false

    @State private var dragStart: Double?

    var body: some View {
        let t = normalized(value)
        ZStack {
            Circle().fill(Color.secondary.opacity(0.15))
            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
            // Value arc over 270°, starting bottom left.
            Circle()
                .trim(from: 0, to: 0.75 * t)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(1.5)
            Capsule()
                .fill(Color.primary)
                .frame(width: 2, height: 7)
                .offset(y: -6)
                .rotationEffect(.degrees(-135 + 270 * t))
        }
        .frame(width: 26, height: 26)
        .contentShape(Circle())
        .onTapGesture(count: 2) { value = defaultValue }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = dragStart ?? t
                    dragStart = start
                    // 150 points of vertical drag cover the whole range.
                    value = denormalized(min(max(start - drag.translation.height / 150, 0), 1))
                }
                .onEnded { _ in dragStart = nil }
        )
    }

    private func normalized(_ v: Double) -> Double {
        let v = min(max(v, range.lowerBound), range.upperBound)
        if logarithmic {
            return log(v / range.lowerBound) / log(range.upperBound / range.lowerBound)
        }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denormalized(_ t: Double) -> Double {
        if logarithmic {
            return range.lowerBound * pow(range.upperBound / range.lowerBound, t)
        }
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// Frequency response of a profile, 20 Hz – 20 kHz on a log scale, ±12 dB.
struct EQCurveView: View {
    let profile: EQProfile
    private let sampleRate = 48_000.0
    /// On glass windows the curve keeps a solid backing, so it stays readable on any background.
    @AppStorage(WindowGlass.defaultsKey) private var glass = false

    var body: some View {
        Canvas { context, size in
            let range = GraphicEQ.gainRange.upperBound
            func y(_ db: Double) -> CGFloat { size.height * (0.5 - db / (2 * range)) }
            func x(_ f: Double) -> CGFloat { size.width * log10(f / 20) / log10(20_000 / 20) }

            // Grid: 0 dB and ±6 dB lines, band frequencies.
            for db in [-6.0, 0, 6] {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y(db)))
                line.addLine(to: CGPoint(x: size.width, y: y(db)))
                context.stroke(line, with: .color(.secondary.opacity(db == 0 ? 0.5 : 0.2)), lineWidth: 1)
            }
            for f in GraphicEQ.frequencies {
                var line = Path()
                line.move(to: CGPoint(x: x(f), y: 0))
                line.addLine(to: CGPoint(x: x(f), y: size.height))
                context.stroke(line, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
            }

            // Response curve (including preamp).
            let sections = GraphicEQ.sections(gains: profile.gains, qs: profile.qs, sampleRate: sampleRate)
            var curve = Path()
            let steps = 200
            for i in 0...steps {
                let f = 20 * pow(1000, Double(i) / Double(steps))
                let db = GraphicEQ.magnitudeDB(sections, at: f, sampleRate: sampleRate) + profile.preamp
                let point = CGPoint(x: x(f), y: y(min(max(db, -range), range)))
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .background {
            if glass { RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor).opacity(0.92)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// A thin grip below a view: drag up or down to change the view's height, double-click to
/// reset it.
struct HeightResizeBar: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    let defaultHeight: Double
    @State private var startHeight: Double?

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.35))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 10)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { height = defaultHeight }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startHeight ?? height
                        startHeight = start
                        height = min(max(start + drag.translation.height, range.lowerBound), range.upperBound).rounded()
                    }
                    .onEnded { _ in startHeight = nil }
            )
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .help(Text("Drag to change the height, double-click for the default height"))
    }
}

private struct EffectsDetailHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 400
}

extension EnvironmentValues {
    /// Height of the effects window's detail area (see `JSFXEditor`).
    var effectsDetailHeight: CGFloat {
        get { self[EffectsDetailHeightKey.self] }
        set { self[EffectsDetailHeightKey.self] = newValue }
    }
}
