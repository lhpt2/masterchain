import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// Settings → Audio → Delay compensation: a delay in ms per interface in use – and, as an
/// advanced option, per output of one – so interfaces with different latencies (and what comes
/// after them) sound at the same time.
struct DelayCompensationSection: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.delayPerOutput) private var perOutput = false

    /// The interfaces MasterChain plays on now: UID, name, output names.
    private var interfaces: [(uid: String, name: String, outputs: [String])] {
        if InterfaceCombination.isCombined(model.selectedUID) {
            return (InterfaceCombination.current?.members ?? []).map { member in
                let present = model.audioState.devices.first { $0.uid == member.uid }
                return (member.uid, present?.name ?? member.name, present?.channelNames ?? member.outputNames)
            }
        }
        guard let device = model.selectedDevice else { return [] }
        return [(device.uid, device.name, device.channelNames)]
    }

    var body: some View {
        let _ = model.viewState.fileRevision
        Section {
            Text("Interfaces take different times to get the sound out – their converters and drivers, and what comes after them (a wireless system, a speaker's own processing). Delay the faster ones so all sound together. Each output's latency (under its fader) includes its delay.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(interfaces, id: \.uid) { interface in
                DelayField(label: interface.name, uid: interface.uid, index: nil)
                if perOutput {
                    ForEach(interface.outputs.indices, id: \.self) { index in
                        DelayField(label: interface.outputs[index], uid: interface.uid, index: index)
                            .padding(.leading, 16)
                    }
                }
            }
            if interfaces.isEmpty {
                Text("No interface chosen.").foregroundStyle(.tertiary)
            }
            Toggle("Delay single outputs too (advanced)", isOn: $perOutput)
                .onChange(of: perOutput) { model.applyOutputDelays() }
                .help("A delay per output on top of its interface's – e.g. for speakers at different distances.")
            if let reference = model.delayReferenceName() {
                LabeledContent("Reference (0 ms, sounds latest)") { Text(reference).foregroundStyle(.secondary) }
            }
            HStack {
                Button("Set latest as reference") { model.setLatestOutputAsReference() }
                    .help("The output that sounds latest (the smallest delay) gets 0 ms; all others are lowered by as much, so they keep their differences – no output is delayed more than needed.")
                Button("Align to the slowest interface") { model.alignInterfaceDelays() }
                    .disabled(!model.audioState.isRunning || model.audioState.deviceLatencies.keys.filter { DelayCompensation.isAligned($0) }.count < 2)
                    .help("Sets each interface's delay from the output latencies the interfaces report, so all sound with the slowest. What comes after them isn't known – add that by hand: what you change after aligning stays as a correction the next time.")
                Spacer()
                Button("Reset") {
                    for interface in interfaces {
                        DelayCompensation.setInterface(interface.uid, 0)
                        for index in interface.outputs.indices {
                            DelayCompensation.setOutput(interface.uid, index: index, 0)
                        }
                    }
                    model.applyOutputDelays()
                    model.viewState.fileRevision += 1
                }
            }
        } header: {
            Text("Delay compensation")
        }
    }
}

/// One delay in ms: a whole interface's (`index` nil) or one of its outputs' (0-based).
private struct DelayField: View {
    @Environment(RouterModel.self) private var model
    let label: String
    let uid: String
    let index: Int?

    var body: some View {
        let _ = model.viewState.fileRevision
        let value = Binding<Double>(
            get: { index.map { DelayCompensation.output(uid, index: $0) } ?? DelayCompensation.interface(uid) },
            set: { ms in
                if let index {
                    DelayCompensation.setOutput(uid, index: index, ms)
                } else {
                    DelayCompensation.setInterface(uid, ms)
                }
                model.applyOutputDelays()
                model.viewState.fileRevision += 1
            },
        )
        LabeledContent(label) {
            HStack(spacing: 4) {
                // Your correction by hand on top of what the align button set (interfaces only).
                if index == nil, let aligned = DelayCompensation.aligned[uid] {
                    let correction = DelayCompensation.correction(uid)
                    Text(abs(correction) >= 0.05
                        ? String(format: "%.1f aligned %@ %.1f by hand", aligned, correction < 0 ? "−" : "+", abs(correction))
                        : String(format: "%.1f aligned", aligned))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("What “Align to the slowest interface” set last, and what you changed after it (kept when aligning again)")
                }
                // Whether "Align to the slowest interface" sets it (outputs: with delays per output).
                if index == nil || DelayCompensation.perOutput {
                    Toggle("Align", isOn: Binding(get: { DelayCompensation.isAligned(uid, index: index) },
                                                  set: { on in
                                                      DelayCompensation.setAligned(uid, index: index, on)
                                                      model.viewState.fileRevision += 1
                                                  }))
                        .toggleStyle(.checkbox)
                        .help(index == nil ? "Aligned by “Align to the slowest interface” (off: its delay stays)" : "Aligned with its interface (off: its delay in all stays when aligning)")
                }
                TextField("", value: value, format: .number.precision(.fractionLength(0 ... 2)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text("ms").foregroundStyle(.secondary)
                Stepper("", value: value, in: 0 ... DelayCompensation.maxMS, step: 0.5).labelsHidden()
            }
        }
        .accessibilityLabel(String(localized: "Delay of \(label)"))
    }
}
