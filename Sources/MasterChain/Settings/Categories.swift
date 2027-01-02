import AppKit
import Combine
import CoreAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI
import UniformTypeIdentifiers

struct RoutingSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.routingShowsAllOutputs) private var showsAll = false

    var body: some View {
        Section("Colors") {
            Toggle("Color by output pair", isOn: Bindable(model.audioState).colorCodePairs)
            Toggle("Distinct colors automatically", isOn: Bindable(model.audioState).distinctColors)
                .disabled(!model.audioState.colorCodePairs)
            Toggle("Colors for color blindness", isOn: Bindable(model.audioState).colorBlindColors)
                .disabled(!model.audioState.colorCodePairs)
            Text(model.audioState.systemDifferentiatesWithoutColor
                ? "On by itself: “Differentiate without color” is on in System Settings → Accessibility → Display."
                : "Colors told apart with red–green or blue–yellow color blindness too (Okabe & Ito's). Also on by itself with “Differentiate without color” in System Settings → Accessibility → Display.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.audioState.colorCodePairs {
                // Mixes by their IDs, pairs by their numbers: rows of the two lists never share an
                // identity (with indices for both, a mix showed twice).
                ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, _ in
                    colorRow(model.mixName(index), chain: ChainLayout.mixChain(index))
                }
                ForEach(0 ..< model.pairCount, id: \.self) { pair in
                    colorRow(model.outputPairTitle(pair), chain: pair)
                }
            }
            Button("Reset colors") { model.resetPairColors() }
                .disabled(!model.audioState.colorCodePairs)
        }
        Section("Outputs in the menu") {
            Toggle("Show all outputs (not only the first 3 pairs)", isOn: $showsAll)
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

struct MixerSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.mixerShowsIdleDevices) private var showsIdleDevices = false
    @AppStorage(Keys.multichannelNarrowAfter) private var narrowAfter = 5.0
    @AppStorage(Keys.multichannelSilentAfter) private var silentAfter = 60.0
    @AppStorage(Keys.upmixCrossover) private var upmixCrossover = 120.0
    @AppStorage(Keys.upmixCenterDB) private var upmixCenter = 0.0
    @AppStorage(Keys.upmixLFEDB) private var upmixLFE = 6.0
    @AppStorage(Keys.upmixFullRange) private var upmixFullRange = false

    var body: some View {
        Section("Mixer") {
            LabeledContent("New applications go to") {
                NewAppMixesMenu()
                    .fixedSize()
            }
            Text("Applications that start playing without a rule of their own arrive in these mixes – several can be chosen (also in the rules window). Where they come from (system output, all interfaces, a device) shows below the first one's name. Where everything else plays (what plays in no mix of its own) is set in the input matrix.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Show the loudness (LUFS) of mixes and outputs", isOn: Bindable(model.mixerState).mixerShowsLoudness)
                .help("Below the faders: the short-term loudness (EBU R 128, 3 s); the momentary one (400 ms) in its tooltip")
            Toggle("Sources' meters with RMS and loudness (LUFS)", isOn: Bindable(model.mixerState).sourceMeterDetail)
                .onChange(of: model.mixerState.sourceMeterDetail) { model.router.sourceDetail = model.mixerState.sourceMeterDetail }
                .help("The sources' faders (mixer, effects window) also show their RMS level and loudness after their chain – measured only while on")
            LabeledContent("Fader height") {
                HStack {
                    Slider(value: Bindable(model.mixerState).mixerFaderShare, in: RouterModel.mixerFaderShareRange)
                        .frame(width: 180)
                    Text("\(Int((model.mixerState.mixerFaderShare * 100).rounded())) %").monospacedDigit()
                    Button("Reset") { model.mixerState.mixerFaderShare = RouterModel.defaultMixerFaderShare }
                }
            }
            Button("Reset all strip widths") { model.resetMixerStripWidths() }
            Toggle("Show idle MasterChain devices", isOn: $showsIdleDevices)
            #if MULTICHANNEL
                Picker("Multichannel sources: fewer channels after", selection: $narrowAfter) {
                    ForEach([2.0, 5, 10, 30, 60], id: \.self) { Text("\(Int($0)) s on fewer").tag($0) }
                    Text("Never (only chosen)").tag(0.0)
                }
                .help("How long a multichannel source plays on fewer channels before its strip has fewer (a film's stereo passage)")
                Picker("Multichannel sources: stereo again after", selection: $silentAfter) {
                    ForEach([30.0, 60, 300, 900], id: \.self) { Text($0 < 60 ? "\(Int($0)) s of silence" : "\(Int($0 / 60)) min of silence").tag($0) }
                    Text("Never").tag(0.0)
                }
                .help("How long a multichannel source is silent before it counts as stereo again (its mix back to two meters) – paused shorter, it stays as it was")
                Picker("Upmix: LFE below", selection: $upmixCrossover) {
                    ForEach([60.0, 80, 100, 120, 150, 200], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
                }
                .onChange(of: upmixCrossover) { model.router.upmixCrossover = upmixCrossover }
                .help("Stereo sources upmixed to L, R, C and LFE (their channels menu): the LFE takes what is below this, L, R and C what is above (24 dB per octave)")
                Picker("Upmix: center level", selection: $upmixCenter) {
                    ForEach([-6.0, -3, 0, 3, 6, 9, 12], id: \.self) { Text(String(format: "%+.0f dB", $0)).tag($0) }
                }
                .onChange(of: upmixCenter) { model.pushUpmixLevels() }
                .help("The center (what both sides have in common, taken off L and R); 0 dB: as loud as it was on both")
                Picker("Upmix: LFE level", selection: $upmixLFE) {
                    ForEach([-6.0, -3, 0, 3, 6, 9, 12], id: \.self) { Text(String(format: "%+.0f dB", $0)).tag($0) }
                }
                .onChange(of: upmixLFE) { model.pushUpmixLevels() }
                .help("The LFE (the lows below the crossover); 0 dB: as loud as they were")
                Toggle("Upmix: L and R full range", isOn: $upmixFullRange)
                    .onChange(of: upmixFullRange) { model.pushUpmixLevels() }
                    .help("L and R keep their lows (not high-passed): for speakers without a subwoofer crossover – the LFE then plays the lows once more")
            #endif
            Button("Input mixer…") { model.showMixer() }
        }
        ResetSection(category: .mixer)
    }
}

struct EffectsSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.hideAppleAudioUnits) private var hideAppleAudioUnits = false
    @AppStorage(Keys.effectsWindowCurveHeight) private var curveHeight: Double = 110

    var body: some View {
        // The effect state as bindings once (each `Bindable(model.effectState)` is a lookup the
        // type checker resolves anew).
        @Bindable var effects = model.effectState
        Section("Effects") {
            Toggle("Show gain staging (input/output gain and meters per effect)", isOn: $effects.showGainStaging)
            LabeledContent("EQ curve height in the effects window") {
                Slider(value: $curveHeight, in: 60 ... 300).frame(width: 180)
            }
        }
        #if JSFX
            Section("JSFX") {
                Toggle("Hide JSFX that don't process audio", isOn: $effects.hideNonAudioJSFX)
                Toggle("Hide graphics-only JSFX", isOn: $effects.hideGraphicsOnlyJSFX)
                FolderRows(folders: model.jsfxFolders) { model.removeJSFXFolder($0) }
                Button("Add a JSFX folder…") { model.addJSFXFolder() }
            }
        #endif
        #if AUDIO_UNITS
            Section {
                Toggle("Hide Apple's Audio Units", isOn: $hideAppleAudioUnits)
                FolderRows(folders: model.auFolders) { model.removeAudioUnitFolder($0) }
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
                FolderRows(folders: model.clapFolders) { model.removeCLAPFolder($0) }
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

/// Plugin folders, each with a button to remove it.
private struct FolderRows: View {
    let folders: [String]
    let remove: (String) -> Void

    var body: some View {
        ForEach(folders, id: \.self) { folder in
            HStack {
                Text(folder).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Remove") { remove(folder) }
            }
        }
    }
}

/// Where chains or presets are saved and read from, in order: REAPER's folder, MasterChain's,
/// folders you added. Saved in the first usable one.
private struct FolderOrderSection: View {
    @Environment(RouterModel.self) private var model
    let presets: Bool

    var body: some View {
        let order = model.folderOrder(presets)
        let kind = presets ? FolderOrder.presets : FolderOrder.chains
        let saveFolder = kind.saveFolder
        Section {
            ForEach(Array(order.enumerated()), id: \.element) { index, entry in
                let folder = kind.folder(of: entry)
                HStack {
                    VStack(alignment: .leading) {
                        HStack(spacing: 4) {
                            Text(title(entry))
                            if folder == saveFolder {
                                Text("Saved here").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(folder?.path ?? String(localized: "REAPER isn't installed"))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { model.moveFolder(entry, by: -1, presets: presets) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                        .help("Move up")
                    Button { model.moveFolder(entry, by: 1, presets: presets) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == order.count - 1)
                        .help("Move down")
                    if !FolderOrder.defaultEntries.contains(entry) {
                        Button("Remove") { model.removeFolder(entry, presets: presets) }
                    }
                }
                .buttonStyle(.borderless)
            }
            Button(presets ? "Add a presets folder…" : "Add a chains folder…") { model.addFolder(presets: presets) }
        } header: {
            Text(presets ? "Preset folders" : "Chain folders")
        } footer: {
            Text(presets
                ? "Presets (REAPER's preset files) are saved in the first folder and read from all of them. The same name with the same content shows once, else with the folder's name after it."
                : "Chains (.RfxChain) are saved in the first folder and read from all of them. The same name with the same content shows once, else with the folder's name after it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func title(_ entry: String) -> String {
        FolderOrder.title(of: entry)
    }
}

/// What saved chains take along and what the pairs start with; where chains and presets are.
struct ChainSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section("Saving and loading chains") {
            Toggle("Save the effects' window positions with the chain", isOn: Bindable(model.effectState).saveWindowsWithChains)
            Toggle("Restore the effects' window positions when loading", isOn: Bindable(model.effectState).restoreWindowsWithChains)
            #if !MINIMAL
                Toggle("Save and restore the chain's single view (window, layout)", isOn: Bindable(model.effectState).rackWindowsWithChains)
            #endif
            Text("Every effect is saved with all its settings, its gain staging and dry/wet; bypass and auto gain with the chain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            ForEach(model.chainPairs, id: \.self) { pair in
                Picker(model.outputPairTitle(pair), selection: Binding(
                    get: { model.startupChain(for: pair) ?? "" },
                    set: { model.setStartupChain($0.isEmpty ? nil : $0, for: pair) },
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
        FolderOrderSection(presets: false)
        FolderOrderSection(presets: true)
        Section("Folders") {
            Button("Show chains folder") { model.revealChainsFolder() }
            Button("Show presets folder") { model.revealPresetsFolder() }
            #if AUDIO_UNITS
                Button("Show Audio Unit presets folder") { model.revealAudioUnitFolder() }
            #endif
            Button("Show scenes folder") { model.revealScenesFolder() }
        }
        ResetSection(category: .chains)
    }
}

struct RackSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section("Windows") {
            Toggle("Glass windows", isOn: Bindable(model.viewState).glassWindows)
            Toggle("Minimal title bars", isOn: Bindable(model).minimalTitleBars)
            Toggle("Reduce graphics load", isOn: Bindable(model.viewState).reduceGraphics)
            Picker("Meters refresh", selection: Bindable(model.viewState).meterFrameRate) {
                ForEach([5, 10, 15, 20, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
            }
            Picker("Plugin graphics at most", selection: Bindable(model.viewState).graphicsFrameRate) {
                ForEach([10, 15, 20, 30, 60], id: \.self) { Text("\($0) fps").tag($0) }
            }
            Text("Fewer frames leave the Mac more time for the audio. \"Reduce graphics load\" and the real-time mode lower them further (meters 10, plugin graphics 15).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        ResetSection(category: .racks)
    }
}

struct SceneSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.sceneCrossfade) private var crossfade = 0.0

    var body: some View {
        Section("Scenes") {
            Toggle("Save and load window layout with scenes", isOn: Bindable(model.viewState).sceneIncludesWindows)
            Toggle("Save and load display settings with scenes", isOn: Bindable(model.viewState).sceneIncludesDisplay)
            Picker("Crossfade when a scene is loaded", selection: $crossfade) {
                Text("Off").tag(0.0)
                ForEach([0.5, 1.0, 2.0, 5.0], id: \.self) { seconds in
                    Text(verbatim: seconds.formatted() + " s").tag(seconds)
                }
            }
            .help("Levels move to the scene's over this time; chains and routing switch under a short dip of the outputs")
            Button("Save scene…") { model.saveScene() }
                .disabled(model.selectedDevice == nil)
            Button("Show scenes folder") { model.revealScenesFolder() }
        }
        ResetSection(category: .scenes)
    }
}

struct AdvancedSettings: View {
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
        Section {
            HStack {
                Button("Back up everything…") { model.createBackup() }
                Button("Restore a backup…") { model.restoreBackup() }
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("One file (.tar.xz) with the settings, the current state, scenes, chains, presets, plugin states and the plugins they use – for a Mac with the Audio Units, for Linux with the JSFX – to set MasterChain up the same on another computer.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Audio") {
            Button("Restart audio") {
                model.stop()
                model.start()
            }
            .disabled(!model.audioState.isRunning)
            Button("Make all MasterChain devices anew") { model.recreateMasterChainDevices() }
                .help("Removes MasterChain's devices and creates them again (when applications no longer find them)")
        }
    }
}

/// Remote control: OSC with REAPER's addresses, MIDI controllers learned onto them.
struct RemoteSettings: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.oscEnabled) private var oscEnabled = false
    @AppStorage(Keys.oscPort) private var oscPort = 8000
    @AppStorage(Keys.oscHost) private var oscHost = ""
    @AppStorage(Keys.oscSendPort) private var oscSendPort = 9000
    @AppStorage(Keys.oscPatternFile) private var patternFile = ""
    @AppStorage(Keys.oscFeedbackTracks) private var feedbackTracks = 0
    @AppStorage(Keys.remoteVolumeOverlay) private var volumeOverlay = true
    @AppStorage(Keys.midiEnabled) private var midiEnabled = false
    @AppStorage(Keys.midiInput) private var midiInput = ""
    @AppStorage(Keys.midiOutput) private var midiOutput = ""
    @State private var learnAddress = ""
    @State private var learning = false

    private func apply() {
        model.remoteControl?.configure()
    }

    /// What a controller can be learned onto.
    private var learnable: [(title: String, address: String)] {
        model.remoteControl?.learnableAddresses() ?? []
    }

    var body: some View {
        Section {
            Toggle("Receive OSC", isOn: $oscEnabled)
            if oscEnabled {
                TextField("Port", value: $oscPort, format: .number.grouping(.never))
                HStack {
                    TextField("Send feedback to", text: $oscHost, prompt: Text("the device that sends"))
                    TextField("Port", value: $oscSendPort, format: .number.grouping(.never))
                        .frame(width: 90)
                }
                TextField("Feedback for tracks", value: $feedbackTracks, format: .number.grouping(.never), prompt: Text("all"))
                    .help("How many tracks get feedback (names, levels, colours): 0 for all. For controllers with fewer channels.")
                HStack {
                    Text("Pattern file (.ReaperOSC)")
                    Spacer()
                    Text(patternFile.isEmpty ? String(localized: "MasterChain's (REAPER's addresses)") : URL(fileURLWithPath: patternFile).lastPathComponent)
                        .foregroundStyle(.secondary)
                    Button("Choose…") { choosePatternFile() }
                    if !patternFile.isEmpty {
                        Button("Default") { patternFile = "" }
                    }
                }
                Button("Save MasterChain's pattern file…") { savePatternFile() }
            }
            Toggle("Show the volume overlay", isOn: $volumeOverlay)
                .help("When OSC or MIDI sets a level, as for the volume keys.")
        } header: {
            Text("OSC")
        } footer: {
            Text("REAPER's OSC addresses: layouts made for REAPER (TouchOSC, Open Stage Control …) work as they are, and a pattern file of REAPER's (.ReaperOSC) can be used. Tracks are numbered as in a REAPER project exported from the mixer – each mix, then its sources; the master is outputs 1/2. MasterChain's own: /masterchain/output/…, /masterchain/scene, /masterchain/mute.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section {
            Toggle("Use MIDI controllers", isOn: $midiEnabled)
            LinkedFadersNote()
            if midiEnabled {
                Picker("MIDI input", selection: $midiInput) {
                    Text("All").tag("")
                    ForEach(RemoteControl.midiEndpoints(inputs: true), id: \.self) { Text($0).tag($0) }
                }
                Picker("MIDI output", selection: $midiOutput) {
                    Text("None").tag("")
                    ForEach(RemoteControl.midiEndpoints(inputs: false), id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Picker("Learn a control", selection: $learnAddress) {
                        Text("Choose what it moves").tag("")
                        ForEach(learnable, id: \.address) { control in
                            Text(control.title).tag(control.address)
                        }
                    }
                    Button(learning ? "Move a control…" : "Learn") {
                        learning.toggle()
                        model.remoteControl?.learn(learning ? learnAddress : nil)
                    }
                    .disabled(learnAddress.isEmpty)
                }
                let _ = model.viewState.fileRevision
                let learned = model.remoteControl?.learnedControls() ?? []
                ForEach(learned.indices, id: \.self) { index in
                    HStack {
                        Text(learned[index].title)
                        Text(learned[index].address).monospaced().foregroundStyle(.secondary)
                        Spacer()
                        Button("Forget") { model.remoteControl?.forget(index); model.viewState.fileRevision += 1 }
                    }
                }
            }
        } header: {
            Text("MIDI")
        } footer: {
            Text("Learned controls move the same as OSC addresses; with an output chosen, motor faders and LEDs follow.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.viewState.fileRevision) { learning = model.remoteControl?.learning != nil && learning }
        .onChange(of: oscEnabled) { apply() }
        .onChange(of: oscPort) { apply() }
        .onChange(of: oscHost) { apply() }
        .onChange(of: oscSendPort) { apply() }
        .onChange(of: patternFile) { apply() }
        .onChange(of: feedbackTracks) { apply() }
        .onChange(of: midiEnabled) { apply() }
        .onChange(of: midiInput) { apply() }
        .onChange(of: midiOutput) { apply() }
        ResetSection(category: .remote)
    }

    private func choosePatternFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ReaperOSC")].compactMap(\.self)
        panel.directoryURL = Reaper.folder("OSC")
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            patternFile = url.path
        }
    }

    private func savePatternFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MasterChain.ReaperOSC"
        panel.directoryURL = Reaper.folder("OSC")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? RemoteControl.defaultPatternConfig.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// A note where faders are moved from outside (volume keys, controllers): linked faders move
/// their links along. Only while a link holds two strips or more.
struct LinkedFadersNote: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let links = model.mixerGroups.filter { $0.kind == .link && $0.members.count > 1 }
        if !links.isEmpty {
            Label {
                Text("Linked faders: moving one moves the others of its link too (\(links.map(\.name).joined(separator: ", "))).")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "link").foregroundStyle(.blue)
            }
            .help("Fader links are set in the mixer (a strip's Groups menu, the groups bar) and the matrix")
        }
    }
}
