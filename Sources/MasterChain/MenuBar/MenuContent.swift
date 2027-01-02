import AppKit
import MasterChainAudio
import MasterChainCore
import MasterChainModel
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

    private func glassToolbarItem(
        icon: String,
        title: LocalizedStringKey,
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .symbolRenderingMode(.hierarchical)

            Text(title)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .frame(width: 55, height: 45)
        .contentShape(RoundedRectangle(cornerRadius: 9))
    }

    // private func glassToolbarItem(
    //     icon: String,
    //     title: String,
    //     hasMenu: Bool = false
    // ) -> some View {
    //     VStack(spacing: 4) {
    //         Image(systemName: icon)
    //             .font(.system(size: 21, weight: .medium))
    //             .symbolRenderingMode(.hierarchical)
    //
    //         HStack(spacing: 3) {
    //             Text(title)
    //                 .font(.system(size: 10, weight: .medium))
    //
    //             if hasMenu {
    //                 Image(systemName: "chevron.down")
    //                     .font(.system(size: 8, weight: .semibold))
    //                     .foregroundStyle(.secondary)
    //             }
    //         }
    //         .fixedSize()
    //     }
    //     .foregroundStyle(.primary)
    //     .frame(width: 55, height: 45)
    //     .contentShape(RoundedRectangle(cornerRadius: 9))
    //     .background {
    //         RoundedRectangle(cornerRadius: 9)
    //             .fill(Color.primary.opacity(0.045))
    //     }
    // }

    #if !MINIMAL
        private var racksPopoverContent: some View {
            VStack(alignment: .leading, spacing: 8) {
                Text("Outputs")
                    .font(.headline)
                    .padding(.horizontal, 8)

                ForEach(model.chainPairs, id: \.self) { pair in
                    Button {
                        showRacksPopover = false
                        model.showRack(pair: pair)
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.split.3x1")
                            Text("Chain \(model.entityLabel(pair))")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(8)
                    }
                    .buttonStyle(.plain)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.04))
                    }
                }

                Divider()
                    .padding(.vertical, 4)

                Text("Mixes")
                    .font(.headline)
                    .padding(.horizontal, 8)

                ForEach(model.inputMixes) { mix in
                    Button {
                        showRacksPopover = false
                        model.showMixRack(mix.id)
                    } label: {
                        HStack {
                            Image(systemName: "slider.horizontal.3")

                            Text(
                                model.mixChain(of: mix.id).map {
                                    model.entityLabel($0)
                                } ?? mix.name,
                            )

                            Spacer()

                            Image(systemName: "arrow.up.right")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(8)
                    }
                    .buttonStyle(.plain)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.04))
                    }
                }
            }
            .padding(12)
            .frame(minWidth: 230)
        }

        @State private var showRacksPopover = false

    #endif

    private var settingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // GENERAL
            Text("General")
                .font(.headline)
                .padding(.horizontal, 8)

            Button {
                showSettingsPopover = false
                model.showSettings()
            } label: {
                Label("Setup…", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .buttonStyle(.plain)

            Button {
                showSettingsPopover = false
                model.showRules()
            } label: {
                Label("Rules/Defaults…", systemImage: "app.badge")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .buttonStyle(.plain)

            Divider()

            // EDITING
            Text("Editing")
                .font(.headline)
                .padding(.horizontal, 8)

            Button {
                model.undoHistory?.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("z", modifiers: .command)

            Button {
                model.undoHistory?.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("z", modifiers: [.command, .shift])

            Divider()

            // COLORS
            HStack {
                Text("Color by output pair")
                Spacer()
                Toggle("", isOn: Bindable(model.audioState).colorCodePairs)
                    .labelsHidden()
            }

            HStack {
                Text("Distinct colors automatically")
                Spacer()
                Toggle("", isOn: Bindable(model.audioState).distinctColors)
                    .labelsHidden()
            }
            .disabled(!model.audioState.colorCodePairs)

            // APPEARANCE
            HStack {
                Text("Glass windows")
                Spacer()
                Toggle("", isOn: Bindable(model.viewState).glassWindows)
                    .labelsHidden()
            }

            HStack {
                Text("Reduce graphics load")
                Spacer()
                Toggle("", isOn: Bindable(model.viewState).reduceGraphics)
                    .labelsHidden()
            }

            HStack {
                Text("Minimal title bars")
                Spacer()
                Toggle("", isOn: Bindable(model).minimalTitleBars)
                    .labelsHidden()
            }
        }
        .toggleStyle(.switch)
        .padding(14)
        .frame(width: 290)
    }

    @State private var showSettingsPopover = false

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
                    set: { $0 ? model.start() : model.stop() },
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            // Notices first: seen without scrolling.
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
            if model.viewState.outputClipped {
                // the waveform with "!" in the menu bar: why it is there, and how it goes
                // The buttons on a line of their own: next to the text they were squeezed to "…".
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "waveform.badge.exclamationmark").foregroundStyle(.red)
                        Text("An output reached 0 dBFS (its clip lamp in the mixer is lit).")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        Spacer()
                        #if !MINIMAL
                            Button("Show") { model.showMixer() }
                                .controlSize(.small)
                                .fixedSize()
                        #endif
                        Button("Reset") { model.viewState.clips.removeAll() }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }

            // How the audio keeps up (load, dropouts, buffer; the outputs' latency in its tooltip).
            HealthStatusLine()

            ScenesMenu()

            StereoMixCapturePicker(title: Text("Redirect from"))

            // Menu Toolbar with Effect, Racks, Overview, Settings and co.
            HStack {
                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    #if !MINIMAL
                    // OVERVIEW
                    Button {
                        model.showOverview()
                    } label: {
                        glassToolbarItem(
                            icon: "rectangle.split.3x1",
                            title: "Overview",
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Overview: columns of plugins with their graphics, the mixer below")
                    #endif

                    // EFFECTS (Minimal: only the built-in EQ can be added)
                    Button {
                        model.showEffectsEditor()
                    } label: {
                        glassToolbarItem(
                            icon: "slider.horizontal.3",
                            title: "Effects",
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Effects window")

                    #if !MINIMAL
                    // MIXER
                    Button {
                        model.showMixer()
                    } label: {
                        glassToolbarItem(
                            icon: "slider.vertical.3",
                            title: "Mixer",
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Input mixer: mixes of applications and inputs, each with its own effect chain")
                    #endif

                    #if !MINIMAL
                        // RACKS - opens custom popover
                        Button {
                            showRacksPopover.toggle()
                        } label: {
                            glassToolbarItem(
                                icon: "rectangle.split.3x1",
                                title: "Racks",
                            )
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showRacksPopover) {
                            racksPopoverContent
                        }
                        .help("Rack: the plugins of one chain in a window of their own – also usable as a desktop widget")
                    #endif

                    #if !MINIMAL
                        // GRAPH
                        Button {
                            model.showGraph()
                        } label: {
                            glassToolbarItem(
                                icon: "point.3.connected.trianglepath.dotted",
                                title: "Graph",
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Audio graph: sources → mixes → outputs; drag to reroute")
                    #endif

                    // SETTINGS - opens custom popover
                    Button {
                        showSettingsPopover.toggle()
                    } label: {
                        glassToolbarItem(
                            icon: "gearshape",
                            title: "Setup",
                        )
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showSettingsPopover) {
                        settingsPopoverContent
                    }
                    .help("More: color coding by output pair, glass windows")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                // .background {
                //     Capsule()
                //         .fill(.ultraThinMaterial)
                //         .overlay {
                //             Capsule()
                //                 .strokeBorder(
                //                     Color.primary.opacity(0.10),
                //                     lineWidth: 1
                //                 )
                //         }
                // }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)

            Divider()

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
                #if !MINIMAL
                    MenuMixesView()
                #endif
                VolumeKeysView()
                Divider()
                EffectsSummaryView()
            }

            Divider()

            // One row: launching at login and the app's buttons.
            HStack {
                Toggle("Launch at login", isOn: Bindable(model).launchAtLogin)
                    .toggleStyle(.checkbox)
                Button("Refresh devices") { model.reloadDevices() }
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
                // All but what sets audio up anew or needs MasterChain started again.
                let setupsNoRestart = states.filter { !model.isSettingsScene($0.url) }
                if !setupsNoRestart.isEmpty {
                    Menu("Load without audio restart") {
                        ForEach(setupsNoRestart, id: \.url) { state in
                            Button(state.name) { model.loadScene(state.url, withoutRestart: true) }
                        }
                    }
                    .help("The scene without what would set audio up anew or restart MasterChain: another capture, outputs on other interfaces, the other settings")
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
                    if model.startupScene == nil {
                        Label("Last state", systemImage: "checkmark")
                    } else {
                        Text("Last state")
                    }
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
