import AppKit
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

            Picker("Ausgabe", selection: $model.selectedUID) {
                if model.selectedDevice == nil {
                    Text("– kein Gerät –").tag(model.selectedUID)
                }
                ForEach(model.devices) { device in
                    Text("\(device.name) (\(device.outputChannels) Kanäle)").tag(device.uid)
                }
            }

            if let device = model.selectedDevice {
                Text("Stereosumme ausgeben auf:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), alignment: .leading)], alignment: .leading) {
                    ForEach(0..<min(device.pairCount, 64), id: \.self) { pair in
                        Toggle(label(for: pair, channels: device.outputChannels), isOn: Binding(
                            get: { model.isPairEnabled(pair) },
                            set: { model.setPair(pair, enabled: $0) }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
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

            Toggle("Bei Anmeldung starten", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)

            HStack {
                Button("Geräte aktualisieren") { model.refreshDevices() }
                Spacer()
                Button("Beenden") {
                    model.stop()
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func label(for pair: Int, channels: Int) -> String {
        let first = pair * 2 + 1
        return first + 1 <= channels ? "\(first)/\(first + 1)" : "\(first)"
    }
}
