import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// A mix as in REAPER's mixer: a strip per source, then the mix's own strip.
struct MixGroup: View {
    @Environment(RouterModel.self) private var model
    let index: Int
    let mix: InputMix
    @State private var targeted = false

    @AppStorage(Keys.mixerShowsIdleDevices) private var showsIdleDevices = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            // MasterChain devices nothing plays to are hidden (unless asked for); checked every
            // two seconds.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                // (What plays in no mix of its own – "Everything else" – plays as it is: no strip.)
                let sources = mix.sources.filter { $0.kind != .others }
                let shown = showsIdleDevices ? sources : sources.filter { !model.isIdleDevice($0.kind) }
                HStack(alignment: .top, spacing: 4) {
                    ForEach(shown) { source in
                        SourceStrip(mix: mix, source: source)
                    }
                    // No sources yet: the add strip, wider, says how they get here.
                    AddSourceStrip(mix: mix, hint: !shown.isEmpty ? nil : model.isNewAppMix(mix.id)
                        ? Text("Applications without a rule of their own arrive here when they play. Click to add a source, or drag one here.")
                        : Text("No sources yet. Click to add an application, inputs or a MasterChain device – or drag one here from another mix."))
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
                    editorHelp: Text("The mix's effect chain (on the sum of its sources), in the effects window"),
                    onRack: { model.showMixRack(mix.id) },
                    onEditor: { model.openMixChain(mix.id) })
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
    @AppStorage(Keys.advancedChannels) private var advancedChannels = false

    var body: some View {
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
            }

            MixFXList(mix: mix)

            FaderHeightHandleIfLists()
            PanControl(pan: mix.pan, stereo: true, name: model.displayName(ofMix: mix.id)) { pan in
                model.updateMix(mix.id) { $0.pan = pan }
            }
            .midiLearnable(.mix(mix.id), .pan)

            HStack(spacing: 4) {
                MuteButton(muted: mix.muted) {
                    model.updateMix(mix.id) { $0.muted.toggle() }
                }
                .midiLearnable(.mix(mix.id), .mute)
                SoloButton(solo: mix.solo, help: Text("Solo: only the soloed mixes play")) {
                    model.updateMix(mix.id) { $0.solo.toggle() }
                }
                if advancedChannels || mix.mono {
                    Toggle(isOn: Binding(get: { mix.mono }, set: { on in model.updateMix(mix.id) { $0.mono = on } })) {
                        Text("Mono").font(.caption2.weight(.semibold))
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .tint(.orange)
                    .help("A mono mix: (L + R) / 2 on both sides, after its chain – on a single output, only once")
                }
            }

            FaderArea {
                VerticalFader(db: mix.volumeDB, range: InputMix.volumeRange,
                              help: Text("Volume of the mix (double-click: 0 dB)"),
                              name: model.displayName(ofMix: mix.id),
                              retroAccent: model.mixChain(of: mix.id).flatMap { model.pairColor($0) } ?? .red)
                { db in
                    model.updateMix(mix.id) { $0.volumeDB = db }
                }
                .midiLearnable(.mix(mix.id), .volume)
                MixMeters(index: index)
            }

            LevelAndLoudness(db: mix.volumeDB, meterKey: "mix-\(index)") { model.router.mixLoudness(index) }
                .help(Text(verbatim: model.gainStages(of: mix)))

            // Where it plays, below its fader (as high in every strip: the faders line up).
            HStack(spacing: 4) {
                Text("Outputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
                OutputPairsMenu(mix: mix)
            }
            .frame(maxWidth: .infinity, minHeight: stripFooterHeight, maxHeight: stripFooterHeight, alignment: .topLeading)
        }
        .modifier(StripBackground(highlighted: true, tint: model.mixChain(of: mix.id).flatMap { model.pairColor($0) },
                                  key: "mix-\(mix.id.uuidString)"))
        .contextMenu {
            Button("Rename…") { renameMix() }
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

/// The output pairs a mix plays on – the same as the mixes button in the menu bar.
struct OutputPairsMenu: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.advancedChannels) private var advancedChannels = false
    let mix: InputMix

    /// The points that put the mix (left and right together) on one output of a pair.
    private static func sideBits(_ side: Int) -> Int {
        side == 0 ? InputMix.RouteBit.leftToLeft | InputMix.RouteBit.rightToLeft
            : InputMix.RouteBit.leftToRight | InputMix.RouteBit.rightToRight
    }

    var body: some View {
        Menu {
            if advancedChannels {
                Section("Single outputs (mix in mono)") {
                    ForEach(0 ..< model.channelCount, id: \.self) { channel in
                        let pair = channel / 2
                        let bits = mix.mono ? (channel % 2 == 0 ? InputMix.RouteBit.leftToLeft : InputMix.RouteBit.leftToRight)
                            : Self.sideBits(channel % 2)
                        let current = mix.routes(onPair: pair)
                        let on = current & bits == bits
                        Button {
                            model.updateMix(mix.id) { mix in
                                mix.setRoutes(on ? current & ~bits : current | bits, onPair: pair)
                            }
                        } label: {
                            let title = "\(channel + 1)"
                            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                }
                Section("Pairs (stereo)") {
                    pairButtons
                }
            } else {
                pairButtons
            }
        } label: {
            Text(outputsTitle).font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("Output pairs the mix plays on – through their effect chains")
    }

    @ViewBuilder private var pairButtons: some View {
            ForEach(0 ..< model.pairCount, id: \.self) { pair in
                let on = mix.routes(onPair: pair) == InputMix.RouteBit.straight
                Button {
                    model.updateMix(mix.id) { mix in
                        mix.setRoutes(on ? 0 : InputMix.RouteBit.straight, onPair: pair)
                    }
                } label: {
                    let title = model.outputPairTitle(pair)
                    if on {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
    }

    private var outputsTitle: String {
        let pairs = mix.outputPairs.filter { $0 < model.pairCount }
        if pairs.isEmpty {
            return String(localized: "No outputs")
        }
        return pairs.map { pair in
            let bits = mix.routes(onPair: pair)
            guard advancedChannels, bits != InputMix.RouteBit.straight else { return model.numberedPairLabel(pair) }
            // Single outputs: their numbers.
            let left = bits & Self.sideBits(0) != 0, right = bits & Self.sideBits(1) != 0
            return [left ? "\(2 * pair + 1)" : nil, right ? "\(2 * pair + 2)" : nil].compactMap(\.self).joined(separator: ", ")
        }.joined(separator: ", ")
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
