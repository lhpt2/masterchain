import AppKit
import Combine
import CoreAudio
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// All settings in one window, by category (a sidebar, a search over them). Each setting stays
/// where it is too (menus, the mixer, the effects window …): both places change the same value.
@MainActor
final class SettingsWindow: AppWindow {
    init() {
        super.init(title: String(localized: "MasterChain Settings"), autosaveName: "MasterChainSettings", dockKey: "settings",
                   size: NSSize(width: 760, height: 520)) { SettingsView() }
    }

    override func windowWillClose(_ notification: Notification) {
        // Channel and interface changes of the combination: applied now, in one go.
        model?.applyEditedInterfaceCombination()
        // The settings are written now (and the setup with them): closing is a good moment.
        SettingsFile.flush()
        super.windowWillClose(notification)
    }
}

/// The settings' categories, with words to find them by.
enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, audio, routing, mixer, rules, effects, chains, racks, scenes, remote, advanced

    var id: String {
        rawValue
    }

    /// The categories this edition has (Minimal: only what its menu bar needs).
    static var available: [SettingsCategory] {
        #if MINIMAL
            [.general, .audio, .advanced]
        #else
            allCases
        #endif
    }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .audio: "Audio"
        case .routing: "Routing & colors"
        case .mixer: "Mixer"
        case .rules: "Rules/Defaults"
        case .effects: "Effects & plugins"
        case .chains: "Chains & presets"
        case .racks: "Windows"
        case .scenes: "Scenes"
        case .remote: "Remote control"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .audio: "hifispeaker"
        case .routing: "point.3.connected.trianglepath.dotted"
        case .mixer: "slider.vertical.3"
        case .rules: "list.bullet.rectangle"
        case .effects: "puzzlepiece.extension"
        case .chains: "square.stack.3d.up"
        case .racks: "rectangle.3.group"
        case .scenes: "square.stack"
        case .remote: "dot.radiowaves.left.and.right"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    /// What its settings are about (English and German), for the search.
    var keywords: [String] {
        switch self {
        case .general: ["login", "launch", "start", "volume keys", "menu", "anmeldung", "start", "lautstärketasten", "menü"]
        case .audio: ["interface", "device", "output", "capture", "stereo mix", "everything else", "alles andere", "new applications", "neue programme", "masterchain devices", "tab", "default", "standard", "how many", "wie viele", "standard", "audio", "gerät", "ausgabe", "aufnahme", "stereomix", "geräte", "latency", "latenz", "real-time", "echtzeit", "buffer", "puffer"]
        case .routing: ["routing", "color", "colour", "distinct", "outputs", "farbe", "farben", "ausgänge"]
        case .mixer: ["mixer", "fader", "strip", "width", "height", "plugin views", "idle", "breite", "höhe", "ansichten", "lufs", "loudness", "lautheit"]
        case .rules: ["rules", "rule", "applications", "default chain", "outputs", "regeln", "regel", "programme", "standardkette", "ausgänge", "defaults", "default", "standard", "standards", "new", "neu"]
        case .effects: ["jsfx", "audio unit", "plugin", "folder", "gain staging", "eq", "curve", "effekte", "ordner", "kurve"]
        case .chains: ["chain", "preset", "save", "load", "launch", "window", "kette", "presets", "sichern", "laden", "start", "fenster"]
        case .racks: ["rack", "window", "glass", "title bar", "graphics", "fenster", "glas", "titelleiste", "grafik"]
        case .scenes: ["scene", "layout", "display", "folder", "szene", "ordner", "anzeige"]
        case .remote: ["osc", "midi", "remote", "controller", "touchosc", "reaper", "learn", "fernsteuerung", "steuerung", "lernen", "motorfader"]
        case .advanced: ["diagnosis", "processes", "restart", "reset", "diagnose", "prozesse", "neustart", "zurücksetzen", "export", "import"]
        }
    }
}

struct SettingsView: View {
    @Environment(RouterModel.self) private var model
    @State private var selection: SettingsCategory? = .general
    @State private var search = ""

    private var query: String {
        search.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The single settings the search finds (by their names, in the language shown).
    private var found: [SettingsEntry] {
        guard !query.isEmpty else { return [] }
        return SettingsEntry.all.filter { SettingsCategory.available.contains($0.category) && $0.title.lowercased().contains(query) }
    }

    private var shown: [SettingsCategory] {
        guard !query.isEmpty else { return SettingsCategory.available }
        let withSettings = Set(found.map(\.category))
        return SettingsCategory.available.filter { category in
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
            // The rules and defaults: as in the mixer window (their own list, not in a form;
            // wider than the pane: scrolled sideways).
            if found.isEmpty, (selection ?? shown.first) == .rules {
                ScrollView(.horizontal) {
                    AppRulesView()
                        .padding(16)
                        .frame(minWidth: 820, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                settingsForm
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: Text("Search settings"))
        .onChange(of: search) {
            if let selection, !shown.contains(selection) {
                self.selection = shown.first
            }
        }
        .frame(minWidth: 640, minHeight: 420)
    }

    private var settingsForm: some View {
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
                case .rules: Section { Text("Rules/Defaults") }
                case .effects: EffectsSettings()
                case .chains: ChainSettings()
                case .racks: RackSettings()
                case .scenes: SceneSettings()
                case .remote: RemoteSettings()
                case .advanced: AdvancedSettings()
                }
            }
            .formStyle(.grouped)
    }
}

/// The last section of a category: its settings back to how MasterChain comes.
struct ResetSection: View {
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
    var id: String {
        category.rawValue + "/" + title
    }

    static var all: [SettingsEntry] {
        func entries(_ category: SettingsCategory, _ titles: [String.LocalizationValue]) -> [SettingsEntry] {
            titles.map { SettingsEntry(title: String(localized: $0), category: category) }
        }
        return entries(.general, ["Launch at login", "Volume keys control MasterChain", "Volume keys also change outputs nothing plays to", "Quit in the Dock", "Shortcut for the overview over everything", "Effects in the menu", "This interface starts with", "Language"])
            + entries(.audio, ["Sample rate", "Sample rate changes set audio up anew", "New applications come from", "Channel names", "Combined interfaces", "Add an interface", "Devices", "Add a MasterChain device"])
            + entries(.routing, ["Color by output pair", "Distinct colors automatically", "Reset colors", "Show all outputs (not only the first 3 pairs)",
                                 "Unlink stereo pairs", "Routing matrix…", "Audio graph…"])
            + entries(.mixer, ["New applications go to", "Fader height", "Reset all strip widths", "Show idle MasterChain devices",
                               "Show the loudness (LUFS) of mixes and outputs"])
            + entries(.effects, ["Show gain staging (input/output gain and meters per effect)", "EQ curve height in the effects window",
                                 "Hide JSFX that don't process audio", "Hide graphics-only JSFX", "Add a JSFX folder…",
                                 "Hide Apple's Audio Units", "Add an Audio Unit folder…", "Add a CLAP folder…", "Placement controls in plugin windows"])
            + entries(.chains, ["Save the effects' window positions with the chain", "Restore the effects' window positions when loading",
                                "Save and restore the chain's single view (window, layout)", "At launch (this interface)",
                                "Save chains in REAPER's FX chains folder", "Save presets in REAPER's presets folder", "Show chains folder", "Show presets folder"])
            + entries(.racks, ["Glass windows", "Minimal title bars", "Reduce graphics load", "Meters refresh", "Plugin graphics at most"])
            + entries(.scenes, ["Save and load window layout with scenes", "Save and load display settings with scenes", "Save scene…", "Show scenes folder"])
            + entries(.remote, ["Receive OSC", "Port", "Send feedback to", "Pattern file (.ReaperOSC)", "Save MasterChain's pattern file…",
                                "Use MIDI controllers", "MIDI input", "MIDI output", "Learn a control"])
            + entries(.audio, ["Real-time mode", "Buffer", "Mute outputs that go far too loud", "Make the MasterChain devices by default (at launch)", "How many"])
            + entries(.advanced, ["Export settings…", "Import settings…", "Back up everything…", "Restore a backup…", "Restart audio", "Make all MasterChain devices anew"])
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
        let defaults = Stored.defaults
        switch category {
        case .general:
            volumeKeysEnabled = false
            audioState.volumeKeysChangeIdleOutputs = false
            DockQuitBehavior.current = .ask
            overviewHotKeyEnabled = true
            overviewShortcut = .overviewDefault
            viewState.menuEffectsMode = .list
            setStartupScene(nil)
            AppLanguage.system.choose()
        case .audio:
            captureUID = ""
            safetyMute = true
            safetyLimitDB = 6
            defaults.removeObject(forKey: Keys.masterChainDevicesByDefault)
            defaults.removeObject(forKey: Keys.masterChainDeviceCount)
        case .routing:
            audioState.colorCodePairs = false
            audioState.distinctColors = false
            resetPairColors()
            defaults.removeObject(forKey: Keys.routingShowsAllOutputs)
            defaults.removeObject(forKey: Keys.routingMatrixSinglePoints)
        case .mixer:
            mixerState.mixerFaderShare = RouterModel.defaultMixerFaderShare
            resetMixerStripWidths()
            resetMixerViews()
            defaults.removeObject(forKey: Keys.mixerShowsIdleDevices)
            mixerState.mixerShowsLoudness = true
        case .rules:
            break
        case .effects:
            effectState.showGainStaging = false
            effectState.hideNonAudioJSFX = true
            effectState.hideGraphicsOnlyJSFX = false
            defaults.removeObject(forKey: Keys.hideAppleAudioUnits)
            defaults.removeObject(forKey: Keys.effectsWindowCurveHeight)
            showPlacementInPluginWindows = true
        case .chains:
            effectState.saveWindowsWithChains = true
            effectState.restoreWindowsWithChains = true
            effectState.rackWindowsWithChains = true
            effectState.chainFolderOrder = FolderOrder.defaultEntries
            effectState.presetFolderOrder = FolderOrder.defaultEntries
        case .racks:
            viewState.glassWindows = false
            minimalTitleBars = false
            viewState.reduceGraphics = false
            viewState.meterFrameRate = GraphicsLoad.defaultMeterRate
            viewState.graphicsFrameRate = GraphicsLoad.defaultGraphicsRate
        case .scenes:
            viewState.sceneIncludesWindows = true
            viewState.sceneIncludesDisplay = true
            defaults.removeObject(forKey: Keys.sceneCrossfade)
        case .remote:
            for key in [Keys.oscEnabled, Keys.oscPort, Keys.oscHost, Keys.oscSendPort, Keys.oscPatternFile,
                        Keys.midiEnabled, Keys.midiInput, Keys.midiOutput]
            {
                defaults.removeObject(forKey: key)
            }
            remoteControl?.configure()
        case .advanced:
            break
        }
    }
}

/// A section's header for settings that belong to the selected interface: its name.
struct InterfaceHeader: View {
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
