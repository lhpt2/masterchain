import AppKit
import MasterChainCore
import SwiftUI

/// Whether MasterChain shows its icon in the Dock: while one of its main windows (effects,
/// mixer) is open. Each window says when it opens and closes.
@MainActor
enum DockIcon {
    private static var windows = Set<String>()

    static func set(_ shown: Bool, for window: String) {
        if shown { windows.insert(window) } else { windows.remove(window) }
        NSApp.setActivationPolicy(windows.isEmpty ? .accessory : .regular)
    }
}

/// The input mixer: mixes of running applications and the interface's inputs, each with its
/// own levels and volume (each source with its own effect chain), in the style of REAPER's
/// mixer: vertical channel strips, a mix's sources followed by its own strip.
@MainActor
final class InputMixerWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(model: RouterModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: InputMixerView().environmentObject(model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Input Mixer")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 900, height: 520))
            window.setFrameAutosaveName("MasterChainInputMixer")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        DockIcon.set(true, for: "mixer")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() {
        window?.orderOut(nil)
        DockIcon.set(false, for: "mixer")
    }

    func windowWillClose(_ notification: Notification) {
        DockIcon.set(false, for: "mixer")
    }
}

struct InputMixerView: View {
    @EnvironmentObject private var model: RouterModel
    @State private var showsProcesses = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    model.addMix()
                } label: {
                    Label("New mix", systemImage: "plus")
                }
                .disabled(model.inputMixes.count >= InputMix.maxMixes)
                if !model.isRunning {
                    Label("MasterChain is stopped: the mixes play once it runs.", systemImage: "pause.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Button {
                    showsProcesses = true
                } label: {
                    Label("Audio processes…", systemImage: "list.bullet.rectangle")
                }
                .help("Diagnosis: every process that uses audio, and whether it plays now")
                Spacer()
                Text("Applications in a mix play only through it (taken out of the Mac's mix). A source's effect chain is shared by its mixes (it runs once), unless a mix gives it one of its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 420, alignment: .trailing)
            }
            GeometryReader { geo in
            HStack(alignment: .top, spacing: 10) {
                if model.inputMixes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "slider.vertical.3").font(.largeTitle).foregroundStyle(.secondary)
                        Text("No input mixes yet.").foregroundStyle(.secondary)
                        Button("Create a mix") { model.addMix() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                                MixGroup(index: index, mix: mix)
                            }
                        }
                        .padding(.bottom, 8)
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                Divider()
                // Always on the right, like a master strip: the Mac's mix.
                MainMixStrip()
                    .padding(.bottom, 8)
            }
            // Faders take at most 3/4 of a strip's height.
            .environment(\.stripFaderHeight, max(120, (geo.size.height - 28) * 0.75))
            }
        }
        .padding(14)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showsProcesses) {
            AudioProcessesView { showsProcesses = false }
        }
    }
}

/// Diagnosis: the processes Core Audio knows, with PID, bundle ID, executable and whether they
/// play or record right now (e.g. to see whether a browser plays each site in a process of its
/// own). Updated every second; can be copied as text.
private struct AudioProcessesView: View {
    let onClose: () -> Void
    @State private var onlyActive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio processes").font(.title3.weight(.semibold))
            Text("Every process that uses audio. ▶ plays now, ● records now. Compare the PIDs with Firefox's about:processes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Only processes that play or record", isOn: $onlyActive)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let all = CA.audioProcessInfos()
                let processes = onlyActive ? all.filter { $0.playing || $0.recording } : all
                VStack(alignment: .leading, spacing: 6) {
                    Table(processes) {
                        TableColumn("") { p in
                            Text((p.playing ? "▶" : "") + (p.recording ? "●" : ""))
                                .foregroundStyle(p.playing ? Color.green : Color.red)
                        }
                        .width(28)
                        TableColumn("PID") { p in Text(String(p.pid)).monospacedDigit() }
                            .width(60)
                        TableColumn("Bundle ID") { p in Text(p.bundleID).textSelection(.enabled) }
                        TableColumn("Executable") { p in Text(p.executable).textSelection(.enabled) }
                    }
                    HStack {
                        Button("Copy as text") {
                            let text = processes.map {
                                "\($0.pid)\t\($0.playing ? "plays" : "-")\t\($0.recording ? "records" : "-")\t\($0.bundleID)\t\($0.executable)"
                            }.joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                        Spacer()
                        Button("Close", action: onClose).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 720, height: 520)
    }
}

/// A mix as in REAPER's mixer: a strip per source, then the mix's own strip.
private struct MixGroup: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int
    let mix: InputMix
    @State private var targeted = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            ForEach(mix.sources) { source in
                SourceStrip(mix: mix, source: source)
            }
            AddSourceStrip(mix: mix)
            MixStrip(index: index, mix: mix)
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: targeted ? 2 : 1))
        // Sources dragged from other mixes, applications from the Mac's mix.
        .dropDestination(for: String.self) { items, _ in
            model.dropInMixer(items, on: mix.id)
        } isTargeted: { targeted = $0 }
    }
}

/// What a dragged source looks like.
private struct SourceDragPreview: View {
    @EnvironmentObject private var model: RouterModel
    let kind: MixSource.Kind

    var body: some View {
        HStack(spacing: 6) {
            SourceIcon(kind: kind).frame(width: 24, height: 24)
            Text(model.sourceName(kind)).font(.callout.weight(.semibold))
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
    }
}

/// The applications playing in the Mac's mix (in no input mix), to drag into a mix.
private struct MainMixApps: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let apps = model.mainMixApps()
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if apps.isEmpty {
                        Text("No applications").font(.caption).foregroundStyle(.tertiary)
                    }
                    ForEach(apps, id: \.bundleID) { app in
                        let kind = MixSource.Kind.app(bundleID: app.bundleID, name: app.name)
                        HStack(spacing: 4) {
                            SourceIcon(kind: kind).frame(width: 16, height: 16)
                            Text(app.name).font(.caption).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
                        .contentShape(Rectangle())
                        .draggable(RouterModel.MixerDrag.app(bundleID: app.bundleID, name: app.name).text) {
                            SourceDragPreview(kind: kind)
                        }
                        .help("Drag onto a mix to take it out of the Mac's mix")
                    }
                }
            }
        }
        .frame(height: 110)
    }
}

private struct StripFaderHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 240
}

extension EnvironmentValues {
    /// The most height a strip's fader takes (3/4 of the strip).
    var stripFaderHeight: CGFloat {
        get { self[StripFaderHeightKey.self] }
        set { self[StripFaderHeightKey.self] = newValue }
    }
}

/// The top of a strip: a large icon and the name.
private struct StripHeader<Icon: View, Title: View>: View {
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title

    var body: some View {
        VStack(spacing: 4) {
            icon.frame(width: 30, height: 30)
            title
                .font(.callout.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .frame(height: 70, alignment: .top)
    }
}

/// A strip's fader and meters, at most `stripFaderHeight` high.
private struct FaderArea<Content: View>: View {
    @Environment(\.stripFaderHeight) private var height
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) { content }
            .frame(maxHeight: height)
    }
}

/// A channel strip's frame.
private struct StripBackground: ViewModifier {
    var highlighted = false
    var width: CGFloat?

    func body(content: Content) -> some View {
        content
            .padding(6)
            .frame(width: width ?? (highlighted ? 124 : 108))
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 6).fill(highlighted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
    }
}

/// A source: its effect chain (shared by all its mixes), pan, mute, level fader with meter,
/// name.
private struct SourceStrip: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix
    let source: MixSource

    var body: some View {
        VStack(spacing: 6) {
            StripHeader {
                SourceIcon(kind: source.kind)
            } title: {
                Text(model.sourceName(source.kind))
            }
            .contentShape(Rectangle())
            // Drag it by its head onto another mix, or onto the Mac's mix to take it out.
            .draggable(RouterModel.MixerDrag.source(mix: mix.id, source: source.id).text) {
                SourceDragPreview(kind: source.kind)
            }
            .help(subtitle)

            SourceFXList(mix: mix, source: source)

            PanControl(pan: source.pan, stereo: source.kind.isStereo) { pan in
                model.updateSource(source.id, in: mix.id) { $0.pan = pan }
            }

            MuteButton(muted: source.muted) {
                model.updateSource(source.id, in: mix.id) { $0.muted.toggle() }
            }

            FaderArea {
                VerticalFader(db: source.gainDB, range: MixSource.gainRange) { db in
                    model.updateSource(source.id, in: mix.id) { $0.gainDB = db }
                }
                .help("Level in the mix (double-click: 0 dB)")
                SourceMeters(mixID: mix.id, source: source)
            }

            DecibelText(db: source.gainDB)
            Spacer(minLength: 0)
        }
        .modifier(StripBackground())
        .contextMenu {
            Button("Effects…") { openChain() }
            ChainChoiceMenu(mix: mix, source: source)
            Divider()
            Button("Remove from the mix", role: .destructive) { model.removeSource(source.id, from: mix.id) }
        }
    }

    private func openChain() {
        if let chain = model.sourceChain(of: source) { model.showEffectsEditor(pair: chain) }
    }

    private var subtitle: String {
        switch source.kind {
        case .app(let bundleID, _):
            return model.isAppRunning(bundleID) ? bundleID : String(localized: "\(bundleID) – not running")
        case .input: return String(localized: "Input of the interface (mono)")
        case .inputPair: return String(localized: "Inputs of the interface (stereo)")
        }
    }
}

/// A source's effect chain as in REAPER's mixer: the effects' names (click opens one), a
/// button for the effects window, the chain's power button.
private struct SourceFXList: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix
    let source: MixSource

    var body: some View {
        let chainIndex = model.sourceChain(of: source)
        let effects = model.sourceChainEntry(source.chainKey).effects
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                if let chainIndex { ChainBypassToggle(pair: chainIndex) }
                Text("FX").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                // Which chain: shared, or one of its own.
                Menu {
                    ChainChoiceMenu(mix: mix, source: source)
                } label: {
                    Image(systemName: source.chain == nil ? "link" : "link.badge.plus")
                        .font(.caption2)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(source.chain == nil
                      ? Text("Shared chain: the same effects in every mix this source is in (they run once)")
                      : Text("A chain of its own (\(model.mixNames(using: source.chainKey)))"))
                Spacer(minLength: 0)
                Button {
                    if let chainIndex { model.showEffectsEditor(pair: chainIndex) }
                } label: {
                    Image(systemName: "plus").font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("The source's effect chain, in the effects window")
            }
            ForEach(effects.prefix(5)) { slot in
                Button {
                    if let chainIndex { model.openEffect(slot.id, in: chainIndex) }
                } label: {
                    Text(model.slotName(slot))
                        .font(.caption2)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(slot.bypassed ? Color.secondary : Color.primary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 3)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.15)))
            }
            if effects.count > 5 {
                Text("+\(effects.count - 5)").font(.caption2).foregroundStyle(.secondary)
            }
            if effects.isEmpty {
                Text("No effects").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .frame(height: 96, alignment: .top)
    }
}

/// The chain a source runs through in this mix: the shared one, another one of the same source
/// (used by other mixes – it then runs once for all of them), or a new one of its own.
private struct ChainChoiceMenu: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix
    let source: MixSource

    var body: some View {
        Section("Effect chain") {
            ForEach(model.chainChoices(for: source), id: \.key) { choice in
                Button {
                    model.setChain(choice.key, for: source.id, in: mix.id)
                } label: {
                    if choice.key == source.chain { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                }
            }
            Button("New chain for this mix") { model.setChain(nil, newOwn: true, for: source.id, in: mix.id) }
        }
    }
}

/// The mix's own strip: outputs, mute, volume fader with meters, name; where it can be routed.
private struct MixStrip: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int
    let mix: InputMix

    var body: some View {
        VStack(spacing: 6) {
            StripHeader {
                Image(systemName: "slider.vertical.3").resizable().scaledToFit()
            } title: {
                TextField("Name", text: Binding(get: { mix.name }, set: { name in model.updateMix(mix.id) { $0.name = name } }))
                    .textFieldStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Outputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                OutputPairsMenu(mix: mix)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 96, alignment: .top)

            // (Where the sources have their pan.)
            Color.clear.frame(height: 22)

            MuteButton(muted: mix.muted) {
                model.updateMix(mix.id) { $0.muted.toggle() }
            }

            FaderArea {
                VerticalFader(db: mix.volumeDB, range: InputMix.volumeRange) { db in
                    model.updateMix(mix.id) { $0.volumeDB = db }
                }
                .help("Volume of the mix (double-click: 0 dB)")
                MixMeters(index: index)
            }

            DecibelText(db: mix.volumeDB)
            Spacer(minLength: 0)
        }
        .modifier(StripBackground(highlighted: true))
        .contextMenu {
            Button("Delete the mix", role: .destructive) { model.removeMix(mix.id) }
        }
    }
}

/// The Mac's mix (the stereo sum): every application that is in no input mix. Its volume and
/// mute apply before the routing, wherever the outputs play it.
private struct MainMixStrip: View {
    @EnvironmentObject private var model: RouterModel
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 6) {
            StripHeader {
                Image(systemName: "desktopcomputer").resizable().scaledToFit()
            } title: {
                Text("Mac's mix")
            }
            .help("All applications that are in no mix, where the outputs' routing plays L, R or L+R")

            VStack(alignment: .leading, spacing: 4) {
                Text("Outputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                MainOutputsMenu()
                Text("Applications").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.top, 4)
                MainMixApps()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(height: 22)

            MuteButton(muted: model.mainMixMuted) { model.mainMixMuted.toggle() }

            FaderArea {
                VerticalFader(db: model.mainMixVolumeDB, range: InputMix.volumeRange) { db in
                    model.mainMixVolumeDB = db
                }
                .help("Volume of the Mac's mix, before the outputs' effects (double-click: 0 dB)")
                TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
                    let levels = model.mainMixMeters()
                    HStack(spacing: 2) {
                        VerticalLevelMeter(level: levels.left, width: 6)
                        VerticalLevelMeter(level: levels.right, width: 6)
                    }
                }
                .frame(minHeight: 120)
            }

            DecibelText(db: model.mainMixVolumeDB)
            Spacer(minLength: 0)
        }
        .modifier(StripBackground(highlighted: true, width: 150))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: targeted ? 2 : 0))
        // A source dragged here leaves its mix (an application plays in the Mac's mix again).
        .dropDestination(for: String.self) { items, _ in
            model.dropInMixer(items, on: nil)
        } isTargeted: { targeted = $0 }
    }
}

/// The output pairs that play the Mac's mix (L/R on both channels; the menu bar sets each
/// channel on its own) – the same as in the menu bar.
private struct MainOutputsMenu: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        let pairs = (0..<model.pairCount).filter { model.leader(of: $0) == nil }
        Menu {
            ForEach(pairs, id: \.self) { pair in
                let on = model.playsMainMix(onPair: pair)
                Button {
                    model.setMainMix(onPair: pair, !on)
                } label: {
                    let title = String(localized: "Outputs \(model.pairLabel(pair))")
                    if on { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            let on = pairs.filter { model.playsMainMix(onPair: $0) }
            Text(on.isEmpty ? String(localized: "No outputs") : on.map { model.pairLabel($0) }.joined(separator: ", "))
                .font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("Output pairs that play the Mac's mix – through their effect chains (L, R or L+R per channel in the menu bar)")
    }
}

/// The output pairs a mix plays on – the same as the mixes button in the menu bar.
private struct OutputPairsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        Menu {
            // Pairs with a chain of their own (those that follow another get it through it).
            ForEach((0..<model.pairCount).filter { model.leader(of: $0) == nil }, id: \.self) { pair in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.updateMix(mix.id) { mix in
                        if on { mix.outputPairs.removeAll { $0 == pair } } else { mix.outputPairs = (mix.outputPairs + [pair]).sorted() }
                    }
                } label: {
                    let title = String(localized: "Outputs \(model.pairLabel(pair))")
                    if on { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Text(outputsTitle).font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("Output pairs the mix plays on – through their effect chains, like the Mac's mix")
    }

    private var outputsTitle: String {
        let pairs = mix.outputPairs.filter { $0 < model.pairCount }
        if pairs.isEmpty { return String(localized: "No outputs") }
        return pairs.map { model.pairLabel($0) }.joined(separator: ", ")
    }
}

/// An empty strip with the menu to add running applications or the interface's inputs.
private struct AddSourceStrip: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        Button {
            showMenu()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus.circle").font(.title2)
                Text("Add source").font(.caption)
            }
            .foregroundStyle(.secondary)
            // The whole strip opens the menu, not only its text.
            .frame(width: 64)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 64)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4])))
        .disabled(mix.sources.count >= InputMix.maxSources)
        .help("Add a running application or inputs of the interface")
    }

    /// The menu right where the mouse is (a SwiftUI menu would open at the strip's edge).
    private func showMenu() {
        let menu = NSMenu()
        func add(_ kind: MixSource.Kind, _ title: String) {
            let item = ClosureMenuItem(title: title) { model.addSource(kind, to: mix.id) }
            item.isEnabled = !mix.sources.contains { $0.kind.key == kind.key }
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: String(localized: "Running applications")))
        let apps = model.runningApps()
        if apps.isEmpty {
            let none = NSMenuItem(title: String(localized: "None"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for app in apps {
            add(.app(bundleID: app.bundleID, name: app.name), app.name)
            if let icon = model.appIcon(app.bundleID)?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                menu.items.last?.image = icon
            }
        }
        let names = model.inputNames
        if !names.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Inputs of the interface (mono)")))
            for (channel, name) in names.enumerated() { add(.input(channel: channel), name) }
        }
        if names.count >= 2 {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Input pairs (stereo)")))
            for first in stride(from: 0, to: names.count - 1, by: 2) {
                let kind = MixSource.Kind.inputPair(firstChannel: first)
                add(kind, model.sourceName(kind))
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func run() {
        handler()
    }
}

// MARK: Strip parts

/// A vertical fader in dB, like a mixing desk's: finer around 0 dB, coarser down low.
/// Drag to change; double-click for 0 dB.
private struct VerticalFader: View {
    let db: Double
    let range: ClosedRange<Double>
    let onChange: (Double) -> Void

    private let thumbHeight: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.height - thumbHeight, 1)
            let position = Self.position(db, range: range)
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.secondary.opacity(0.3))
                    .frame(width: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 0 dB mark.
                Rectangle()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 16, height: 1)
                    .offset(y: -(thumbHeight / 2 + travel * Self.position(0, range: range)))
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(nsColor: .controlColor))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.6)))
                    .overlay(Rectangle().fill(Color.primary.opacity(0.6)).frame(height: 1))
                    .frame(width: 24, height: thumbHeight)
                    .shadow(radius: 1, y: 1)
                    .offset(y: -travel * position)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let fraction = 1 - (drag.location.y - thumbHeight / 2) / travel
                onChange(Self.decibels(at: Double(min(max(fraction, 0), 1)), range: range))
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
        }
        .frame(width: 26)
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityLabel(Text("Level"))
        .accessibilityValue(Text(String(format: "%.1f dB", db)))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(db + (direction == .increment ? 1 : -1), range.lowerBound), range.upperBound))
        }
    }

    /// 0…1 on the fader: the gain's fourth root (as faders go), relative to the top.
    static func position(_ db: Double, range: ClosedRange<Double>) -> Double {
        let top = pow(10, range.upperBound / 20)
        let gain = pow(10, min(max(db, range.lowerBound), range.upperBound) / 20)
        let bottom = pow(pow(10, range.lowerBound / 20) / top, 0.25)
        return max(0, (pow(gain / top, 0.25) - bottom) / (1 - bottom))
    }

    static func decibels(at position: Double, range: ClosedRange<Double>) -> Double {
        let top = pow(10, range.upperBound / 20)
        let bottom = pow(pow(10, range.lowerBound / 20) / top, 0.25)
        let root = bottom + position * (1 - bottom)
        let db = 20 * log10(max(pow(root, 4) * top, 1e-9))
        return (min(max(db, range.lowerBound), range.upperBound) * 10).rounded() / 10
    }
}

private struct DecibelText: View {
    let db: Double

    var body: some View {
        Text(db <= MixSource.gainRange.lowerBound ? "-∞" : String(format: "%+.1f", db))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

private struct MuteButton: View {
    let muted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("M")
                .font(.caption.weight(.bold))
                .frame(width: 30, height: 18)
                .foregroundStyle(muted ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 3).fill(muted ? Color.red : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(muted ? Text("Muted – click to hear it") : Text("Mute"))
    }
}

/// Pan (mono) or balance (stereo): a small slider, double-click the value for the middle.
private struct PanControl: View {
    let pan: Double
    let stereo: Bool
    let onChange: (Double) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { pan }, set: { onChange(abs($0) < 0.04 ? 0 : $0) }), in: -1...1)
                .controlSize(.mini)
            Text(text)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .onTapGesture(count: 2) { onChange(0) }
        }
        .frame(height: 22)
        .help(stereo ? Text("Balance (double-click the value for the middle)") : Text("Pan (double-click the value for the middle)"))
    }

    private var text: String {
        let percent = Int((pan * 100).rounded())
        if percent == 0 { return "C" }
        return percent < 0 ? "\(-percent)L" : "\(percent)R"
    }
}

/// A source's level in the mix: after its chain, times its level and pan here.
private struct SourceMeters: View {
    @EnvironmentObject private var model: RouterModel
    let mixID: UUID
    let source: MixSource

    var body: some View {
        TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
            let levels = model.sourceMeters(source, in: mixID)
            let gains = source.channelGains
            HStack(spacing: 2) {
                VerticalLevelMeter(level: levels.left * gains.left, width: 5)
                VerticalLevelMeter(level: levels.right * gains.right, width: 5)
            }
        }
        .frame(minHeight: 120)
    }
}

/// The mix's level, left and right.
private struct MixMeters: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
            let levels = model.mixMeters(index)
            HStack(spacing: 2) {
                VerticalLevelMeter(level: levels.left, width: 6)
                VerticalLevelMeter(level: levels.right, width: 6)
            }
        }
        .frame(minHeight: 120)
    }
}

private struct SourceIcon: View {
    @EnvironmentObject private var model: RouterModel
    let kind: MixSource.Kind

    var body: some View {
        switch kind {
        case .app(let bundleID, _):
            if let image = model.appIcon(bundleID) {
                Image(nsImage: image).resizable().opacity(model.isAppRunning(bundleID) ? 1 : 0.4)
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit()
            }
        case .input:
            Image(systemName: "mic").resizable().scaledToFit()
        case .inputPair:
            Image(systemName: "mic.and.signal.meter").resizable().scaledToFit()
        }
    }
}
