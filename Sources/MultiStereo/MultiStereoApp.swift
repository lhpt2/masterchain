import AppKit
import MultiStereoCore
import SwiftUI

@main
struct MultiStereoApp: App {
    @StateObject private var model = RouterModel()

    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environmentObject(model)
        } label: {
            Image(systemName: model.isRunning ? "hifispeaker.2.fill" : "hifispeaker.2")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MultiStereo").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.isRunning },
                    set: { $0 ? model.start() : model.stop() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            Picker("Output", selection: $model.selectedUID) {
                if model.selectedDevice == nil {
                    Text("– no device –").tag(model.selectedUID)
                }
                ForEach(model.devices) { device in
                    Text("\(device.name) (\(device.outputChannels) channels)").tag(device.uid)
                }
            }

            if let device = model.selectedDevice {
                RoutingView(device: device)
                Divider()
                VolumeView()
                Divider()
                EffectsSummaryView()
            }

            if let error = model.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Launch at login", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
            Toggle("Placement buttons in plugin windows", isOn: $model.showPlacementInPluginWindows)
                .toggleStyle(.checkbox)
                .help("Window, always on top or on desktop – in the title bar of each plugin window")

            HStack {
                Button("Refresh devices") { model.refreshDevices() }
                Spacer()
                Button("Quit") {
                    model.stop()
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
        .fitsWindowToContent()
    }
}

/// Switches a pair's whole effect chain on or off (bypass), keeping each effect's own setting.
struct ChainBypassToggle: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        let bypassed = model.isChainBypassed(pair)
        Button {
            model.setChainBypassed(!bypassed, for: pair)
        } label: {
            Image(systemName: "power")
                .foregroundStyle(bypassed ? Color.secondary : Color.green)
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .disabled(model.chain(for: pair).isEmpty)
        .help(bypassed ? Text("Effects of this pair are bypassed. Click to turn them on.")
                       : Text("Click to bypass all effects of this pair."))
    }
}

/// Effect chain summary per output pair, with a button to open the effects editor.
struct EffectsSummaryView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Effects").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if hasAnyGraphics {
                    Toggle("Graphics", isOn: $model.showGraphicsInMenu)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .help("Show the plugins' own graphics here")
                }
                Menu {
                    Button("All chains side by side") { model.showRack() }
                    Divider()
                    ForEach(0..<model.pairCount, id: \.self) { pair in
                        Button("Chain \(model.pairLabel(pair))") { model.showRack(pair: pair) }
                    }
                } label: {
                    Text("Rack")
                } primaryAction: {
                    model.showRack()
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .help("Open the rack: all chains side by side, or one chain per window – also usable as a desktop widget")
                Button("Edit…") { model.showEffectsEditor() }
                    .controlSize(.small)
            }
            ForEach(0..<model.pairCount, id: \.self) { pair in
                HStack(spacing: 6) {
                    ChainBypassToggle(pair: pair)
                    Button {
                        model.showEffectsEditor(pair: pair)
                    } label: {
                        HStack {
                            Text(model.pairLabel(pair))
                                .monospacedDigit()
                                .frame(width: 40, alignment: .leading)
                            Text(model.chainSummary(for: pair))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .strikethrough(model.isChainBypassed(pair))
                                .foregroundStyle(model.chain(for: pair).isEmpty || model.isChainBypassed(pair) ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if model.showGraphicsInMenu, !model.isChainBypassed(pair) {
                    ForEach(model.graphicsSlots(for: pair)) { slot in
                        if let renderer = model.graphicsRenderer(slot.id) {
                            JSFXGraphicsPanel(renderer: renderer, maxHeight: 150)
                                .opacity(slot.bypassed ? 0.5 : 1)
                        }
                    }
                }
            }
        }
    }

    private var hasAnyGraphics: Bool {
        (0..<model.pairCount).contains { !model.graphicsSlots(for: $0).isEmpty }
    }
}

/// Volume slider, mute and "follows volume keys" switch per output pair.
struct VolumeView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Volume").font(.subheadline).foregroundStyle(.secondary)

            ForEach(0..<model.pairCount, id: \.self) { pair in
                let volume = model.volume(for: pair)
                HStack(spacing: 8) {
                    Text(model.pairLabel(pair))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)

                    Button {
                        model.updateVolume(for: pair) { $0.muted.toggle() }
                    } label: {
                        Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 20)
                            .foregroundStyle(volume.muted ? Color.red : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .help(volume.muted ? Text("Unmute") : Text("Mute"))

                    Slider(value: Binding(
                        get: { volume.level },
                        set: { level in model.updateVolume(for: pair) { $0.level = level; $0.muted = false } }
                    ), in: 0...1)
                    .disabled(volume.muted)

                    Text("\(Int((volume.level * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)

                    Toggle(isOn: Binding(
                        get: { volume.followsVolumeKeys },
                        set: { follows in model.updateVolume(for: pair) { $0.followsVolumeKeys = follows } }
                    )) {
                        Image(systemName: "keyboard")
                    }
                    .toggleStyle(.button)
                    .disabled(!model.volumeKeysEnabled)
                    .help("Control this pair with the volume keys")
                }
            }

            Toggle("Control with volume keys", isOn: $model.volumeKeysEnabled)
                .toggleStyle(.checkbox)

            if model.needsAccessibilityPermission {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MultiStereo needs the Accessibility permission to use the volume keys.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                        .controlSize(.small)
                }
            }
        }
        .onAppear { model.ensureRoutes() }
    }
}

/// List of all outputs of the selected device with a source picker per channel.
struct RoutingView: View {
    @EnvironmentObject private var model: RouterModel
    let device: OutputDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Outputs").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Menu("Presets") {
                    Button("Stereo on all pairs (1/2, 3/4, …)") { model.apply(.stereoAllPairs) }
                    Button("Only 1/2") { model.apply(.firstPairOnly) }
                    Button("Mono (L+R) on all") { model.apply(.monoAll) }
                    Divider()
                    Button("All off") { model.apply(.allOff) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            // Up to 12 channels without a ScrollView (it would collapse to zero height in the
            // menu bar window); above that, scrollable with a fixed height.
            if channelCount <= 12 {
                rows
            } else {
                ScrollView { rows.padding(.trailing, 8) }
                    .frame(height: 320)
            }
        }
        .onAppear { model.ensureRoutes() }
    }

    private var channelCount: Int { min(device.outputChannels, StereoRouter.maxChannels) }

    private var rows: some View {
        VStack(spacing: 4) {
            ForEach(0..<channelCount, id: \.self) { channel in
                HStack(spacing: 8) {
                    Text(name(channel))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(model.source(for: channel) == .off ? .secondary : .primary)
                    Picker("", selection: Binding(
                        get: { model.source(for: channel) },
                        set: { model.setSource($0, for: channel) }
                    )) {
                        ForEach(ChannelSource.allCases) { source in
                            Text(LocalizedStringKey(source.label)).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)
                }
                .frame(height: 24)
                // Visually group pairs: 1/2 | 3/4 | …
                if channel % 2 == 1, channel < channelCount - 1 {
                    Divider().opacity(0.4)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func name(_ channel: Int) -> String {
        channel < device.channelNames.count ? device.channelNames[channel] : String(localized: "Output \(channel + 1)")
    }
}
