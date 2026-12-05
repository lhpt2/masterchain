import AppKit
import MasterChainCore
import SwiftUI
#if AUDIO_UNITS
    import AVFoundation
#endif

// The plugin browser (not built in the Minimal version, which has only the 10-band EQ).
// Audio Units only in the Full version (AUDIO_UNITS); elsewhere their list stays empty.

/// What the plugin browser picked.
enum PluginChoice {
    case eq
    case jsfx(path: String)
    case audioUnit(AUComponent)
    /// A CLAP effect, by its plugin ID.
    case clap(id: String, name: String)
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
    @Environment(RouterModel.self) private var model
    let mode: JSFXBrowserMode
    let onPick: (PluginChoice) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @State private var category: BrowserCategory = .all
    @State private var selected: String?
    @State private var showFolders = false
    @State private var allAudioUnits: [AUComponent] = []
    /// The installed CLAP effects (id, name, vendor, path), read when the browser opens.
    @State private var clapEffects: [(id: String, name: String, vendor: String, path: String)] = []
    /// Favorites (rows' IDs, any format), kept.
    @State private var favorites: [String] = UserDefaults.standard.stringArray(forKey: Keys.pluginFavorites) ?? []
    #if AUDIO_UNITS
        /// Hide the Audio Units macOS brings along (AUDelay, AUReverb, …).
        @AppStorage(Keys.hideAppleAudioUnits) private var hideAppleAudioUnits = false
    #else
        private let hideAppleAudioUnits = false
    #endif

    private var audioUnits: [AUComponent] {
        hideAppleAudioUnits ? allAudioUnits.filter { !Self.isApple($0) } : allAudioUnits
    }

    private static func isApple(_ unit: AUComponent) -> Bool {
        unit.manufacturer == 0x6170_706C /* 'appl' */ || unit.manufacturerName == "Apple"
    }

    /// JSFX catalog without the plugin types the user chose to hide.
    private var usable: [JSFXPluginEntry] {
        guard Features.jsfx else { return [] }
        return model.effectState.jsfxCatalog.filter { entry in
            !(model.effectState.hideNonAudioJSFX && !entry.isAudioEffect)
                && !(!Features.jsfxGraphics && model.effectState.hideGraphicsOnlyJSFX && entry.needsGraphics)
        }
    }

    /// The rows of the chosen category (favorites: of all plugins, the favorite ones).
    private var rows: [PluginRow] {
        guard category == .favorites else { return rows(in: category) }
        let favorites = Set(favorites)
        return rows(in: .all).filter { favorites.contains($0.id) }
    }

    private func toggleFavorite(_ id: String) {
        if favorites.contains(id) {
            favorites.removeAll { $0 == id }
        } else {
            favorites.append(id)
        }
        UserDefaults.standard.set(favorites, forKey: Keys.pluginFavorites)
    }

    private func rows(in category: BrowserCategory) -> [PluginRow] {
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
        let jsfx: [JSFXPluginEntry] = switch category {
        case .all, .jsfxAll: usable
        case let .tag(tag): usable.filter { $0.categories.contains(tag) }
        case .untagged: usable.filter(\.tags.isEmpty)
        case let .folder(folder): usable.filter { $0.folder == folder }
        default: []
        }
        for entry in JSFXScanner.filter(jsfx, query: query) {
            var badges: [LocalizedStringKey] = []
            if Features.jsfxGraphics {
                if entry.hasGraphics {
                    badges.append("Graphics")
                }
            } else if entry.needsGraphics {
                badges.append("Graphics only")
            } else if entry.hasGraphics {
                badges.append("Graphics not shown")
            }
            if entry.isMIDIOnly {
                badges.append("MIDI only")
            }
            if entry.isInstrument {
                badges.append("Instrument")
            }
            result.append(PluginRow(id: "jsfx:" + entry.path, choice: .jsfx(path: entry.path), name: entry.name,
                                    detail: location(entry), format: "JS", badges: badges))
        }
        // Audio Units
        let units: [AUComponent] = switch category {
        case .all, .auAll: audioUnits
        case let .auManufacturer(m): audioUnits.filter { $0.manufacturerName == m }
        default: []
        }
        for unit in units where q.isEmpty || unit.name.lowercased().contains(q) || unit.manufacturerName.lowercased().contains(q) {
            result.append(PluginRow(id: "au:\(unit.type)-\(unit.subtype)-\(unit.manufacturer)", choice: .audioUnit(unit),
                                    name: unit.name, detail: unit.manufacturerName, format: "AU"))
        }
        // CLAP effects
        let claps: [(id: String, name: String, vendor: String, path: String)] = switch category {
        case .all, .clapAll: clapEffects
        case let .clapVendor(vendor): clapEffects.filter { $0.vendor == vendor }
        default: []
        }
        for effect in claps where q.isEmpty || effect.name.lowercased().contains(q) || effect.vendor.lowercased().contains(q) {
            result.append(PluginRow(id: "clap:" + effect.id, choice: .clap(id: effect.id, name: effect.name),
                                    name: effect.name, detail: effect.vendor, format: "CLAP"))
        }
        return result
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(mode == .add ? LocalizedStringKey("Add effect") : LocalizedStringKey("Replace effect")).font(.headline)
                Spacer()
                if model.effectState.isScanningJSFX {
                    ProgressView().controlSize(.small)
                }
                Button { reloadAll() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Look for plugins again (JSFX folders, Audio Units, CLAP effects – e.g. after installing one)")
            }

            TextField("Search by name, manufacturer, folder or tag", text: $query)
                .textFieldStyle(.roundedBorder)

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
                                        Spacer(minLength: 0)
                                        // Favorite: a click on the star.
                                        Button { toggleFavorite(row.id) } label: {
                                            Image(systemName: favorites.contains(row.id) ? "star.fill" : "star")
                                                .foregroundStyle(favorites.contains(row.id) ? Color.yellow : Color.secondary.opacity(0.5))
                                        }
                                        .buttonStyle(.borderless)
                                        .help(favorites.contains(row.id) ? "Remove from favorites" : "Add to favorites")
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
                    .contextMenu(forSelectionType: String.self, menu: { ids in
                        if let id = ids.first {
                            Button(favorites.contains(id) ? "Remove from favorites" : "Add to favorites") { toggleFavorite(id) }
                        }
                    }, primaryAction: { ids in
                        if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                            onPick(row.choice)
                        }
                    })
                    Text("\(rows.count) plugins")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #if CLAP
                        // Where CLAP effects were looked for, when the CLAP list is empty.
                        if clapEffects.isEmpty, [.all, .clapAll].contains(category) {
                            Text(String(localized: "No CLAP effects found in: \(CLAPHost.searchPaths().joined(separator: ", "))"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .help("Only CLAP audio effects are listed (feature “audio-effect”); instruments and note effects aren't.")
                        }
                    #endif
                }
            }

            if Features.jsfx || Features.audioUnits {
                HStack(spacing: 16) {
                    #if AUDIO_UNITS
                        Toggle("Hide Apple's Audio Units", isOn: $hideAppleAudioUnits)
                            .help("Hides the Audio Units that come with macOS (AUDelay, AUReverb, …)")
                    #endif
                    if Features.jsfx, !Features.jsfxGraphics {
                        Toggle("Hide plugins that need graphics", isOn: Bindable(model.effectState).hideGraphicsOnlyJSFX)
                            .help("Plugins with their own graphics but no sliders can't be operated in this version of MasterChain.")
                    }
                    if Features.jsfx {
                        Toggle("Only audio effects", isOn: Bindable(model.effectState).hideNonAudioJSFX)
                            .help("Hides plugins that don't process the incoming audio: MIDI tools, synths, samplers and generators.")
                    }
                }
                .toggleStyle(.checkbox)
                .font(.callout)
            }
            if Features.jsfx {
                DisclosureGroup("JSFX search folders", isExpanded: $showFolders) {
                    folderList
                }
            }

            HStack {
                if Features.jsfx {
                    Button("Other JSFX file…") {
                        if let path = model.chooseJSFXFileManually() {
                            onPick(.jsfx(path: path))
                        }
                    }
                }
                #if CLAP
                    Button("Show CLAP folder") { model.revealCLAPFolder() }
                        .help("Opens ~/Library/Audio/Plug-Ins/CLAP – put CLAP plugins (.clap) there (more folders: Settings → Effects).")
                #endif
                #if AUDIO_UNITS
                    Button("Show AU folder") { model.revealAudioUnitFolder() }
                        .help("Opens ~/Library/Audio/Plug-Ins/Components – put AUv2 plugins (.component) there (more folders: Settings → Effects). AUv3 plugins come with their app.")
                #endif
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button(mode == .add ? LocalizedStringKey("Add") : LocalizedStringKey("Choose")) {
                    if let selected, let row = rows.first(where: { $0.id == selected }) {
                        onPick(row.choice)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil)
            }
        }
        .padding(16)
        .frame(width: 720, height: 600)
        .onAppear {
            #if AUDIO_UNITS
                allAudioUnits = model.availableAudioUnits()
            #endif
            loadCLAP(rescan: false)
            if Features.jsfx, model.effectState.jsfxCatalog.isEmpty {
                showFolders = true
            }
        }
        .onChange(of: model.effectState.jsfxCatalog) {
            // The chosen category may be gone after a rescan.
            if rows.isEmpty {
                category = .all
            }
        }
        #if AUDIO_UNITS
        // macOS registered or removed Audio Units (e.g. a plugin was installed): list them again.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioUnitComponentManager.registrationsChangedNotification)) { _ in
            allAudioUnits = model.availableAudioUnits()
        }
        #endif
    }

    /// Categories like REAPER's FX browser: all, by format, JSFX tags and folders, AU makers.
    private var categoryList: some View {
        let tags = JSFXScanner.categories(of: usable)
        let folders = JSFXScanner.folders(of: usable)
        let untagged = usable.filter(\.tags.isEmpty).count
        let makers = Dictionary(grouping: audioUnits, by: \.manufacturerName)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return List(selection: Binding(get: { category }, set: {
            if let c = $0 {
                category = c
            }
        })) {
            Label("Favorites (\(favorites.count))", systemImage: "star.fill").tag(BrowserCategory.favorites)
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
            #if AUDIO_UNITS
                Section("AU") {
                    Text("All AU (\(audioUnits.count))").tag(BrowserCategory.auAll)
                    ForEach(makers, id: \.name) { maker in
                        Text("\(maker.name) (\(maker.count))").tag(BrowserCategory.auManufacturer(maker.name))
                    }
                }
            #endif
            #if CLAP
                Section("CLAP") {
                    Text("All CLAP (\(clapEffects.count))").tag(BrowserCategory.clapAll)
                    ForEach(clapVendors, id: \.name) { vendor in
                        Text("\(vendor.name) (\(vendor.count))").tag(BrowserCategory.clapVendor(vendor.name))
                    }
                }
            #endif
        }
        .listStyle(.sidebar)
    }

    /// The CLAP effects' vendors, with how many effects each.
    private var clapVendors: [(name: String, count: Int)] {
        Dictionary(grouping: clapEffects, by: \.vendor)
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Reads the installed CLAP effects (again, with `rescan`).
    private func loadCLAP(rescan: Bool) {
        #if CLAP
            clapEffects = model.availableCLAPEffects(rescan: rescan).map { (id: $0.id, name: $0.name, vendor: $0.vendor, path: $0.path) }
        #endif
    }

    /// Looks for plugins again: the JSFX folders, the Audio Units, the CLAP effects.
    private func reloadAll() {
        if Features.jsfx {
            model.rescanJSFX()
        }
        loadCLAP(rescan: true)
        #if AUDIO_UNITS
            model.registerExtraAudioUnits()
            allAudioUnits = model.availableAudioUnits()
        #endif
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
