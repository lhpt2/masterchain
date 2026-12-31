import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// Always in view (the mixer's foot, the menu): how the audio thread keeps up – its load, the
/// dropouts – and the buffer; the latency of each output in its tooltip (and under each output in
/// the mixer). Click the dropouts to count from zero.
struct HealthStatusLine: View {
    @Environment(RouterModel.self) private var model
    var compact = false

    private var loadColor: Color {
        let load = model.audioState.cpuLoad
        return load >= 0.9 ? .red : load >= 0.7 ? .orange : .secondary
    }

    var body: some View {
        if model.audioState.isRunning {
            HStack(spacing: 10) {
                Label {
                    Text(String(format: compact ? "%.0f/%.0f %%" : "Ø %.0f · peak %.0f %%",
                                min(model.audioState.cpuLoadAverage, 9.99) * 100, min(model.audioState.cpuLoad, 9.99) * 100))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "cpu")
                }
                .foregroundStyle(loadColor)
                .help("Load of the audio thread in the last second, as a share of the time a cycle has: Ø the average cycle, peak the longest one. Single peaks come from plugins that compute in bursts or from macOS taking the core for a moment; only a peak near 100 % drops out – take a larger buffer (Settings → Audio → Real-time) or fewer plugins.")

                Button {
                    model.resetDropouts()
                } label: {
                    Label {
                        Text(compact ? "\(model.audioState.dropouts)" : String(localized: "Dropouts: \(model.audioState.dropouts)"))
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: model.audioState.dropouts > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    }
                    .foregroundStyle(model.audioState.dropouts > 0 ? Color.orange : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(dropoutHelp)

                if model.runningBufferFrames > 0 {
                    Text(bufferText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help(latencyHelp)
                }
            }
            .font(.caption)
            .lineLimit(1)
        }
    }

    private var dropoutHelp: Text {
        var text = String(localized: "Dropouts since audio was set up: cycles that came too late (crackles, gaps). Click to count from zero.")
        if let last = model.audioState.lastDropout {
            text += " " + String(localized: "Last: \(last.formatted(date: .omitted, time: .standard)).")
        }
        return Text(verbatim: text)
    }

    private var bufferText: String {
        let rate = model.router.sampleRate
        let frames = model.runningBufferFrames
        let khz = rate / 1000
        let ms = rate > 0 ? Double(frames) / rate * 1000 : 0
        return String(format: "%d @ %g kHz (%.1f ms)", frames, khz, ms)
    }

    /// Each output pair's latency.
    private var latencyHelp: Text {
        let lines = (0 ..< model.pairCount).compactMap { pair -> String? in
            guard let ms = model.outputLatencyMS(pair) else { return nil }
            return String(format: "%@: ≈ %.1f ms", model.entityLabel(pair), ms)
        }
        let head = String(localized: "Buffer: frames, sample rate, its time. Latency through MasterChain to each output (in, two buffers, plugins, the interface's output):")
        return Text(verbatim: ([head] + lines).joined(separator: "\n"))
    }
}

/// An output pair's latency, under its fader in the mixer.
struct OutputLatencyText: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        if let ms = model.outputLatencyMS(pair) {
            Text(String(format: "≈ %.1f ms", ms))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .help(Text(verbatim: String(localized: "Latency through MasterChain to these outputs. ") + model.outputLatencyParts(pair)))
        }
    }
}

/// Settings → Audio: the interface to play on while the chosen one is gone, and how audio keeps up.
struct OperatingSafetySection: View {
    @Environment(RouterModel.self) private var model
    @State private var fallback = ""
    @AppStorage(Keys.devicesByPort) private var devicesByPort = false

    var body: some View {
        Section {
            Picker("Fallback interface", selection: $fallback) {
                Text("None").tag("")
                ForEach(model.audioState.devices.filter { !InterfaceCombination.isCombined($0.uid) }, id: \.uid) { device in
                    Text(device.name).tag(device.uid)
                }
                if !fallback.isEmpty, !model.audioState.devices.contains(where: { $0.uid == fallback }) {
                    Text("(not connected)").tag(fallback)
                }
            }
            .onChange(of: fallback) { model.fallbackUID = fallback }
            Text("When the interface MasterChain plays on goes away, it plays on this one until it is back – then on it again. Without one, it waits and goes on by itself once the interface is back. (With a combination of interfaces, a missing one's outputs are silent while the others play on.)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let original = model.failoverFrom {
                Label(String(localized: "Playing on the fallback now, instead of \(original)."), systemImage: "arrow.triangle.swap")
                    .foregroundStyle(.orange)
            }
            Toggle("Silence applications while audio starts", isOn: Binding(
                get: { Stored.defaults.object(forKey: Keys.silenceWhileStarting) as? Bool ?? true },
                set: { Stored.defaults.set($0, forKey: Keys.silenceWhileStarting) },
            ))
            Text("On: while MasterChain sets audio up (at launch, after a change), applications are muted – nothing plays past it unprocessed. Off: they play straight to the output for that moment, as before.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Limiter after the post-fader chain", isOn: Binding(
                get: { model.router.limiterAfterPost },
                set: {
                    Stored.defaults.set($0, forKey: Keys.limiterAfterPost)
                    model.router.limiterAfterPost = $0
                },
            ))
            Text("Off (default): an output's limiter comes after its volume and before its post-fader chain. On: after the post-fader chain, last – nothing the chain adds goes over the ceiling.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Always use MasterChain's own output volume", isOn: Binding(get: { model.virtualOutputVolume },
                                                                            set: { model.virtualOutputVolume = $0 }))
            Text("Off: an output's fader sets the interface's own level (in its driver) where the interface has one for that channel; elsewhere MasterChain scales the signal. On: MasterChain always scales the signal and leaves the interfaces' levels as they are.")
                .font(.caption)
                .foregroundStyle(.secondary)
            // A speaker's own buttons move its output's fader (the interface's level): its links too.
            if !model.virtualOutputVolume {
                LinkedFadersNote()
            }
            Toggle("Tell identical interfaces apart by their USB port", isOn: $devicesByPort)
                .onChange(of: devicesByPort) { model.deviceListChanged() }
            Text("Off: an interface is recognized on whichever USB port it is plugged into – its channels, names and place in a combination go with it. On: two interfaces of the same model are told apart by their port, so each must stay on its own. (Interfaces with a serial number are always told apart.)")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Now") { HealthStatusLine() }
        } header: {
            Text("Operating safety")
        }
        .onAppear { fallback = model.fallbackUID }
    }
}
