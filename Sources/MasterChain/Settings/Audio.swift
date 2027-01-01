import AppKit
import Combine
import CoreAudio
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

struct AudioSettings: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section {
            Text("MasterChain plays on outputs of its own – the channels below, each on an interface's channel (or a placeholder). Routing, volumes, chains, scenes and names belong to these outputs, so they stay where they are whatever the hardware does.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ClockSampleRatePicker()
            StereoMixCapturePicker(title: Text("New applications come from"))
            HStack {
                Text(model.audioState.isRunning ? "MasterChain plays" : "MasterChain is stopped")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(model.audioState.isRunning ? "Stop" : "Start") { model.toggleRunning() }
            }
            Button("Reload interfaces") { model.reloadDevices() }
                .help("Reads the list of audio interfaces again (when one you connected, e.g. Bluetooth, doesn't show)")
        } header: {
            Text("Interface")
        }
        // Right after the interface: the combined interfaces and their channels.
        InterfaceCombinationSection()
        RealtimeSection()
        OperatingSafetySection()
        #if OWN_STREAMS && !MINIMAL
            OwnStreamsSection()
        #endif
        DelayCompensationSection()
        SafetySection()
        #if !MINIMAL
            ChannelNamesSection()
        #endif
        MasterChainDevicesSection()
        ResetSection(category: .audio)
    }
}

#if OWN_STREAMS
/// Each interface of the combination with its own clock (docs/OWN_AGGREGATE.md).
private struct OwnStreamsSection: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.ownOutputStreams) private var own = true
    @AppStorage(Keys.ownStreamsLowLatency) private var low = false

    var body: some View {
        Section("Interfaces with their own clock") {
            Toggle("Each combined interface plays on its own clock", isOn: $own)
                .onChange(of: own) {
                    if model.audioState.isRunning {
                        model.start()
                    }
                }
            if own {
                Picker("Safety margin", selection: $low) {
                    Text("Safe").tag(false)
                    Text("Low latency").tag(true)
                }
                .help("How much each interface's resampler keeps waiting: safe (4 ms for jitter, room for interfaces with large buffers coming later) or low (1 ms, a dropout more likely)")
                .onChange(of: low) {
                    if model.audioState.isRunning {
                        model.start()
                    }
                }
            }
            if own, model.audioState.isRunning {
                Ticking(.half) {
                    ForEach(model.router.output.streams, id: \.uid) { stream in
                        let status = stream.status()
                        let name = (model.audioState.devices.first { $0.uid == stream.uid }?.name ?? stream.uid)
                            + (stream.fold ? String(localized: " (fallback)") : "")
                        // Its whole latency: the interface's own (with its buffer) and the wait.
                        let latency = Double((model.audioState.deviceLatencies[stream.uid]?.output ?? 0) + stream.target) / stream.engineRate * 1000
                        LabeledContent(name) {
                            Text(String(format: "latency %.0f ms · waiting %.0f ms (keeps %.0f) · buffer %.0f ms · %+lld ppm · dropouts %llu",
                                        latency,
                                        Double(status.fill) / stream.engineRate * 1000,
                                        Double(stream.target) / stream.engineRate * 1000,
                                        Double(stream.deviceFrames) / stream.deviceRate * 1000,
                                        status.ppm, status.underruns))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        // Its inputs: the same wait the other way round (in its own frames).
                        if let input = stream.inputStatus() {
                            LabeledContent(String(localized: "\(name) – inputs")) {
                                Text(String(format: "latency %.0f ms · waiting %.0f ms · %+lld ppm · dropouts %llu",
                                            Double(stream.target) / stream.engineRate * 1000 + Double(stream.deviceFrames) / stream.deviceRate * 1000,
                                            Double(input.fill) / stream.deviceRate * 1000,
                                            input.ppm, input.underruns))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Text("Instead of one aggregate device of all interfaces, MasterChain runs on the clock of what it captures and hands each interface its sound through a resampler that follows the interface's clock. Only with combined interfaces; their inputs come the same way, with the same wait. Off: the one aggregate device as before, as a fallback.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
#endif

/// MasterChain's devices other applications play to: whether and how many are made by default.
private struct MasterChainDevicesSection: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.masterChainDevicesByDefault) private var byDefault = true
    @AppStorage(Keys.masterChainDeviceCount) private var count = MasterChainDevices.defaultCount
    @AppStorage(Keys.systemOutputOnMasterChain) private var systemOnMasterChain = true
    @AppStorage(Keys.masterChainBaseDevice) private var base = ""

    var body: some View {
        Section("MasterChain devices") {
            Toggle("System output on “MasterChain System” while running", isOn: $systemOnMasterChain)
                .onChange(of: systemOnMasterChain) {
                    if model.audioState.isRunning {
                        model.start()
                    } else if !systemOnMasterChain {
                        model.restoreSystemOutput()
                    }
                }
            Text("Why: MasterChain takes what applications play from the system output. Is that an interface and you unplug it, macOS switches the system output to another device – MasterChain has to follow it and sets its capture up anew (a dropout). “MasterChain System” is never unplugged and keeps its channels, so nothing has to change. The one before comes back when MasterChain quits or this is off. The device is always there and can't be removed.")
                .font(.caption)
                .foregroundStyle(.secondary)
            // (Minimal: no mixes to route MasterChain devices into – only the system output one.)
            #if !MINIMAL
            Picker("Made on", selection: $base) {
                Text("Automatic").tag("")
                ForEach(MasterChainDevices.baseCandidates(avoiding: nil), id: \.uid) { device in
                    Text("\(device.name) (\(device.channels) channels)").tag(device.uid)
                }
            }
            .onChange(of: base) {
                if model.audioState.isRunning {
                    model.start()
                }
            }
            Text("They have this device's outputs: an application plays surround to them only if it has enough (e.g. BlackHole 16ch for 7.1). Not the interface MasterChain plays on – there, automatic is used.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Make the MasterChain devices by default (at launch)", isOn: $byDefault)
                .onChange(of: byDefault) { model.masterChainDevicesSettingChanged() }
            Stepper(value: $count, in: 1 ... MasterChainDevices.maxCount) {
                LabeledContent("How many", value: "\(count)")
            }
            .disabled(!byDefault)
            .onChange(of: count) { model.masterChainDevicesSettingChanged() }
            let devices = MasterChainDevices.usable()
            LabeledContent("Devices", value: "\(devices.count) of \(MasterChainDevices.count)")
            HStack {
                Button("Create") { model.createMasterChainDevices() }
                    .disabled(devices.count >= MasterChainDevices.count)
                Button("Add a MasterChain device") { model.addMasterChainDevice() }
                    .disabled(MasterChainDevices.count >= MasterChainDevices.maxCount)
            }
            Text("Rename and remove them in the mixer's menu “MasterChain devices”. Fewer than there are now: the extra ones stay until you remove them there.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        }
    }
}

/// Settings → Audio: several interfaces as one device ("MasterChain Combined"), in an order of
/// your choice – its outputs and inputs are numbered in that order; one that isn't there keeps
/// its channels as silent placeholders. Other applications can play to it too.
/// Which of an interface's channels are put on MasterChain's when it is added to the combination.
enum AddedChannels: String {
    case outputs, inputs, both, none

    func adds(inputs: Bool) -> Bool {
        self == .both || self == (inputs ? .inputs : .outputs)
    }
}

struct InterfaceCombinationSection: View {
    @Environment(RouterModel.self) private var model
    /// An interface added: its outputs, inputs, both or none put on MasterChain's channels, at
    /// the end.
    @AppStorage(Keys.combinationAddsChannels) private var addsChannels = AddedChannels.none
    /// What is being edited (the model's; applied in one go).
    private var combination: InterfaceCombination {
        model.audioState.editedInterfaceCombination ?? InterfaceCombination.current ?? InterfaceCombination()
    }

    var body: some View {
        Section {
            Text("Several interfaces as one device. Its outputs and inputs are its own (below): each on an interface's channel or a placeholder – they keep their numbers whatever the interfaces have or whether they are there. The order here is the aggregate device's (for other applications); the clock interface sets the timing.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(Array(combination.members.enumerated()), id: \.element.id) { index, member in
                HStack {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(member.name)
                        let live = combination.liveChannels(of: member)
                        Text(live.map { String(localized: "\($0.outputs) outputs, \($0.inputs) inputs") }
                            ?? String(localized: "not there – its channels play nowhere"))
                            .font(.caption)
                            .foregroundStyle(live == nil ? Color.orange : Color.secondary)
                    }
                    Spacer()
                    if combination.clock(among: combination.presentUIDs.isEmpty ? [member.uid] : combination.presentUIDs) == member.uid {
                        Label("Clock", systemImage: "metronome")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("This interface gives the clock now (the first in the clock priority that is there)")
                    }
                    if !InterfaceCombination.isPlaceholder(member.uid) {
                        Button {
                            change { combination in
                                for inputs in [false, true] {
                                    combination.appendChannels(of: member, inputs: inputs)
                                }
                            }
                        } label: { Image(systemName: "plus.rectangle.on.rectangle") }
                            .help("Add its channels as outputs and inputs of MasterChain (those not on one yet), at the end")
                    }
                    Button { change { $0.members.swapAt(index, index - 1) } } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                    Button { change { $0.members.swapAt(index, index + 1) } } label: { Image(systemName: "chevron.down") }
                        .disabled(index == combination.members.count - 1)
                    Button(role: .destructive) { change { $0.members.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                        .help("Take it out of the combination (the combined device's channels on it play nowhere then)")
                }
                .buttonStyle(.borderless)
            }
            HStack {
                let available = model.audioState.devices.filter { device in
                    !InterfaceCombination.isCombined(device.uid) && !combination.members.contains { $0.uid == device.uid }
                }
                Menu("Add an interface") {
                    ForEach(available) { device in
                        Button(device.name) {
                            change {
                                let member = InterfaceCombination.Member(uid: device.uid, name: device.name,
                                                                         outputNames: device.channelNames, inputNames: device.inputNames)
                                // Its channels at the end of MasterChain's (as chosen), or none
                                // yet: put them on its channels below (or with its button).
                                $0.members.append(member)
                                for inputs in [false, true] where addsChannels.adds(inputs: inputs) {
                                    $0.appendChannels(of: member, inputs: inputs)
                                }
                            }
                        }
                    }
                    if available.isEmpty {
                        Text("No other interfaces")
                    }
                }
                .fixedSize()
                Spacer()
                Picker("Then add", selection: $addsChannels) {
                    Text("Its outputs").tag(AddedChannels.outputs)
                    Text("Its inputs").tag(AddedChannels.inputs)
                    Text("Its outputs and inputs").tag(AddedChannels.both)
                    Text("Nothing").tag(AddedChannels.none)
                }
                .fixedSize()
                .help("An interface added: its channels put at the end of MasterChain's outputs, inputs or both – or none (put them on its channels yourself)")
            }
            if !combination.members.isEmpty {
                ClockPriorityList(combination: combination, change: change)
                Toggle("Also as a device for other applications", isOn: Binding(get: { combination.publishes },
                                                                                set: { on in change { $0.publishesDevice = on } }))
                    .help("An aggregate device “\(InterfaceCombination.name)” of the interfaces there, as Core Audio has them. MasterChain itself plays on the combination as set up here either way – its channels, placeholders and counts don't depend on that device.")
            }
        } header: {
            Text("Combined interfaces")
        }
        if model.interfaceCombinationEdited {
            Section {
                HStack {
                    Label("Changes not applied yet – audio is set up anew once, when they are.", systemImage: "pencil.circle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Revert") { model.audioState.editedInterfaceCombination = nil }
                    Button("Apply") { model.applyEditedInterfaceCombination() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        if !combination.members.isEmpty {
            Section {
                // Outputs and inputs side by side, equally wide (also when one has fewer).
                HStack(alignment: .top, spacing: 16) {
                    // Inputs left, outputs right.
                    CombinedChannelsColumn(combination: combination, inputs: true) { channels in change { $0.setChannels(channels, inputs: true) } }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    Divider()
                    CombinedChannelsColumn(combination: combination, inputs: false) { channels in change { $0.setChannels(channels, inputs: false) } }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                Button("Set up from the interfaces in order") {
                    change { combination in
                        // Your names stay with the numbers.
                        for inputs in [false, true] {
                            let names = combination.channels(inputs: inputs).map(\.name)
                            var list = InterfaceCombination.inOrder(combination.members, inputs: inputs)
                            for number in list.indices where number < names.count {
                                list[number].name = names[number]
                            }
                            combination.setChannels(list, inputs: inputs)
                        }
                    }
                }
                .help("All channels of the interfaces, one after the other (replaces both lists)")
            } header: {
                Text("Channels of the combined device")
            } footer: {
                Text("The combined device's own channels, numbered as listed – whatever the interfaces have. A placeholder, or an interface's channel that isn't there, plays nowhere. A name of your own replaces the interface's everywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// An edit: kept as edited – applied in one go with "Apply" or when the settings close.
    private func change(_ edit: (inout InterfaceCombination) -> Void) {
        var edited = combination
        // The channels as they are: adding, moving or removing an interface doesn't add, move
        // or remove any of MasterChain's (an older combination had them follow its interfaces).
        if edited.outputChannels == nil {
            edited.outputChannels = combination.channels(inputs: false)
        }
        if edited.inputChannels == nil {
            edited.inputChannels = combination.channels(inputs: true)
        }
        edit(&edited)
        if let clock = edited.clockUID, !edited.members.contains(where: { $0.uid == clock }) {
            edited.clockUID = nil
        }
        edited.clockPriority = edited.clockPriority?.filter { uid in edited.members.contains { $0.uid == uid } }
        model.audioState.editedInterfaceCombination = edited
    }
}

/// The combination's clock priority: the first interface of the list that is there gives the
/// clock; when it goes or comes back, audio is set up anew with the next one (or it again).
struct ClockPriorityList: View {
    let combination: InterfaceCombination
    let change: ((inout InterfaceCombination) -> Void) -> Void

    var body: some View {
        let order = combination.clockOrder
        if order.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text("Clock priority").font(.headline)
                ForEach(Array(order.enumerated()), id: \.element) { index, uid in
                    HStack {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(combination.members.first { $0.uid == uid }?.name ?? uid)
                        if !InterfaceCombination.isPresent(uid) {
                            Text("(not there)").font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        Button { move(order, from: index, to: index - 1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0)
                        Button { move(order, from: index, to: index + 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == order.count - 1)
                    }
                    .buttonStyle(.borderless)
                }
                Text("The first interface of the list that is there gives the clock the others follow. When it goes, the next one there takes over; when it comes back, it gives the clock again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func move(_ order: [String], from: Int, to: Int) {
        var new = order
        new.swapAt(from, to)
        change {
            $0.clockPriority = new
            $0.clockUID = new.first
        }
    }
}

/// Settings → Audio: names of your own for the interface's outputs and inputs (empty: the
/// driver's name or "Output n").
struct ChannelNamesSection: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        // The combined device's channels are named with its channel lists (above).
        if let device = model.selectedDevice, !InterfaceCombination.isCombined(device.uid) {
            Section {
                Text("Type a name of your own into a channel's field to rename it – it is used in the routing, the mixer and the menus instead of the driver's (shown grey). Empty: the driver's name again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // Inputs left, outputs right – as for the combined device.
                HStack(alignment: .top, spacing: 16) {
                    column(title: String(localized: "Inputs: \(device.inputNames.count)"), names: device.inputNames, device: device.uid, inputs: true)
                    Divider()
                    column(title: String(localized: "Outputs: \(device.channelNames.count)"), names: device.channelNames, device: device.uid, inputs: false)
                }
                Toggle("Write the names to the device too", isOn: Binding(get: { ChannelNaming.writesToDevice },
                                                                          set: { on in
                                                                              ChannelNaming.writesToDevice = on
                                                                              if on {
                                                                                  ChannelNaming.writeToDevice(device.uid)
                                                                              }
                                                                              model.refreshDevices()
                                                                          }))
                                                                          .help("Where the driver gives only standard names (\"Output 3\") and lets them be set, your names are set on the device itself – other applications see them too. Most drivers don't allow it.")
            } header: {
                Text("Channel names of “\(device.name)”")
            }
        }
    }

    private func column(title: String, names: [String], device: String, inputs: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(names.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                    ChannelNameField(device: device, channel: index + 1, inputs: inputs,
                                     placeholder: CA.deviceID(forUID: device).flatMap {
                                         CA.channelName($0, channel: index + 1, scope: inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput)
                                     } ?? (inputs ? String(localized: "Input \(index + 1)") : String(localized: "Output \(index + 1)")))
                        .textFieldStyle(.roundedBorder)
                        .id("\(inputs ? "in" : "out")\(device)\(index)")
                }
            }
            if names.isEmpty {
                Text("None").foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A name typed in, kept as it is typed (a moment after the last key), with Return and when the
/// field is left – whichever comes first. No label (in a form it would push the text to the
/// right): the default name as prompt, the text from the left. Follows `stored` while not being
/// edited.
struct SavedAsTypedField: View {
    let stored: String
    let placeholder: String
    /// Whether the text is a change to `stored` (to be saved).
    var isChange: (_ text: String, _ stored: String) -> Bool = { $0 != $1 }
    let save: (String) -> Void
    @State private var text = ""
    @State private var loaded = false
    @State private var pendingSave: DispatchWorkItem?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder))
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity)
            .focused($focused)
            .onAppear {
                text = stored
                loaded = true
            }
            .onChange(of: stored) { _, new in
                if !focused {
                    text = new
                }
            }
            .onChange(of: text) { _, new in
                guard loaded, isChange(new, stored) else { return }
                pendingSave?.cancel()
                let work = DispatchWorkItem { commit() }
                pendingSave = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
            }
            .onSubmit(commit)
            .onChange(of: focused) { _, isFocused in
                if !isFocused {
                    commit()
                }
            }
            .onDisappear(perform: commit)
    }

    private func commit() {
        pendingSave?.cancel()
        pendingSave = nil
        guard loaded, isChange(text, stored) else { return }
        save(text)
    }
}

/// One channel's own name.
struct ChannelNameField: View {
    @Environment(RouterModel.self) private var model
    let device: String
    let channel: Int
    let inputs: Bool
    /// Shown while it has no name of its own (default: "Output n" / "Input n").
    var placeholder: String?

    var body: some View {
        SavedAsTypedField(stored: ChannelNaming.name(device: device, channel: channel, inputs: inputs) ?? "",
                          placeholder: placeholder ?? (inputs ? String(localized: "Input \(channel)") : String(localized: "Output \(channel)"))) { text in
            ChannelNaming.set(text, device: device, channel: channel, inputs: inputs)
            ChannelNaming.writeToDevice(device)
            model.refreshDevices()
        }
    }
}

/// Your name for one of MasterChain's channels (combination): at once, no new audio setup.
struct CombinedChannelNameField: View {
    @Environment(RouterModel.self) private var model
    let number: Int
    let inputs: Bool
    let stored: String
    let placeholder: String

    var body: some View {
        SavedAsTypedField(stored: stored, placeholder: placeholder,
                          isChange: { text, stored in text.trimmingCharacters(in: .whitespaces) != stored }) { text in
            model.renameCombinedChannel(number, inputs: inputs, to: text)
        }
    }
}

/// The combined device's own outputs (or inputs): added and removed here, each on an
/// interface's channel or a placeholder, with a name of your own – the numbers stay whatever the
/// interfaces have.
struct CombinedChannelsColumn: View {
    @Environment(RouterModel.self) private var model
    let combination: InterfaceCombination
    let inputs: Bool
    /// The channels as changed (each interface channel on one of them only: where one was put
    /// anew, the channel that had it before becomes a placeholder).
    let onChange: ([InterfaceCombination.Channel]) -> Void

    var body: some View {
        let channels = combination.channels(inputs: inputs)
        VStack(alignment: .leading, spacing: 6) {
            let outputs = InterfaceCombination.outputLayout(channels)
            Text(inputs ? String(localized: "Inputs: \(channels.count)") : String(localized: "Outputs: \(outputs.count)"))
                .font(.headline)
            if inputs {
                ForEach(Array(channels.enumerated()), id: \.offset) { number, channel in
                    row(number, channel, channels, removable: true)
                }
                Button("Add an input") { onChange(channels + [.init()]) }
            } else {
                // The outputs: mono (one channel), stereo (a pair) or surround (several pairs).
                ForEach(Array(outputs.enumerated()), id: \.offset) { _, output in
                    self.output(output.pair, width: output.width, channels)
                }
                HStack {
                    Button("Add a stereo output") { edit { $0.appendOutput(width: 2) } }
                    Button("Add a mono output") { edit { $0.appendOutput(width: 1) } }
                    #if MULTICHANNEL
                        Menu("Add a surround output") {
                            ForEach(Self.surroundWidths, id: \.self) { width in
                                Button(Self.widthTitle(width)) { edit { $0.appendOutput(width: width) } }
                            }
                        }
                        .fixedSize()
                    #endif
                }
            }
        }
    }

    #if MULTICHANNEL
        private static let surroundWidths = InterfaceCombination.outputWidths.filter { $0 > 2 }
    #endif

    private static func widthTitle(_ width: Int) -> String {
        switch width {
        case 1: String(localized: "Mono")
        case 2: String(localized: "Stereo")
        case 4: String(localized: "4 channels (quad)")
        case 6: String(localized: "6 channels (5.1)")
        case 8: String(localized: "8 channels (7.1)")
        default: String(localized: "\(width) channels")
        }
    }

    /// An output: its name (the mixer's), mono, stereo or surround, its channels – each with
    /// your name for it and the interface channel it plays on.
    private func output(_ pair: Int, width: Int, _ channels: [InterfaceCombination.Channel]) -> some View {
        let first = 2 * pair
        let count = min(width, channels.count - first)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(model.outputPairName(pair) ?? String(localized: "Output \(pair + 1)"))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                #if MULTICHANNEL
                    Picker("", selection: Binding(get: { width }, set: { new in edit { $0.setOutputWidth(new, pair: pair) } })) {
                        ForEach(InterfaceCombination.outputWidths, id: \.self) { width in
                            Text(Self.widthTitle(width)).tag(width)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Mono: on one channel, (L + R) / 2. Stereo: on two. Surround: on more – the outputs after it become its channels")
                #else
                    Picker("", selection: Binding(get: { width == 1 }, set: { on in edit { $0.setMonoOutput(on, pair: pair) } })) {
                        Text("Stereo").tag(false)
                        Text("Mono").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Stereo: on two channels. Mono: on one, (L + R) / 2 – its second channel is free then")
                #endif
                Button(role: .destructive) { edit { $0.removeOutput(pair) } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this output (the ones after it move up)")
            }
            ForEach(0 ..< max(count, 0), id: \.self) { offset in
                row(first + offset, channels[first + offset], channels, removable: false)
            }
            if width > 2 {
                Text("Its channels in the order of a mix's (5.1: L, R, C, LFE, Ls, Rs)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    /// The outputs changed with the combination's own rules (mono outputs kept as pairs).
    private func edit(_ change: (inout InterfaceCombination) -> Void) {
        var edited = combination
        edited.setChannels(combination.channels(inputs: false), inputs: false)
        change(&edited)
        onChange(edited.channels(inputs: false))
    }

    /// One of MasterChain's channels: its number, your name for it, the interface channel.
    private func row(_ number: Int, _ channel: InterfaceCombination.Channel, _ channels: [InterfaceCombination.Channel],
                     removable: Bool) -> some View
    {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(number + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
                // Your name for MasterChain's channel: it stays with it whichever
                // interface channel it is put on (the interface channel's name shown grey).
                CombinedChannelNameField(number: number, inputs: inputs, stored: channel.name ?? "",
                                         placeholder: combination.interfaceChannelName(channel, inputs: inputs)
                                             ?? String(localized: "Placeholder"))
                    .id("\(inputs ? "in" : "out")\(number)")
                    .textFieldStyle(.roundedBorder)
                if removable {
                    Button(role: .destructive) {
                        var all = channels
                        all.remove(at: number)
                        onChange(all)
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove this channel (the ones after it move up)")
                }
            }
            Picker("", selection: Binding(get: { tag(channel) }, set: { new in
                var all = channels
                // The name stays with MasterChain's channel – also one given to the
                // interface channel it was on (taken onto it now).
                let name = all[number].name ?? all[number].device.flatMap { device in
                    all[number].index.flatMap { ChannelNaming.name(device: device, channel: $0 + 1, inputs: inputs) }
                }
                let mono = all[number].mono
                all[number] = Self.channel(from: new)
                all[number].name = name
                all[number].mono = mono
                onChange(InterfaceCombination.unique(all, keeping: number))
            })) {
                Text("Placeholder (plays nowhere)").tag("")
                ForEach(combination.members.filter { !InterfaceCombination.isPlaceholder($0.uid) }) { member in
                    let names = inputs ? member.inputNames : member.outputNames
                    if !names.isEmpty {
                        Divider()
                        ForEach(names.indices, id: \.self) { index in
                            // Already on another channel: said so (choosing it moves it here).
                            let other = channels.firstIndex { $0.device == member.uid && $0.index == index }
                            if let other, other != number {
                                Text(String(localized: "\(member.name): \(names[index]) (now on \(other + 1), moves here)"))
                                    .tag("\(member.uid)|\(index)")
                            } else {
                                Text("\(member.name): \(names[index])").tag("\(member.uid)|\(index)")
                            }
                        }
                    }
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .padding(.leading, 28)
        }
    }

    private func tag(_ channel: InterfaceCombination.Channel) -> String {
        guard let device = channel.device, let index = channel.index else { return "" }
        return "\(device)|\(index)"
    }

    private static func channel(from tag: String) -> InterfaceCombination.Channel {
        let parts = tag.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let index = Int(parts[1]) else { return .init() }
        return .init(device: parts[0], index: index)
    }
}

/// The sample rate of the interface that gives the clock (the output interface, the
/// combination's clock interface, an aggregate's main device). MasterChain follows it live.
struct ClockSampleRatePicker: View {
    @Environment(RouterModel.self) private var model
    @State private var refresh = 0

    private var clockUID: String? {
        let uid = model.selectedUID
        if InterfaceCombination.isCombined(uid) {
            return StereoRouter.subDevices(of: uid)?.main
        }
        return CA.aggregateSubDevices(ofUID: uid)?.main ?? uid
    }

    var body: some View {
        if let uid = clockUID, let id = CA.deviceID(forUID: uid) {
            let rates = CA.availableSampleRates(id)
            let current = CA.double(id, kAudioDevicePropertyNominalSampleRate) ?? 0
            let name = CA.string(id, kAudioObjectPropertyName) ?? uid
            if rates.count > 1 {
                Picker(String(localized: "Sample rate (clock: \(name))"), selection: Binding(get: { current }, set: { rate in
                    model.setClockSampleRate(rate, deviceID: id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { refresh += 1 }
                })) {
                    ForEach(rates, id: \.self) { rate in
                        Text(rate.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(rate / 1000)) kHz" : String(format: "%.1f kHz", rate / 1000)).tag(rate)
                    }
                }
                .id(refresh)
                .help("The interface that gives the clock plays at this rate; MasterChain and the plugins follow it")
            }
            Toggle("Sample rate changes set audio up anew", isOn: Bindable(model.audioState).sampleRateRestarts)
                .help("On (safer): a sample rate change – here or elsewhere, e.g. in Audio MIDI Setup – stops audio and sets it up anew at the new rate. Off: MasterChain follows it live (no gap, but some interfaces and plugins don't take that well).")
        }
    }
}

/// Real-time mode: a small audio buffer (low latency) and fewer screen updates; what adds
/// latency besides (the plugins' own).
/// Safety mute: outputs far too loud go silent (REAPER has it too).
struct SafetySection: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        Section {
            Toggle("Mute outputs that go far too loud", isOn: Bindable(model).safetyMute)
            Picker("Limit", selection: Bindable(model).safetyLimitDB) {
                ForEach([0.0, 3, 6, 12, 18], id: \.self) { db in
                    Text(String(format: "%+.0f dBFS", db)).tag(db)
                }
            }
            .disabled(!model.safetyMute)
        } header: {
            Text("Safety")
        } footer: {
            Text("An output pair whose level goes over the limit goes silent at once – feedback or a plugin gone wild can't blow speakers or ears – and stays so until you let it play again (the mixer and the menu say so).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct RealtimeSection: View {
    @Environment(RouterModel.self) private var model

    private func ms(_ frames: Int) -> String {
        let rate = model.router.sampleRate > 0 ? model.router.sampleRate : 48000
        return String(format: "%.1f ms", Double(frames) / rate * 1000)
    }

    var body: some View {
        Section {
            Toggle("Real-time mode", isOn: Bindable(model).realtimeMode)
            Text("A small audio buffer for low latency (playing live, monitoring). Meters and plugin graphics then refresh less often, so the Mac has its time for the audio. If it crackles, take a larger buffer.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.realtimeMode {
                Picker("Buffer", selection: Bindable(model).realtimeBufferFrames) {
                    ForEach([32, 64, 128, 256, 512, 1024, 2048], id: \.self) { frames in
                        Text("\(frames) – \(ms(frames))").tag(frames)
                    }
                }
            }
            if model.runningBufferFrames > 0 {
                LabeledContent("Buffer now") {
                    Text("\(model.runningBufferFrames) – \(ms(model.runningBufferFrames))")
                }
            }
            let plugins = model.latentPlugins
            if !plugins.isEmpty {
                LabeledContent("Plugin latency (longest chain)") { Text(ms(model.longestChainLatency)) }
                ForEach(plugins.prefix(6), id: \.id) { plugin in
                    LabeledContent(model.pluginWindowTitle(plugin.id)) { Text(ms(plugin.frames)) }
                        .font(.caption)
                }
                Text("These plugins delay the sound themselves (lookahead, linear phase …). For the lowest latency, choose their low-latency setting or bypass them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Real-time")
        }
    }
}
