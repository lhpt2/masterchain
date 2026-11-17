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
            }

            HStack {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $model.volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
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
