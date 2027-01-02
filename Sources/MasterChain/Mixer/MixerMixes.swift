import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// A mix as in REAPER's mixer: a strip per source, then the mix's own strip (folded: only that).
struct MixGroup: View {
    @Environment(RouterModel.self) private var model
    let index: Int
    let mix: InputMix
    @State private var targeted = false

    @AppStorage(Keys.mixerShowsIdleDevices) private var showsIdleDevices = false
    @AppStorage(Keys.mixerShowsIdleSources) private var showsIdleSources = true

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            if !model.isCollapsed(mix: mix.id) {
                // MasterChain devices nothing plays to are hidden (unless asked for); checked every
                // two seconds.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    // (What plays in no mix of its own – "Everything else" – plays as it is: no strip.)
                    let sources = mix.sources.filter { $0.kind != .others }
                    let shown = sources.filter { source in
                        !model.isGoneMasterChainDevice(source.kind) && (showsIdleDevices || !model.isIdleDevice(source.kind)) && (showsIdleSources || !model.isIdleApp(source.kind))
                    }
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(shown) { source in
                            // More than two channels: a column per channel in one strip.
                            // (Into a stereo mix: as two channels.)
                            #if MULTICHANNEL
                                if source.strips == 1 || mix.stereo || source.intoStereo {
                                    SourceStrip(mix: mix, source: source)
                                } else {
                                    MultichannelSourceStrip(mix: mix, source: source)
                                }
                            #else
                                SourceStrip(mix: mix, source: source)
                            #endif
                        }
                        // No sources yet: the add strip, wider, says how they get here.
                        AddSourceStrip(mix: mix, hint: !shown.isEmpty ? nil : model.isNewAppMix(mix.id)
                            ? Text("Applications without a rule of their own arrive here when they play. Click to add a source, or drag one here.")
                            : Text("No sources yet. Click to add an application, inputs or a MasterChain device – or drag one here from another mix."))
                    }
                }
            }
            MixStrip(index: index, mix: mix)
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: targeted ? 2 : 1))
        // Sources dragged from other mixes, applications from the stereo mix.
        .dropDestination(for: String.self) { items, _ in
            model.dropInMixer(items, on: mix.id)
        } isTargeted: { targeted = $0 }
    }
}

/// A mix's own effect chain in its strip (on the sum of its sources, before its pan and fader;
/// the stereo mix's on all of it).
struct MixFXList: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        StripFXList(chainIndex: model.mixChain(of: mix.id), effects: model.sourceChainEntry(RouterModel.mixChainKey(mix.id)).effects,
                    stripID: mix.id, place: "mixer-own-\(mix.id.uuidString)",
                    rackHelp: Text("The mix's effect chain in a window of its own (a column or a row)"),
                    editorHelp: Text("The mix's effect chain (on the sum of its sources), in the Effects tab"),
                    onRack: { model.showMixRack(mix.id) },
                    onEditor: { if let chain = model.mixChain(of: mix.id) { model.showEffectsTab(chain: chain) } })
        {
            EmptyView()
        }
    }
}

/// The mix's own strip: outputs, mute, volume fader with meters, name; where it can be routed.
struct MixStrip: View {
    @Environment(RouterModel.self) private var model
    let index: Int
    let mix: InputMix

    var body: some View {
        strip
            // Touched: the effects tab shows its chain.
            .simultaneousGesture(TapGesture().onEnded { model.touchMix(mix.id) })
            .modifier(SelectableStrip(ref: .mix(mix.id)))
    }

    private var strip: some View {
        VStack(spacing: 4) {
            StripHeader {
                // Everything else plays here: a screen.
                Image(systemName: model.playsEverythingElse(mix.id) ? "desktopcomputer" : "slider.vertical.3").resizable().scaledToFit()
                    // Dragged onto another mix: put before it (on the stereo mix: at the end).
                    .draggable(RouterModel.mixDragPrefix + mix.id.uuidString)
                    .help("Drag onto another mix to put it there")
            } title: {
                HStack(spacing: 2) {
                    // Its color (any routing entity can have one).
                    if let chain = model.mixChain(of: mix.id) {
                        PairColorDot(pair: chain)
                    }
                    RecallSafeBadge(key: RouterModel.recallSafeKey(mix: mix.id))
                    MixNameField(mix: mix)
                }
            }
            // New applications arrive here (marked), and the pin that docks it on the left.
            HStack(spacing: 3) {
                CollapseToggle(mix: mix)
                if model.isNewAppMix(mix.id) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Applications that start playing without a rule arrive here")
                }
                if model.playsEverythingElse(mix.id) {
                    Image(systemName: "desktopcomputer")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(Text(RouterModel.everythingElseHelp))
                }
                DockToggle(mix: mix.id)
                if let post = model.mixPostChain(of: mix.id) {
                    PostFaderButton(chain: post)
                }
            }

            MixFXList(mix: mix)

            FaderHeightHandleIfLists()
            MixPan(mix: mix)

            MixButtons(mix: mix)

            FaderArea { MixFader(mix: mix, index: index) }

            LevelAndLoudness(db: mix.volumeDB, meterKey: "mix-\(index)") { model.router.mixLoudness(index) }
                .help(Text(verbatim: model.gainStages(of: mix)))

            // Where it plays, below its fader (as high in every strip: the faders line up).
            HStack(spacing: 4) {
                Text("Outputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
                OutputPairsMenu(mix: mix)
                #if MULTICHANNEL
                    ChannelMatrixButton(mix: mix)
                #endif
                Spacer(minLength: 0)
                VolumeKeysToggle(strip: mix.id)
            }
            .frame(maxWidth: .infinity, minHeight: stripFooterHeight, maxHeight: stripFooterHeight, alignment: .topLeading)
        }
        .modifier(StripBackground(highlighted: true, tint: model.mixChain(of: mix.id).flatMap { model.pairColor($0) },
                                  key: "mix-\(mix.id.uuidString)"))
        .contextMenu {
            SelectionMenu(ref: .mix(mix.id))
            Button("Rename…") { renameMix() }
            Button(model.isCollapsed(mix: mix.id) ? "Show its sources" : "Hide its sources") {
                model.setCollapsed(!model.isCollapsed(mix: mix.id), mix: mix.id)
            }
            Divider()
            Button("Effects…") { model.openMixChain(mix.id) }
            #if !MINIMAL
                Button("Single view…") { model.showMixRack(mix.id) }
            #endif
            if let post = model.mixPostChain(of: mix.id) {
                Button("Post-fader effects…") { model.showEffectsEditor(pair: post) }
            }
            // As many channels as its widest source: its chains on each pair of them or each alone.
            #if MULTICHANNEL
            Toggle("Chains on each channel alone (\(mix.channels) channels)", isOn: Binding(
                get: { mix.chainsPerChannel }, set: { model.setChainsPerChannel(mix.id, $0) }))
            Toggle("Stereo output (multichannel sources as two channels)", isOn: Binding(
                get: { mix.stereo }, set: { on in model.updateMix(mix.id) { $0.stereo = on } }))
            #endif
            Divider()
            let position = model.mixerOrder.firstIndex(of: mix.id) ?? 0
            Button("Move left") { model.moveMix(mix.id, by: -1) }
                .disabled(position == 0)
            Button("Move right") { model.moveMix(mix.id, by: 1) }
                .disabled(position >= model.mixerOrder.count - 1)
            Divider()
            MixRoleToggles(mix: mix.id)
            Divider()
            RecallSafeToggle(key: RouterModel.recallSafeKey(mix: mix.id))
            MixGroupsMenu(mix: mix.id)
            Divider()
            Button("Delete the mix", role: .destructive) { model.removeMix(mix.id) }
                .disabled(model.inputMixes.count <= 1)
        }
    }

    private func renameMix() {
        if let name = askForNewName(String(localized: "Rename “\(model.mixName(index))”"), current: mix.name) {
            model.updateMix(mix.id) { $0.name = name }
        }
    }
}

/// A mix in the mixer by its ID.
struct MixerMixGroup: View {
    @Environment(RouterModel.self) private var model
    let id: UUID

    var body: some View {
        if let index = model.inputMixes.firstIndex(where: { $0.id == id }) {
            MixGroup(index: index, mix: model.inputMixes[index])
        }
    }
}

/// A mix docked on the mixer's left (one at a time), or among the others.
struct DockToggle: View {
    @Environment(RouterModel.self) private var model
    let mix: UUID

    var body: some View {
        let docked = model.dockedMix == mix
        Button {
            model.mixerState.dockedMixID = docked ? nil : mix
        } label: {
            Image(systemName: docked ? "pin.fill" : "pin")
                .font(.caption2)
        }
        .buttonStyle(.borderless)
        .help(docked ? Text("Docked on the mixer's left (click: among the other mixes)")
            : Text("Dock on the mixer's left: it stays in view while the others scroll"))
    }
}

/// In a mix's menu: whether new applications arrive here, and whether everything else plays
/// here (each can be several mixes; the last one stays).
struct MixRoleToggles: View {
    @Environment(RouterModel.self) private var model
    let mix: UUID

    var body: some View {
        let arrives = model.isNewAppMix(mix)
        Button {
            model.setNewAppMix(mix, !arrives)
        } label: {
            if arrives {
                Label("New applications come here", systemImage: "checkmark")
            } else {
                Text("New applications come here")
            }
        }
        .disabled(arrives && model.newAppMixes.count <= 1)
        let plays = model.playsEverythingElse(mix)
        Button {
            model.setPlaysEverythingElse(mix, !plays)
        } label: {
            if plays {
                Label("Everything else plays here", systemImage: "checkmark")
            } else {
                Text("Everything else plays here")
            }
        }
        .disabled(plays && model.everythingElseMixes.count <= 1)
    }
}

/// Where new applications go, as a menu of the mixes (several can be chosen; one stays).
struct NewAppMixesMenu: View {
    @Environment(RouterModel.self) private var model
    var prefix: String?

    var body: some View {
        let chosen = model.newAppMixes
        Menu {
            ForEach(model.mixerOrder, id: \.self) { id in
                let on = chosen.contains(id)
                Button {
                    model.setNewAppMix(id, !on)
                } label: {
                    if on {
                        Label(model.displayName(ofMix: id), systemImage: "checkmark")
                    } else {
                        Text(model.displayName(ofMix: id))
                    }
                }
                .disabled(on && chosen.count <= 1)
            }
        } label: {
            let names = chosen.map { model.displayName(ofMix: $0) }.joined(separator: ", ")
            Text(prefix.map { "\($0) \(names)" } ?? names)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help("The mixes applications that start playing without a rule arrive in (one strip in each, the same chain) – several can be chosen")
    }
}

/// A mix's name, edited in place: taken over without spaces at its start and end when the
/// field is left or Return is pressed (while typing, spaces between words stay possible).
struct MixNameField: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    @State private var draft = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        // Its name; a double-click edits it (Return or clicking elsewhere keeps it, Escape not).
        if editing {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain)
                .focused($focused)
                .onAppear { DispatchQueue.main.async { focused = true } }
                .onSubmit(commit)
                .onExitCommand { editing = false }
                .onChange(of: focused) {
                    if !focused, editing {
                        commit()
                    }
                }
        } else {
            let own = !mix.name.isEmpty
            Text(model.displayName(ofMix: mix.id))
                .foregroundStyle(own ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    draft = own ? mix.name : ""
                    editing = true
                }
                .help("Double-click to rename")
        }
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        if name != mix.name {
            model.updateMix(mix.id) { $0.name = name }
        }
    }
}

#if MULTICHANNEL
/// Each channel of a mix onto any output channels: a matrix in a popover (rows: its channels,
/// columns: the output channels).
struct ChannelMatrixButton: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "square.grid.3x3").font(.caption)
        }
        .buttonStyle(.borderless)
        .help("Its channels onto the output channels and into the other mixes' channels, each on its own")
        .popover(isPresented: $shown) {
            let outputs = 2 * model.pairCount
            // The other mixes as targets (nested): a column per channel of each.
            let others = model.inputMixes.filter { $0.id != mix.id }
            ScrollView([.horizontal, .vertical]) {
                Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                    GridRow {
                        Text("")
                        Text("Outputs").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).gridCellColumns(outputs)
                        ForEach(others) { other in
                            Text(model.displayName(ofMix: other.id)).font(.caption2.weight(.semibold)).lineLimit(1)
                                .gridCellColumns(other.channels)
                        }
                    }
                    GridRow {
                        Text("")
                        ForEach(0 ..< outputs, id: \.self) { output in
                            // A mono output's placeholder: its left channel's number, dimmed.
                            let routed = model.routedOutput(output)
                            Text("\(routed + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                .opacity(routed == output ? 1 : 0.4)
                                .help(Text(verbatim: model.outputChannelName(output)) + Text(verbatim: " – ") + Text(verbatim: model.outputPairTitle(output / 2)))
                        }
                        ForEach(others) { other in
                            ForEach(0 ..< other.channels, id: \.self) { channel in
                                Text(InputMix.channelName(channel, of: other.channels)).font(.caption2).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                    }
                    // Its channels as the mixer shows it: L/R while its wide sources are hidden.
                    let rows = model.showsWide(mix) ? mix.channels : 2
                    ForEach(0 ..< rows, id: \.self) { channel in
                        GridRow {
                            Text(InputMix.channelName(channel, of: rows)).font(.caption).gridColumnAlignment(.trailing)
                            ForEach(0 ..< outputs, id: \.self) { output in
                                // A mono output's right channel: its left one.
                                let routed = model.routedOutput(output)
                                let on = mix.outputs(ofChannel: channel).contains(routed)
                                Button {
                                    model.updateMix(mix.id) { $0.setOutput(routed, ofChannel: channel, !on) }
                                } label: {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(on ? Color.accentColor : Color.secondary.opacity(output / 2 % 2 == 0 ? 0.15 : 0.25))
                                        .frame(width: 16, height: 16)
                                }
                                .buttonStyle(.plain)
                                .help(Text(verbatim: "\(InputMix.channelName(channel, of: mix.channels)) → \(model.outputChannelName(output))"))
                                .accessibilityLabel(Text("\(InputMix.channelName(channel, of: mix.channels)) to output \(routed + 1)"))
                                .accessibilityValue(on ? Text("on") : Text("off"))
                            }
                            ForEach(others) { other in
                                ForEach(0 ..< other.channels, id: \.self) { to in
                                    nestCell(channel: channel, into: other, to: to)
                                }
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: 640, maxHeight: 420)
        }
    }

    /// One of its channels into a channel of another mix (not into one that plays into it).
    private func nestCell(channel: Int, into other: InputMix, to: Int) -> some View {
        let on = mix.targets(ofChannel: channel, intoMix: other.id, of: other.channels).contains(to)
        let loop = !mix.intoMixes.contains(other.id) && model.inputMixes.wouldNest(mix.id, into: other.id)
        return Button {
            model.updateMix(mix.id) { $0.setTarget(to, ofChannel: channel, intoMix: other.id, of: other.channels, !on) }
        } label: {
            RoundedRectangle(cornerRadius: 2)
                .fill(on ? (model.mixChain(of: other.id).flatMap { model.pairColor($0) } ?? Color.accentColor)
                    : Color.secondary.opacity(to / 2 % 2 == 0 ? 0.15 : 0.25))
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .disabled(loop)
        .opacity(loop ? 0.35 : 1)
        .help(loop ? Text("\(model.displayName(ofMix: other.id)) plays into this mix: that would be a loop")
            : Text("\(InputMix.channelName(channel, of: mix.channels)) into \(model.displayName(ofMix: other.id)) \(InputMix.channelName(to, of: other.channels))"))
        .accessibilityValue(on ? Text("on") : Text("off"))
    }
}
#endif

/// The output pairs a mix plays on – the same as the mixes button in the menu bar.
struct OutputPairsMenu: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        Menu {
            ForEach(0 ..< model.pairCount, id: \.self) { pair in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.toggleMix(mix.id, onPair: pair)
                } label: {
                    let title = model.outputPairTitle(pair)
                    if on {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
            // Every output at once (checked: it plays on all of them; again: on none).
            if model.pairCount > 1 {
                let all = (0 ..< model.pairCount).allSatisfy { mix.outputPairs.contains($0) }
                Button {
                    model.setMixOnAllOutputs(mix.id)
                } label: {
                    if all {
                        Label("All outputs", systemImage: "checkmark")
                    } else {
                        Text("All outputs")
                    }
                }
            }
            if model.inputMixes.count > 1 {
                Section("Into mixes (nested)") {
                    ForEach(Array(model.inputMixes.enumerated()).filter { $0.element.id != mix.id }, id: \.element.id) { index, other in
                        let on = mix.intoMixes.contains(other.id)
                        Button {
                            model.updateMix(mix.id) { mix in
                                mix.intoChannels[other.id.uuidString] = nil
                                mix.setRoutes(intoMix: other.id, on ? 0 : InputMix.RouteBit.straight)
                                // Linked channels: from 3 on onto the same ones there as well.
                                if !Stored.bool(Keys.routingMatrixSinglePoints, false) {
                                    mix.linkChannels(intoMix: other.id, of: other.channels)
                                }
                            }
                        } label: {
                            let title = model.mixName(index)
                            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                        // Not into a mix that plays into this one (a circle).
                        .disabled(!on && model.inputMixes.wouldNest(mix.id, into: other.id))
                    }
                }
            }
        } label: {
            Text(outputsTitle).font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("Output pairs the mix plays on – through their effect chains – and the mixes it plays into (nested, after its fader, before their chains)")
    }

    private var outputsTitle: String {
        let pairs = mix.outputPairs.filter { $0 < model.pairCount }
        // Nested: the mixes it plays into, after its pairs.
        let into = mix.intoMixes.compactMap { id in model.inputMixes.firstIndex(where: { $0.id == id }) }
            .map { "→ " + model.mixName($0) }
        if pairs.isEmpty, into.isEmpty {
            return String(localized: "No outputs")
        }
        return (pairs.map { model.numberedPairLabel($0) } + into).joined(separator: ", ")
    }
}

/// Recall Safe: loading a scene leaves this output or mix as it is.
struct RecallSafeToggle: View {
    @Environment(RouterModel.self) private var model
    let key: String

    var body: some View {
        let _ = model.mixerState.recallSafeVersion
        let on = model.recallSafe.contains(key)
        Button {
            model.setRecallSafe(!on, key: key)
        } label: {
            if on { Label("Recall Safe", systemImage: "checkmark") } else { Text("Recall Safe") }
        }
        .help("Loading a scene leaves this as it is")
    }
}

/// A lock in a strip's header while it is Recall Safe.
struct RecallSafeBadge: View {
    @Environment(RouterModel.self) private var model
    let key: String

    var body: some View {
        let _ = model.mixerState.recallSafeVersion
        if model.recallSafe.contains(key) {
            Image(systemName: "lock.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
                .help("Recall Safe: loading a scene leaves this as it is")
        }
    }
}

/// Folds a mix (only its own strip) or unfolds it (its sources' strips too).
struct CollapseToggle: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix

    var body: some View {
        let collapsed = model.isCollapsed(mix: mix.id)
        Button {
            model.setCollapsed(!collapsed, mix: mix.id)
        } label: {
            Image(systemName: collapsed ? "chevron.right" : "chevron.left")
                .font(.caption2)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(collapsed ? Text("Show the sources' strips (\(mix.sources.filter { $0.kind != .others }.count))") : Text("Hide the sources' strips: only the mix's own"))
        .accessibilityLabel(collapsed ? Text("Show sources") : Text("Hide sources"))
    }
}
