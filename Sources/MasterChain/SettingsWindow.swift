import AppKit
import Combine
import CoreAudio
import MasterChainCore
import SwiftUI

/// All settings in one window, by category (a sidebar, a search over them). Each setting stays
/// where it is too (menus, the mixer, the effects window …): both places change the same value.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Follows "Glass windows".
    private var glass: AnyCancellable?
    private weak var model: RouterModel?

    func show(model: RouterModel) {
        self.model = model
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView().environment(model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "MasterChain Settings")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 760, height: 520))
            window.setFrameAutosaveName("MasterChainSettings")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            glass = WindowGlass.follow(window, model: model)
            self.window = window
        }
        DockIcon.set(true, for: "settings")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Channel and interface changes of the combination: applied now, in one go.
        model?.applyEditedInterfaceCombination()
        DockIcon.set(false, for: "settings")
    }
}

/// The settings' categories, with words to find them by.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, audio, routing, mixer, effects, chains, racks, scenes, advanced

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .audio: "Audio"
        case .routing: "Routing & colors"
        case .mixer: "Mixer"
        case .effects: "Effects & plugins"
        case .chains: "Chains & presets"
        case .racks: "Windows"
        case .scenes: "Scenes"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .audio: "hifispeaker"
        case .routing: "point.3.connected.trianglepath.dotted"
        case .mixer: "slider.vertical.3"
        case .effects: "puzzlepiece.extension"
        case .chains: "square.stack.3d.up"
        case .racks: "rectangle.3.group"
        case .scenes: "square.stack"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    /// What its settings are about (English and German), for the search.
    var keywords: [String] {
        switch self {
        case .general: ["login", "launch", "start", "volume keys", "menu", "anmeldung", "start", "lautstärketasten", "menü"]
        case .audio: ["interface", "device", "output", "capture", "stereo mix", "main mix", "hauptmix", "masterchain devices", "audio", "gerät", "ausgabe", "aufnahme", "stereomix", "geräte", "latency", "latenz", "real-time", "echtzeit", "buffer", "puffer"]
        case .routing: ["routing", "color", "colour", "distinct", "outputs", "farbe", "farben", "ausgänge"]
        case .mixer: ["mixer", "fader", "strip", "width", "height", "plugin views", "idle", "breite", "höhe", "ansichten"]
        case .effects: ["jsfx", "audio unit", "plugin", "folder", "gain staging", "eq", "curve", "effekte", "ordner", "kurve"]
        case .chains: ["chain", "preset", "save", "load", "launch", "window", "kette", "presets", "sichern", "laden", "start", "fenster"]
        case .racks: ["rack", "window", "glass", "title bar", "graphics", "fenster", "glas", "titelleiste", "grafik"]
        case .scenes: ["scene", "layout", "display", "folder", "szene", "ordner", "anzeige"]
        case .advanced: ["diagnosis", "processes", "restart", "reset", "diagnose", "prozesse", "neustart", "zurücksetzen"]
        }
    }
}

struct SettingsView: View {
    @Environment(RouterModel.self) private var model
    @State private var selection: SettingsCategory? = .general
    @State private var search = ""

    private var query: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    /// The single settings the search finds (by their names, in the language shown).
    private var found: [SettingsEntry] {
        guard !query.isEmpty else { return [] }
        return SettingsEntry.all.filter { $0.title.lowercased().contains(query) }
    }

    private var shown: [SettingsCategory] {
        guard !query.isEmpty else { return SettingsCategory.allCases }
        let withSettings = Set(found.map(\.category))
        return SettingsCategory.allCases.filter { category in
            withSettings.contains(category) || category.rawValue.contains(query) || category.keywords.contains { $0.contains(query) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(shown, selection: $selection) { category in
                Label(category.title, systemImage: category.symbol).tag(category)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            Form {
                // Searching: the settings found, each with where it is (a click shows it).
                if !found.isEmpty {
                    Section("Found") {
                        ForEach(found) { entry in
                            Button {
                                selection = entry.category
                                search = ""
                            } label: {
                                HStack {
                                    Text(entry.title)
                                    Spacer()
                                    Text(entry.category.title).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                switch selection ?? shown.first ?? .general {
                case .general: GeneralSettings()
                case .audio: AudioSettings()
                case .routing: RoutingSettings()
                case .mixer: MixerSettings()
                case .effects: EffectsSettings()
                case .chains: ChainSettings()
                case .racks: RackSettings()
                case .scenes: SceneSettings()
                case .advanced: AdvancedSettings()
                }
            }
            .formStyle(.grouped)
        }
        .searchable(text: $search, placement: .sidebar, prompt: Text("Search settings"))
        .onChange(of: search) {
            if let selection, !shown.contains(selection) { self.selection = shown.first }
        }
        .frame(minWidth: 640, minHeight: 420)
    }
}

// MARK: Categories

private struct GeneralSettings: View {
    @Environment(RouterModel.self) private var model
    @State private var language = AppLanguage.current
    /// Bumped when the Dock's quit behavior is chosen (it is kept in the defaults, not the model).
    @State private var dockQuitRevision = 0
    /// The language MasterChain runs in now (a change takes effect at the next launch).
    private static let launchedLanguage = AppLanguage.current

    var body: some View {
        Section("General") {
            Toggle("Launch at login", isOn: Bindable(model).launchAtLogin)
            Toggle("Volume keys control MasterChain", isOn: Bindable(model).volumeKeysEnabled)
            Toggle("Volume keys also change outputs nothing plays to", isOn: Bindable(model).volumeKeysChangeIdleOutputs)
                .disabled(!model.volumeKeysEnabled)
                .help("Off: outputs nothing is routed to (no channel, no mix) keep their volume when the volume keys are pressed")
            Picker("Quit in the Dock", selection: Binding(get: { _ = dockQuitRevision; return DockQuitBehavior.current },
                                                            set: { DockQuitBehavior.current = $0; dockQuitRevision += 1 })) {
                ForEach(DockQuitBehavior.allCases) { Text($0.title).tag($0) }
            }
            .help("What \"Quit\" in the Dock (or ⌘Q in a window) does; the Quit button in the menu always quits")
            HStack {
                Toggle("Shortcut for the overview over everything", isOn: Bindable(model).overviewHotKeyEnabled)
                Spacer()
                ShortcutRecorder(shortcut: Bindable(model).overviewShortcut)
                    .disabled(!model.overviewHotKeyEnabled)
            }
            .help("The overview as an overlay above every window (like Spotlight), in any application; the shortcut or Esc hides it again, as does clicking another application. Click the shortcut to record another one.")
            Picker("Effects in the menu", selection: Bindable(model).menuEffectsMode) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
        }
        Section {
            Picker("This interface starts with", selection: Binding(
                get: { model.startupScene ?? "" },
                set: { model.setStartupScene($0.isEmpty ? nil : $0) }
            )) {
                Text("Last state").tag("")
                ForEach(model.savedScenes(), id: \.url) { scene in
                    Text(scene.name).tag(scene.url.lastPathComponent)
                }
            }
        } header: {
            InterfaceHeader(title: Text("At launch"))
        }
        Section("Language") {
            Picker("Language", selection: Binding(get: { language }, set: { language = $0; $0.choose() })) {
                ForEach(AppLanguage.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            if language != Self.launchedLanguage {
                HStack {
                    Text("Takes effect when MasterChain is launched again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart MasterChain") { model.relaunch() }
                }
            }
        }
        ResetSection(category: .general)
    }
}

private struct AudioSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section {
            Text("MasterChain plays on outputs of its own – the channels below, each on an interface's channel (or a placeholder). Routing, volumes, chains, scenes and names belong to these outputs, so they stay where they are whatever the hardware does.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ClockSampleRatePicker()
            StereoMixCapturePicker(title: Text("New applications come from"))
            HStack {
                Text(model.isRunning ? "MasterChain plays" : "MasterChain is stopped")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(model.isRunning ? "Stop" : "Start") { model.toggleRunning() }
            }
        } header: {
            Text("Interface")
        }
        RealtimeSection()
        InterfaceCombinationSection()
        ChannelNamesSection()
        Section("MasterChain devices") {
            let devices = MasterChainDevices.usable()
            LabeledContent("Devices", value: "\(devices.count) of \(MasterChainDevices.count)")
            HStack {
                Button("Create") { model.createMasterChainDevices() }
                    .disabled(devices.count >= MasterChainDevices.count)
                Button("Add a MasterChain device") { model.addMasterChainDevice() }
                    .disabled(MasterChainDevices.count >= MasterChainDevices.maxCount)
                Button("Make all MasterChain devices anew") { model.recreateMasterChainDevices() }
            }
            Text("Rename and remove them in the mixer's menu “MasterChain devices”.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ResetSection(category: .audio)
    }
}

private struct RoutingSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage("routingShowsAllOutputs") private var showsAll = false

    var body: some View {
        Section("Colors") {
            Toggle("Color by output pair", isOn: Bindable(model).colorCodePairs)
            Toggle("Distinct colors automatically", isOn: Bindable(model).distinctColors)
                .disabled(!model.colorCodePairs)
            if model.colorCodePairs {
                ForEach(model.inputMixes.indices, id: \.self) { index in
                    colorRow(model.mixName(index), chain: RouterModel.mixChainBase + index)
                }
                ForEach(0..<model.pairCount, id: \.self) { pair in
                    colorRow(String(localized: "Outputs \(model.pairLabel(pair))"), chain: pair)
                }
            }
            Button("Reset colors") { model.resetPairColors() }
                .disabled(!model.colorCodePairs)
        }
        Section("Outputs in the menu") {
            Toggle("Show all outputs (not only the first 4 pairs)", isOn: $showsAll)
            Button("Routing matrix…") { model.showRoutingMatrix() }
            Button("Audio graph…") { model.showGraph() }
        }
        ResetSection(category: .routing)
    }

    private func colorRow(_ title: String, chain: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            PairColorDot(pair: chain)
        }
    }
}

private struct MixerSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false

    var body: some View {
        Section("Mixer") {
            Picker("New applications go to", selection: Binding(get: { model.defaultMix },
                                                                 set: { model.defaultMixID = $0 })) {
                ForEach(model.mixerOrder, id: \.self) { id in
                    Text(model.displayName(ofMix: id)).tag(id)
                }
            }
            Text("The main mix: applications that start playing without a rule of their own arrive there (also in the rules window). Where they come from (system output, all interfaces, a device) shows below its name.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Dock that mix on the mixer's left", isOn: Bindable(model).mixerDocksDefaultMix)
            LabeledContent("Fader height") {
                HStack {
                    Slider(value: Bindable(model).mixerFaderShare, in: RouterModel.mixerFaderShareRange)
                        .frame(width: 180)
                    Text("\(Int((model.mixerFaderShare * 100).rounded())) %").monospacedDigit()
                    Button("Reset") { model.mixerFaderShare = RouterModel.defaultMixerFaderShare }
                }
            }
            Button("Reset all strip widths") { model.resetMixerStripWidths() }
            Toggle("Show idle MasterChain devices", isOn: $showsIdleDevices)
            Button("Input mixer…") { model.showMixer() }
        }
        ResetSection(category: .mixer)
    }
}

private struct EffectsSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage("hideAppleAudioUnits") private var hideAppleAudioUnits = false
    @AppStorage("effectsWindowCurveHeight") private var curveHeight: Double = 110

    var body: some View {
        Section("Effects") {
            Toggle("Show gain staging (input/output gain and meters per effect)", isOn: Bindable(model).showGainStaging)
            LabeledContent("EQ curve height in the effects window") {
                Slider(value: $curveHeight, in: 60...300).frame(width: 180)
            }
        }
        #if JSFX
        Section("JSFX") {
            Toggle("Hide JSFX that don't process audio", isOn: Bindable(model).hideNonAudioJSFX)
            Toggle("Hide graphics-only JSFX", isOn: Bindable(model).hideGraphicsOnlyJSFX)
            ForEach(model.jsfxFolders, id: \.self) { folder in
                HStack {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { model.removeJSFXFolder(folder) }
                }
            }
            Button("Add a JSFX folder…") { model.addJSFXFolder() }
        }
        #endif
        #if AUDIO_UNITS
        Section {
            Toggle("Hide Apple's Audio Units", isOn: $hideAppleAudioUnits)
            ForEach(model.auFolders, id: \.self) { folder in
                HStack {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { model.removeAudioUnitFolder(folder) }
                }
            }
            Button("Add an Audio Unit folder…") { model.addAudioUnitFolder() }
        } header: {
            Text("Audio Units")
        } footer: {
            Text("macOS finds Audio Units in /Library/Audio/Plug-Ins/Components and ~/Library/Audio/Plug-Ins/Components. AUv2 plugins (.component) in the folders added here are loaded for MasterChain too; AUv3 plugins come with their app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        #endif
        #if CLAP
        Section {
            ForEach(model.clapFolders, id: \.self) { folder in
                HStack {
                    Text(folder).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { model.removeCLAPFolder(folder) }
                }
            }
            Button("Add a CLAP folder…") { model.addCLAPFolder() }
        } header: {
            Text("CLAP effects")
        } footer: {
            Text("Looked for in ~/Library/Audio/Plug-Ins/CLAP, /Library/Audio/Plug-Ins/CLAP, $CLAP_PATH and the folders added here.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        #endif
        Section("Plugin windows") {
            Toggle("Placement controls in plugin windows", isOn: Bindable(model).showPlacementInPluginWindows)
        }
        ResetSection(category: .effects)
    }
}

/// What saved chains take along and what the pairs start with; where chains and presets are.
private struct ChainSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section("Saving and loading chains") {
            Toggle("Save the effects' window positions with the chain", isOn: Bindable(model).saveWindowsWithChains)
            Toggle("Restore the effects' window positions when loading", isOn: Bindable(model).restoreWindowsWithChains)
            #if !MINIMAL
            Toggle("Save and restore the chain's single view (window, layout)", isOn: Bindable(model).rackWindowsWithChains)
            #endif
            Text("Every effect is saved with all its settings, its gain staging and dry/wet; bypass and auto gain with the chain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            ForEach(model.chainPairs, id: \.self) { pair in
                Picker(String(localized: "Outputs \(model.pairLabel(pair))"), selection: Binding(
                    get: { model.startupChain(for: pair) ?? "" },
                    set: { model.setStartupChain($0.isEmpty ? nil : $0, for: pair) }
                )) {
                    Text("Last state").tag("")
                    ForEach(model.savedChains(), id: \.url) { chain in
                        Text(chain.name).tag(chain.url.lastPathComponent)
                    }
                }
            }
            Text("A scene chosen for launch (General) takes precedence.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            InterfaceHeader(title: Text("At launch"))
        }
        Section("Folders") {
            Button("Show chains folder") { model.revealChainsFolder() }
            #if JSFX
            Button("Show JSFX presets folder") { model.revealJSFXPresetsFolder() }
            #endif
            #if AUDIO_UNITS
            Button("Show Audio Unit presets folder") { model.revealAudioUnitFolder() }
            #endif
            Button("Show scenes folder") { model.revealScenesFolder() }
        }
        ResetSection(category: .chains)
    }
}

private struct RackSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section("Single views") {
            Toggle("Save and restore the chain's single view (window, layout)", isOn: Bindable(model).rackWindowsWithChains)
        }
        Section("Windows") {
            Toggle("Glass windows", isOn: Bindable(model).glassWindows)
            Toggle("Minimal title bars", isOn: Bindable(model).minimalTitleBars)
            Toggle("Reduce graphics load", isOn: Bindable(model).reduceGraphics)
            Picker("Meters refresh", selection: Bindable(model).meterFrameRate) {
                ForEach([5, 10, 15, 20, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
            }
            Picker("Plugin graphics at most", selection: Bindable(model).graphicsFrameRate) {
                ForEach([10, 15, 20, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
            }
            Text("Fewer frames leave the Mac more time for the audio. \"Reduce graphics load\" and the real-time mode lower them further (meters 10, plugin graphics 15).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ResetSection(category: .racks)
    }
}

private struct SceneSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section("Scenes") {
            Toggle("Save and load window layout with scenes", isOn: Bindable(model).sceneIncludesWindows)
            Toggle("Save and load display settings with scenes", isOn: Bindable(model).sceneIncludesDisplay)
            Button("Save scene…") { model.saveScene() }
                .disabled(model.selectedDevice == nil)
            Button("Show scenes folder") { model.revealScenesFolder() }
        }
        ResetSection(category: .scenes)
    }
}

private struct AdvancedSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section {
            HStack {
                Button("Export settings…") { model.exportSettings() }
                Button("Import settings…") { model.importSettings() }
            }
        } header: {
            Text("Export & import")
        } footer: {
            Text("The settings are saved as a scene file that holds only them (and the display settings and colors) – no routing, volumes, chains or mixes. Importing, or loading such a scene from the Scene menu, changes only the settings; your setup stays as it is.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Audio") {
            Button("Restart audio") {
                model.stop()
                model.start()
            }
            .disabled(!model.isRunning)
        }
        Section("Windows") {
            Button("Effects window…") { model.showEffectsEditor() }
            Button("Input mixer…") { model.showMixer() }
            Button("Audio graph…") { model.showGraph() }
            Button("Routing matrix…") { model.showRoutingMatrix() }
            Button("Rules for applications…") { model.showRules() }
            Button("Overview…") { model.showOverview() }
        }
    }
}

/// The last section of a category: its settings back to how MasterChain comes.
private struct ResetSection: View {
    @Environment(RouterModel.self) private var model
    let category: SettingsCategory

    var body: some View {
        Section {
            Button("Reset these settings") { model.resetSettings(category) }
                .help("Back to the defaults (saved chains, scenes and presets stay)")
        }
    }
}

/// A single setting, for the search: its name (as shown) and where it is.
struct SettingsEntry: Identifiable {
    let title: String
    let category: SettingsCategory
    var id: String { category.rawValue + "/" + title }

    static var all: [SettingsEntry] {
        func entries(_ category: SettingsCategory, _ titles: [String.LocalizationValue]) -> [SettingsEntry] {
            titles.map { SettingsEntry(title: String(localized: $0), category: category) }
        }
        return entries(.general, ["Launch at login", "Volume keys control MasterChain", "Volume keys also change outputs nothing plays to", "Quit in the Dock", "Shortcut for the overview over everything", "Effects in the menu", "This interface starts with", "Language"])
            + entries(.audio, ["Sample rate", "Sample rate changes set audio up anew", "New applications come from", "Channel names", "Combined interfaces", "Add an interface", "Devices", "Add a MasterChain device", "Make all MasterChain devices anew"])
            + entries(.routing, ["Color by output pair", "Distinct colors automatically", "Reset colors", "Show all outputs (not only the first 4 pairs)",
                                 "Unlink stereo pairs", "Routing matrix…", "Audio graph…"])
            + entries(.mixer, ["New applications go to", "Dock that mix on the mixer's left", "Fader height", "Reset all strip widths", "Show idle MasterChain devices"])
            + entries(.effects, ["Show gain staging (input/output gain and meters per effect)", "EQ curve height in the effects window",
                                 "Hide JSFX that don't process audio", "Hide graphics-only JSFX", "Add a JSFX folder…",
                                 "Hide Apple's Audio Units", "Add an Audio Unit folder…", "Add a CLAP folder…", "Placement controls in plugin windows"])
            + entries(.chains, ["Save the effects' window positions with the chain", "Restore the effects' window positions when loading",
                                "Save and restore the chain's single view (window, layout)", "At launch (this interface)", "Show chains folder"])
            + entries(.racks, ["Save and restore the chain's single view (window, layout)",
                               "Glass windows", "Minimal title bars", "Reduce graphics load", "Meters refresh", "Plugin graphics at most"])
            + entries(.scenes, ["Save and load window layout with scenes", "Save and load display settings with scenes", "Save scene…", "Show scenes folder"])
            + entries(.audio, ["Real-time mode", "Buffer"])
            + entries(.advanced, ["Export settings…", "Import settings…", "Restart audio", "Effects window…", "Input mixer…"])
    }
}

/// The app's language: the system's, or one of MasterChain's (from the next launch).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", german = "de"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "Like the system"
        case .english: "English"
        case .german: "Deutsch"
        }
    }

    static var current: AppLanguage {
        guard let chosen = (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first,
              UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] != nil
        else { return .system }
        return chosen.hasPrefix("de") ? .german : .english
    }

    /// Takes effect at the next launch.
    func choose() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
    }
}

extension RouterModel {
    /// Quits and launches MasterChain again (e.g. for another language).
    func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        AppDelegate.quit()
    }

    /// A category's settings back to their defaults (what MasterChain comes with). Chains,
    /// scenes, presets, colors chosen per pair (except in Routing & colors) stay.
    func resetSettings(_ category: SettingsCategory) {
        let defaults = UserDefaults.standard
        switch category {
        case .general:
            volumeKeysEnabled = false
            volumeKeysChangeIdleOutputs = false
            DockQuitBehavior.current = .ask
            overviewHotKeyEnabled = true
            overviewShortcut = .overviewDefault
            menuEffectsMode = .list
            setStartupScene(nil)
            AppLanguage.system.choose()
        case .audio:
            captureUID = ""
        case .routing:
            colorCodePairs = false
            distinctColors = false
            resetPairColors()
            defaults.removeObject(forKey: "routingShowsAllOutputs")
            defaults.removeObject(forKey: "routingMatrixSinglePoints")
        case .mixer:
            mixerFaderShare = RouterModel.defaultMixerFaderShare
            resetMixerStripWidths()
            resetMixerViews()
            defaults.removeObject(forKey: "mixerShowsIdleDevices")
        case .effects:
            showGainStaging = false
            hideNonAudioJSFX = true
            hideGraphicsOnlyJSFX = true
            defaults.removeObject(forKey: "hideAppleAudioUnits")
            defaults.removeObject(forKey: "effectsWindowCurveHeight")
            showPlacementInPluginWindows = true
        case .chains:
            saveWindowsWithChains = true
            restoreWindowsWithChains = true
            rackWindowsWithChains = true
        case .racks:
            rackCompact = true
            glassWindows = false
            minimalTitleBars = false
            reduceGraphics = false
            meterFrameRate = GraphicsLoad.defaultMeterRate
            graphicsFrameRate = GraphicsLoad.defaultGraphicsRate
        case .scenes:
            sceneIncludesWindows = true
            sceneIncludesDisplay = true
        case .advanced:
            break
        }
    }
}

/// A section's header for settings that belong to the selected interface: its name.
private struct InterfaceHeader: View {
    @Environment(RouterModel.self) private var model
    let title: Text

    var body: some View {
        HStack(spacing: 6) {
            title
            Spacer()
            Label(model.selectedDevice?.name ?? String(localized: "no interface"), systemImage: "hifispeaker")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("These settings belong to this interface; every interface has its own")
        }
    }
}

/// Settings → Audio: several interfaces as one device ("MasterChain Combined"), in an order of
/// your choice – its outputs and inputs are numbered in that order; one that isn't there keeps
/// its channels as silent placeholders. Other applications can play to it too.
private struct InterfaceCombinationSection: View {
    @Environment(RouterModel.self) private var model
    /// What is being edited (the model's; applied in one go).
    private var combination: InterfaceCombination {
        model.editedInterfaceCombination ?? InterfaceCombination.current ?? InterfaceCombination()
    }

    var body: some View {
        Section {
            Text("Several interfaces as one device. Its outputs and inputs are its own (below): each on an interface's channel or a placeholder – they keep their numbers whatever the interfaces have or whether they are there. The order here is the aggregate device's (for other applications); the clock interface sets the timing.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(Array(combination.members.enumerated()), id: \.element.id) { index, member in
                HStack {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(member.name)
                        let live = combination.liveChannels(of: member)
                        Text(live.map { String(localized: "\($0.outputs) outputs, \($0.inputs) inputs") }
                             ?? String(localized: "not there – its channels play nowhere"))
                            .font(.caption)
                            .foregroundStyle(live == nil ? Color.orange : Color.secondary)
                    }
                    Spacer()
                    if !InterfaceCombination.isPlaceholder(member.uid) {
                    Toggle("Clock", isOn: Binding(get: { (combination.clockUID ?? combination.members.first?.uid) == member.uid },
                                                  set: { if $0 { change { $0.clockUID = member.uid } } }))
                        .toggleStyle(.checkbox)
                        .help("The interface whose clock the others follow")
                    }
                    Button { change { $0.members.swapAt(index, index - 1) } } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                    Button { change { $0.members.swapAt(index, index + 1) } } label: { Image(systemName: "chevron.down") }
                        .disabled(index == combination.members.count - 1)
                    Button(role: .destructive) { change { $0.members.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                        .help("Take it out of the combination (the combined device's channels on it play nowhere then)")
                }
                .buttonStyle(.borderless)

            }
            HStack {
                let available = model.devices.filter { device in
                    !InterfaceCombination.isCombined(device.uid) && !combination.members.contains { $0.uid == device.uid }
                }
                Menu("Add an interface") {
                    ForEach(available) { device in
                        Button(device.name) {
                            change {
                                let member = InterfaceCombination.Member(uid: device.uid, name: device.name,
                                                                         outputNames: device.channelNames, inputNames: device.inputNames)
                                // Its channels at the end of the combined device's (remove what you don't need).
                                let outputs = $0.channels(inputs: false) + InterfaceCombination.inOrder([member], inputs: false)
                                let inputs = $0.channels(inputs: true) + InterfaceCombination.inOrder([member], inputs: true)
                                $0.members.append(member)
                                $0.setChannels(outputs, inputs: false)
                                $0.setChannels(inputs, inputs: true)
                            }
                        }
                    }
                    if available.isEmpty { Text("No other interfaces") }
                }
                .fixedSize()

            }
            if !combination.members.isEmpty {
                Toggle("Also as a device for other applications", isOn: Binding(get: { combination.publishes },
                                                                                 set: { on in change { $0.publishesDevice = on } }))
                    .help("An aggregate device “\(InterfaceCombination.name)” of the interfaces there, as Core Audio has them. MasterChain itself plays on the combination as set up here either way – its channels, placeholders and counts don't depend on that device.")
            }
        } header: {
            Text("Combined interfaces")
        }
        if model.interfaceCombinationEdited {
            Section {
                HStack {
                    Label("Changes not applied yet – audio is set up anew once, when they are.", systemImage: "pencil.circle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Revert") { model.editedInterfaceCombination = nil }
                    Button("Apply") { model.applyEditedInterfaceCombination() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        if !combination.members.isEmpty {
            Section {
                // Outputs and inputs side by side, equally wide (also when one has fewer).
                HStack(alignment: .top, spacing: 16) {
                    // Inputs left, outputs right.
                    CombinedChannelsColumn(combination: combination, inputs: true) { channels in change { $0.setChannels(channels, inputs: true) } }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    Divider()
                    CombinedChannelsColumn(combination: combination, inputs: false) { channels in change { $0.setChannels(channels, inputs: false) } }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                Button("Set up from the interfaces in order") {
                    change {
                        $0.setChannels(InterfaceCombination.inOrder($0.members, inputs: false), inputs: false)
                        $0.setChannels(InterfaceCombination.inOrder($0.members, inputs: true), inputs: true)
                    }
                }
                .help("All channels of the interfaces, one after the other (replaces both lists)")
            } header: {
                Text("Channels of the combined device")
            } footer: {
                Text("The combined device's own channels, numbered as listed – whatever the interfaces have. A placeholder, or an interface's channel that isn't there, plays nowhere. A name of your own replaces the interface's everywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// An edit: kept as edited – applied in one go with "Apply" or when the settings close.
    private func change(_ edit: (inout InterfaceCombination) -> Void) {
        var edited = combination
        edit(&edited)
        if let clock = edited.clockUID, !edited.members.contains(where: { $0.uid == clock }) { edited.clockUID = nil }
        model.editedInterfaceCombination = edited
    }
}

/// Settings → Audio: names of your own for the interface's outputs and inputs (empty: the
/// driver's name or "Output n").
private struct ChannelNamesSection: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        // The combined device's channels are named with its channel lists (above).
        if let device = model.selectedDevice, !InterfaceCombination.isCombined(device.uid) {
            Section {
                Text("Type a name of your own into a channel's field to rename it – it is used in the routing, the mixer and the menus instead of the driver's (shown grey). Empty: the driver's name again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // Inputs left, outputs right – as for the combined device.
                HStack(alignment: .top, spacing: 16) {
                    column(title: String(localized: "Inputs: \(device.inputNames.count)"), names: device.inputNames, device: device.uid, inputs: true)
                    Divider()
                    column(title: String(localized: "Outputs: \(device.channelNames.count)"), names: device.channelNames, device: device.uid, inputs: false)
                }
                Toggle("Write the names to the device too", isOn: Binding(get: { ChannelNaming.writesToDevice },
                                                                          set: { on in
                                                                              ChannelNaming.writesToDevice = on
                                                                              if on { ChannelNaming.writeToDevice(device.uid) }
                                                                              model.refreshDevices()
                                                                          }))
                    .help("Where the driver gives only standard names (\"Output 3\") and lets them be set, your names are set on the device itself – other applications see them too. Most drivers don't allow it.")
            } header: {
                Text("Channel names of “\(device.name)”")
            }
        }
    }

    private func column(title: String, names: [String], device: String, inputs: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(names.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                    ChannelNameField(device: device, channel: index + 1, inputs: inputs,
                                     placeholder: CA.deviceID(forUID: device).flatMap {
                                         CA.channelName($0, channel: index + 1, scope: inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
                                     } ?? (inputs ? String(localized: "Input \(index + 1)") : String(localized: "Output \(index + 1)")))
                        .textFieldStyle(.roundedBorder)
                        .id("\(inputs ? "in" : "out")\(device)\(index)")
                }
            }
            if names.isEmpty { Text("None").foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// One channel's own name; taken when the field is left or Return is pressed.
private struct ChannelNameField: View {
    @Environment(RouterModel.self) private var model
    let device: String
    let channel: Int
    let inputs: Bool
    /// Shown while it has no name of its own (default: "Output n" / "Input n").
    var placeholder: String? = nil
    @State private var text = ""
    @State private var loaded = false
    @State private var pendingSave: DispatchWorkItem?
    @FocusState private var focused: Bool

    private var stored: String { ChannelNaming.name(device: device, channel: channel, inputs: inputs) ?? "" }

    var body: some View {
        // No label (in a form it would push the text to the right): the default name as prompt,
        // the text from the left.
        TextField("", text: $text,
                  prompt: Text(placeholder ?? (inputs ? String(localized: "Input \(channel)") : String(localized: "Output \(channel)"))))
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity)
            .focused($focused)
            .onAppear {
                text = stored
                loaded = true
            }
            // Kept as it is typed (a moment after the last key), with Return, and when the field
            // is left – whichever comes first.
            .onChange(of: text) { _, new in
                guard loaded, new != stored else { return }
                pendingSave?.cancel()
                let work = DispatchWorkItem { save() }
                pendingSave = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
            }
            .onSubmit(save)
            .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        guard loaded, text != stored else { return }
        ChannelNaming.set(text, device: device, channel: channel, inputs: inputs)
        ChannelNaming.writeToDevice(device)
        model.refreshDevices()
    }
}

/// The combined device's own outputs (or inputs): added and removed here, each on an
/// interface's channel or a placeholder, with a name of your own – the numbers stay whatever the
/// interfaces have.
private struct CombinedChannelsColumn: View {
    @Environment(RouterModel.self) private var model
    let combination: InterfaceCombination
    let inputs: Bool
    let onChange: ([InterfaceCombination.Channel]) -> Void

    var body: some View {
        let channels = combination.channels(inputs: inputs)
        VStack(alignment: .leading, spacing: 6) {
            Text(inputs ? String(localized: "Inputs: \(channels.count)") : String(localized: "Outputs: \(channels.count)"))
                .font(.headline)
            ForEach(Array(channels.enumerated()), id: \.offset) { number, channel in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("\(number + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                        // On an interface's channel: that channel's name (the same everywhere);
                        // a placeholder: a name of its own.
                        Group {
                        if let device = channel.device, let index = channel.index {
                            ChannelNameField(device: device, channel: index + 1, inputs: inputs,
                                             placeholder: combination.members.first { $0.uid == device }.map { member in
                                                 let names = inputs ? member.inputNames : member.outputNames
                                                 return index < names.count ? "\(member.name): \(names[index])" : member.name
                                             })
                                .id("\(inputs ? "in" : "out")\(number)\(device)\(index)")
                        } else {
                            ChannelNameField(device: InterfaceCombination.uid, channel: number + 1, inputs: inputs,
                                             placeholder: String(localized: "Placeholder"))
                                .id("\(inputs ? "in" : "out")\(number)")
                        }
                        }
                            .textFieldStyle(.roundedBorder)
                        Button(role: .destructive) {
                            var all = channels
                            all.remove(at: number)
                            onChange(all)
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this channel (the ones after it move up)")
                    }
                    Picker("", selection: Binding(get: { tag(channel) }, set: { new in
                        var all = channels
                        all[number] = Self.channel(from: new)
                        onChange(all)
                    })) {
                        Text("Placeholder (plays nowhere)").tag("")
                        ForEach(combination.members.filter { !InterfaceCombination.isPlaceholder($0.uid) }) { member in
                            let names = inputs ? member.inputNames : member.outputNames
                            if !names.isEmpty {
                                Divider()
                                ForEach(names.indices, id: \.self) { index in
                                    Text("\(member.name): \(names[index])").tag("\(member.uid)|\(index)")
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .padding(.leading, 28)
                }
            }
            Button(inputs ? "Add an input" : "Add an output") { onChange(channels + [.init()]) }
        }
    }

    private func tag(_ channel: InterfaceCombination.Channel) -> String {
        guard let device = channel.device, let index = channel.index else { return "" }
        return "\(device)|\(index)"
    }

    private static func channel(from tag: String) -> InterfaceCombination.Channel {
        let parts = tag.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let index = Int(parts[1]) else { return .init() }
        return .init(device: parts[0], index: index)
    }
}

/// The sample rate of the interface that gives the clock (the output interface, the
/// combination's clock interface, an aggregate's main device). MasterChain follows it live.
private struct ClockSampleRatePicker: View {
    @Environment(RouterModel.self) private var model
    @State private var refresh = 0

    private var clockUID: String? {
        let uid = model.selectedUID
        if InterfaceCombination.isCombined(uid) { return StereoRouter.subDevices(of: uid)?.main }
        return CA.aggregateSubDevices(ofUID: uid)?.main ?? uid
    }

    var body: some View {
        if let uid = clockUID, let id = CA.deviceID(forUID: uid) {
            let rates = CA.availableSampleRates(id)
            let current = CA.double(id, kAudioDevicePropertyNominalSampleRate) ?? 0
            let name = CA.string(id, kAudioObjectPropertyName) ?? uid
            if rates.count > 1 {
                Picker(String(localized: "Sample rate (clock: \(name))"), selection: Binding(get: { current }, set: { rate in
                    model.setClockSampleRate(rate, deviceID: id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { refresh += 1 }
                })) {
                    ForEach(rates, id: \.self) { rate in
                        Text(rate.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(rate / 1000)) kHz" : String(format: "%.1f kHz", rate / 1000)).tag(rate)
                    }
                }
                .id(refresh)
                .help("The interface that gives the clock plays at this rate; MasterChain and the plugins follow it")
            }
            Toggle("Sample rate changes set audio up anew", isOn: Bindable(model).sampleRateRestarts)
                .help("On (safer): a sample rate change – here or elsewhere, e.g. in Audio MIDI Setup – stops audio and sets it up anew at the new rate. Off: MasterChain follows it live (no gap, but some interfaces and plugins don't take that well).")
        }
    }
}

/// Real-time mode: a small audio buffer (low latency) and fewer screen updates; what adds
/// latency besides (the plugins' own).
private struct RealtimeSection: View {
    @Environment(RouterModel.self) private var model

    private func ms(_ frames: Int) -> String {
        let rate = model.router.sampleRate > 0 ? model.router.sampleRate : 48_000
        return String(format: "%.1f ms", Double(frames) / rate * 1000)
    }

    var body: some View {
        Section {
            Toggle("Real-time mode", isOn: Bindable(model).realtimeMode)
            Text("A small audio buffer for low latency (playing live, monitoring). Meters and plugin graphics then refresh less often, so the Mac has its time for the audio. If it crackles, take a larger buffer.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.realtimeMode {
                Picker("Buffer", selection: Bindable(model).realtimeBufferFrames) {
                    ForEach([32, 64, 128, 256, 512], id: \.self) { frames in
                        Text("\(frames) – \(ms(frames))").tag(frames)
                    }
                }
            }
            if model.runningBufferFrames > 0 {
                LabeledContent("Buffer now") {
                    Text("\(model.runningBufferFrames) – \(ms(model.runningBufferFrames))")
                }
            }
            let plugins = model.latentPlugins
            if !plugins.isEmpty {
                LabeledContent("Plugin latency (longest chain)") { Text(ms(model.longestChainLatency)) }
                ForEach(plugins.prefix(6), id: \.id) { plugin in
                    LabeledContent(model.pluginWindowTitle(plugin.id)) { Text(ms(plugin.frames)) }
                        .font(.caption)
                }
                Text("These plugins delay the sound themselves (lookahead, linear phase …). For the lowest latency, choose their low-latency setting or bypass them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Real-time")
        }
    }
}
