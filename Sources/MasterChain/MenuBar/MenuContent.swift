import AppKit
import MasterChainCore
import SwiftUI

struct ContentView: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        if model.audioState.launched {
            menu
        } else {
            // Core Audio hasn't answered yet (right after login it can take a while): the menu
            // opens anyway and says so.
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("MasterChain").font(.headline)
                    Spacer()
                    ProgressView().controlSize(.small)
                }
                Text("Waiting for Core Audio (the audio system of macOS) – right after login this can take a moment.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack {
                    Spacer()
                    Button("Quit") { AppDelegate.quit() }
                }
            }
            .padding(14)
            .frame(width: 470)
            .fitsWindowToContent()
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MasterChain").font(.headline)
                Spacer()
                if model.audioState.isStarting {
                    // Set up off the main thread: the menu stays usable meanwhile.
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("", isOn: Binding(
                    get: { model.audioState.isRunning || model.audioState.isStarting },
                    set: { $0 ? model.start() : model.stop() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            ScenesMenu()

            StereoMixCapturePicker(title: Text("Redirect from"))

            // MasterChain's own outputs (Settings → Audio: their channels and the interfaces
            // behind them).
            HStack {
                let interfaces = InterfaceCombination.current?.members.filter { !InterfaceCombination.isPlaceholder($0.uid) } ?? []
                Text(String(localized: "Outputs: \(model.outputChannelCount) channels"))
                Text(interfaces.map(\.name).joined(separator: " + "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Interfaces…") { model.showSettings() }
                    .controlSize(.small)
            }

            if let device = model.selectedDevice {
                RoutingView(device: device)
                VolumeKeysView()
                Divider()
                EffectsSummaryView()
            }

            if model.audioState.systemOutputIsAggregate, model.captureDevice == nil {
                Label("The system output is an aggregate device: MasterChain only gets silence from it, and the apps stay muted. Set the system output (System Settings → Sound) to your audio interface; choose the aggregate device in MasterChain only.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let suggestion = model.audioState.suggestedSystemOutput {
                    Button("Use “\(suggestion.name)” as system output") { model.useSuggestedSystemOutput() }
                        .controlSize(.small)
                }
            }

            SafetyMuteBanner(compact: true)
            if let error = model.audioState.errorMessage {
                MessageBanner(text: error, compact: true)
            }
            if !model.viewState.clips.isEmpty {
                // the waveform with "!" in the menu bar: why it is there, and how it goes
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.exclamationmark").foregroundStyle(.red)
                    Text("A meter reached 0 dBFS (its clip lamp in the mixer is lit).")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show") { model.showMixer() }
                        .controlSize(.small)
                    Button("Reset") { model.viewState.clips.removeAll() }
                        .controlSize(.small)
                }
            }

            Divider()

            // One row: launching at login and the app's buttons.
            HStack {
                Toggle("Launch at login", isOn: Bindable(model).launchAtLogin)
                    .toggleStyle(.checkbox)
                Button("Refresh devices") { model.refreshDevices() }
                Spacer()
                Button("About") { AboutWindow.show() }
                Button("Quit") {
                    model.stop()
                    AppDelegate.quit()
                }
            }
        }
        .padding(14)
        // Wide enough for the outputs' names next to their routing (source, input, mixes).
        .frame(width: 470)
        .fitsWindowToContent()
    }
}

/// MasterChain scenes: the whole setup in one preset (outputs, volumes, chains, …).
struct ScenesMenu: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let states = model.savedScenes()
        Menu {
            Button("Save scene…") { model.saveScene() }
                .disabled(model.selectedDevice == nil)
            if !states.isEmpty {
                Section("Load") {
                    ForEach(states, id: \.url) { state in
                        // A settings scene changes only the settings: marked so.
                        if model.isSettingsScene(state.url) {
                            Button(String(localized: "\(state.name) (settings only)")) { model.loadScene(state.url) }
                        } else {
                            Button(state.name) { model.loadScene(state.url) }
                        }
                    }
                }
                // Only some of a scene's parts (asked which).
                let setups = states.filter { !model.isSettingsScene($0.url) }
                if !setups.isEmpty {
                    Menu("Load parts") {
                        ForEach(setups, id: \.url) { state in
                            Button(String(localized: "\(state.name)…")) { model.loadSceneParts(state.url) }
                        }
                    }
                }
                Menu("Delete") {
                    ForEach(states, id: \.url) { state in
                        Button(state.name) { model.deleteScene(state.url) }
                    }
                }
            }
            Divider()
            Menu {
                Button {
                    model.setStartupScene(nil)
                } label: {
                    if model.startupScene == nil { Label("Last state", systemImage: "checkmark") } else { Text("Last state") }
                }
                if !states.isEmpty {
                    Divider()
                    ForEach(states, id: \.url) { state in
                        Button {
                            model.setStartupScene(state.url.lastPathComponent)
                        } label: {
                            if model.startupScene == state.url.lastPathComponent {
                                Label(state.name, systemImage: "checkmark")
                            } else {
                                Text(state.name)
                            }
                        }
                    }
                }
            } label: {
                if let name = model.startupScene.map({ URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }) {
                    Text("At launch: \(name)")
                } else {
                    Text("At launch: last state")
                }
            }
            .help("What this audio interface starts with: the last state, or a saved scene with everything (it takes precedence over the pairs' launch chains)")
            Divider()
            Toggle("Save and load window layout with scenes", isOn: Bindable(model.viewState).sceneIncludesWindows)
                .help("Open FX, EQ and rack windows with their positions, sizes and placements")
            Toggle("Save and load display settings with scenes", isOn: Bindable(model.viewState).sceneIncludesDisplay)
                .help("Glass windows, minimal title bars, reduce graphics load, compact rack, gain staging, menu view")
            Divider()
            Button("Show scenes folder") { model.revealScenesFolder() }
        } label: {
            if let name = model.currentScene {
                // ✱: changed since the scene was loaded or saved.
                Text("Scene: \(model.isCurrentSceneModified ? name + " ✱" : name)")
            } else {
                Text("Scene: –")
            }
        }
        .help("MasterChain scenes: the whole setup in one preset – load, save, choose one for launch")
    }
}

/// What the stereo mix captures: the system output (it follows System Settings → Sound), every
/// interface, or one device (e.g. BlackHole, so only the apps playing there go through
/// MasterChain). In the menu bar, the mixer and the settings.
struct StereoMixCapturePicker: View {
    @Environment(RouterModel.self) private var model
    let title: Text

    var body: some View {
        Picker(selection: Bindable(model).captureUID) {
            Text(model.systemOutputName.map { String(localized: "System output (\($0))") } ?? String(localized: "System output"))
                .tag("")
            Text("All interfaces (every app, wherever it plays)").tag(RouterModel.captureAllDevices)
            if !model.captureUID.isEmpty, !model.capturesAllDevices, model.captureDevice == nil {
                Text("– device not connected –").tag(model.captureUID)
            }
            Divider()
            ForEach(model.audioState.devices) { device in
                Text(device.name).tag(device.uid)
            }
        } label: {
            title
        }
        .help("Where new applications come from: the apps playing to the system output (follows System Settings → Sound), the apps on every interface, or those playing to one device – e.g. BlackHole, so only they go through MasterChain")
    }
}
