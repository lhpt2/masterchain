import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// All settings in one window, by category (a sidebar, a search over them). Each setting stays
/// where it is too (menus, the mixer, the effects window …): both places change the same value.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    /// Follows "Glass windows".
    private var glass: AnyCancellable?

    func show(model: RouterModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView().environmentObject(model))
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
        case .racks: "Racks & windows"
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
        case .audio: ["interface", "device", "output", "capture", "stereo mix", "masterchain devices", "audio", "gerät", "ausgabe", "aufnahme", "stereomix", "geräte"]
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
    @EnvironmentObject private var model: RouterModel
    @State private var selection: SettingsCategory? = .general
    @State private var search = ""

    private var shown: [SettingsCategory] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SettingsCategory.allCases }
        return SettingsCategory.allCases.filter { category in
            category.rawValue.contains(query) || category.keywords.contains { $0.contains(query) }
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
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Section("General") {
            Toggle("Launch at login", isOn: $model.launchAtLogin)
            Toggle("Volume keys control MasterChain", isOn: $model.volumeKeysEnabled)
            Picker("Effects in the menu", selection: $model.menuEffectsMode) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
        }
        Section("At launch") {
            Picker("This interface starts with", selection: Binding(
                get: { model.startupScene ?? "" },
                set: { model.setStartupScene($0.isEmpty ? nil : $0) }
            )) {
                Text("Last state").tag("")
                ForEach(model.savedScenes(), id: \.url) { scene in
                    Text(scene.name).tag(scene.url.lastPathComponent)
                }
            }
        }
    }
}

private struct AudioSettings: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Section("Interface") {
            Picker("Output interface", selection: $model.selectedUID) {
                ForEach(model.devices) { device in
                    Text(device.name).tag(device.uid)
                }
            }
            StereoMixCapturePicker(title: Text("Stereo mix takes"))
            HStack {
                Text(model.isRunning ? "MasterChain plays" : "MasterChain is stopped")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(model.isRunning ? "Stop" : "Start") { model.toggleRunning() }
            }
        }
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
    }
}

private struct RoutingSettings: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("routingShowsAllOutputs") private var showsAll = false

    var body: some View {
        Section("Colors") {
            Toggle("Color by output pair", isOn: $model.colorCodePairs)
            Toggle("Distinct colors automatically", isOn: $model.distinctColors)
                .disabled(!model.colorCodePairs)
            if model.colorCodePairs {
                colorRow(String(localized: "Stereo mix"), chain: RouterModel.stereoMixChain)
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
    @EnvironmentObject private var model: RouterModel
    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false

    var body: some View {
        Section("Mixer") {
            LabeledContent("Fader height") {
                HStack {
                    Slider(value: $model.mixerFaderShare, in: RouterModel.mixerFaderShareRange)
                        .frame(width: 180)
                    Text("\(Int((model.mixerFaderShare * 100).rounded())) %").monospacedDigit()
                    Button("Reset") { model.mixerFaderShare = RouterModel.defaultMixerFaderShare }
                }
            }
            Button("Reset all strip widths") { model.resetMixerStripWidths() }
            Toggle("Show idle MasterChain devices", isOn: $showsIdleDevices)
            Button("Input mixer…") { model.showMixer() }
        }
    }
}

private struct EffectsSettings: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("hideAppleAudioUnits") private var hideAppleAudioUnits = false
    @AppStorage("effectsWindowCurveHeight") private var curveHeight: Double = 110

    var body: some View {
        Section("Effects") {
            Toggle("Show gain staging (input/output gain and meters per effect)", isOn: $model.showGainStaging)
            LabeledContent("EQ curve height in the effects window") {
                Slider(value: $curveHeight, in: 60...300).frame(width: 180)
            }
        }
        #if JSFX
        Section("JSFX") {
            Toggle("Hide JSFX that don't process audio", isOn: $model.hideNonAudioJSFX)
            Toggle("Hide graphics-only JSFX", isOn: $model.hideGraphicsOnlyJSFX)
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
        Section("Audio Units") {
            Toggle("Hide Apple's Audio Units", isOn: $hideAppleAudioUnits)
        }
        #endif
        Section("Plugin windows") {
            Toggle("Placement controls in plugin windows", isOn: $model.showPlacementInPluginWindows)
        }
    }
}

/// What saved chains take along and what the pairs start with; where chains and presets are.
private struct ChainSettings: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Section("Saving and loading chains") {
            Toggle("Save the effects' window positions with the chain", isOn: $model.saveWindowsWithChains)
            Toggle("Restore the effects' window positions when loading", isOn: $model.restoreWindowsWithChains)
            #if !MINIMAL
            Toggle("Save and restore the rack window and plugin sizes in the rack", isOn: $model.rackWindowsWithChains)
            #endif
            Text("Every effect is saved with all its settings, its gain staging and dry/wet; bypass and auto gain with the chain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("At launch (this interface)") {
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
    }
}

private struct RackSettings: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Section("Racks") {
            Toggle("Compact racks (only the plugins' graphics and the EQ curves)", isOn: $model.rackCompact)
            Toggle("Save and open racks with chains", isOn: $model.rackWindowsWithChains)
        }
        Section("Windows") {
            Toggle("Glass windows", isOn: $model.glassWindows)
            Toggle("Minimal title bars", isOn: $model.minimalTitleBars)
            Toggle("Reduce graphics load", isOn: $model.reduceGraphics)
        }
    }
}

private struct SceneSettings: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Section("Scenes") {
            Toggle("Save and load window layout with scenes", isOn: $model.sceneIncludesWindows)
            Toggle("Save and load display settings with scenes", isOn: $model.sceneIncludesDisplay)
            Button("Save scene…") { model.saveScene() }
                .disabled(model.selectedDevice == nil)
            Button("Show scenes folder") { model.revealScenesFolder() }
        }
    }
}

private struct AdvancedSettings: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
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
        }
    }
}
