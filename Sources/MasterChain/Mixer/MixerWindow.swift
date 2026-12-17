import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// Whether MasterChain shows its icon in the Dock: while one of its main windows (effects,
/// mixer) is open. Each window says when it opens and closes.
@MainActor
enum DockIcon {
    private static var windows = Set<String>()

    static func set(_ shown: Bool, for window: String) {
        if shown {
            windows.insert(window)
        } else {
            windows.remove(window)
        }
        NSApp.setActivationPolicy(windows.isEmpty ? .accessory : .regular)
    }
}

/// The input mixer: mixes of running applications and the interface's inputs, each with its
/// own levels and volume (each source with its own effect chain), in the style of REAPER's
/// mixer: vertical channel strips, a mix's sources followed by its own strip.
@MainActor
final class InputMixerWindow: AppWindow {
    init() {
        super.init(title: String(localized: "Mixer"), autosaveName: "MasterChainInputMixer", dockKey: "mixer",
                   size: NSSize(width: 900, height: 520)) { MixerWindowView() }
    }
}

/// What the mixer window shows: the mixer, or the same routing as a matrix or a graph, or the
/// rules for applications – one window for all of them.
enum MixerTab: String, CaseIterable, Identifiable {
    case mixer, matrix, effects, graph, rules

    var id: String {
        rawValue
    }

    var title: LocalizedStringKey {
        switch self {
        case .mixer: "Mixer"
        case .matrix: "Matrix"
        case .effects: "Effects"
        case .graph: "Graph"
        case .rules: "Rules"
        }
    }

    /// The window's title on the tab.
    var windowTitle: String {
        switch self {
        case .mixer: String(localized: "Mixer")
        case .matrix: String(localized: "Matrix")
        case .effects: String(localized: "Effects")
        case .graph: String(localized: "Graph")
        case .rules: String(localized: "Rules")
        }
    }

    /// The window's content never smaller than this on the tab (tab bar included): smaller, its
    /// content would stick out at both sides.
    var minimumContentSize: CGSize {
        switch self {
        case .mixer: CGSize(width: 560, height: 500)
        case .matrix: CGSize(width: 470, height: 360)
        case .effects: CGSize(width: 760, height: 460)
        case .graph: CGSize(width: 480, height: 360)
        case .rules: CGSize(width: 680, height: 330)
        }
    }

    var symbol: String {
        switch self {
        case .mixer: "slider.vertical.3"
        case .matrix: "square.grid.3x3"
        case .effects: "slider.horizontal.3"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .rules: "list.bullet.rectangle"
        }
    }
}

/// How much a scroll view's content is larger than the scroll view (the largest of those in
/// a tab): what the window would need to show all of it.
struct ScrollFitKey: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero {
            value = next
        }
    }
}

extension View {
    /// On a scroll view: reports how much its content (measured with `measuresScrollContent`)
    /// is larger than it – what the window grows by to show it. An axis given as `.nan` isn't
    /// fitted (e.g. strips that take whatever height there is).
    func reportsScrollFit(content: CGSize) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: ScrollFitKey.self,
                                   value: CGSize(width: content.width.isNaN ? 0 : max(0, content.width - geo.size.width),
                                                 height: content.height.isNaN ? 0 : max(0, content.height - geo.size.height)))
        })
    }

    /// On a scroll view's content: its size, into `size`.
    func measuresScrollContent(_ size: Binding<CGSize>) -> some View {
        onGeometryChange(for: CGSize.self) { $0.size } action: { size.wrappedValue = $0 }
    }
}

struct MixerWindowView: View {
    @Environment(RouterModel.self) private var model
    /// Opened, or another tab: grow once the tab says how much more room it needs.
    @State private var fitsPending = true
    @State private var overflow = CGSize.zero

    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: Bindable(model.mixerState).mixerTab) {
                ForEach(MixerTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 8)
            .help("The mixer, the routing as a matrix, the effects, the routing as a graph, the rules and defaults")
            // Named after the tab it shows.
            .onChange(of: model.mixerState.mixerTab, initial: true) { _, tab in
                model.mixerWindow.window?.title = tab.windowTitle
            }
            // The effects tab shows the mix touched last in the mixer.
            .onChange(of: model.mixerState.mixerTab) { _, tab in
                if tab == .effects, let chain = model.mixerState.lastTouchedChain {
                    model.mixerState.effectsSelection.pair = chain
                }
            }
            Divider()
            Group {
                switch model.mixerState.mixerTab {
                case .mixer: InputMixerView()
                case .matrix: RoutingMatrixView()
                case .effects: EffectsEditorView(selection: model.mixerState.effectsSelection, addsInWindow: true).padding(12)
                case .graph: AudioGraphView()
                case .rules: AppRulesView()
                }
            }
            // A tab that needs less room than the window: centered, from the top.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Always in view: how the audio keeps up.
            if model.audioState.isRunning {
                Divider()
                HStack {
                    HealthStatusLine()
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
        }
        .onPreferenceChange(ScrollFitKey.self) { value in
            overflow = value
            if fitsPending {
                fit()
            }
        }
        .onChange(of: model.mixerState.mixerTab) { requestFit() }
        .onChange(of: model.mixerState.mixerFitRequest) { requestFit() }
    }

    /// Only right after opening or switching: later the window keeps the size it is given.
    private func requestFit() {
        fitsPending = true
        // The same tab again: its overflow is known already (no change to report).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if fitsPending {
                fit()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { fitsPending = false }
    }

    /// Larger for what the tab needs, and at least the tab's smallest size.
    private func fit() {
        fitsPending = false
        model.mixerWindow.grow(by: CGSize(width: overflow.width == 0 ? 0 : overflow.width + 4,
                                          height: overflow.height == 0 ? 0 : overflow.height + 4),
                               minimumContent: model.mixerState.mixerTab.minimumContentSize)
    }
}

/// Asks for a new name (a mix's, a MasterChain device's): the one typed, without spaces at its
/// ends, or nil when cancelled.
@MainActor
func askForNewName(_ title: String, current: String, info: String? = nil) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    if let info {
        alert.informativeText = info
    }
    let field = NSTextField(string: current)
    field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
    alert.accessoryView = field
    alert.addButton(withTitle: String(localized: "Rename"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Asks for a MasterChain device's new name and renames it (empty: its default name).
@MainActor
func askToRenameMasterChainDevice(_ uid: String, name: String, model: RouterModel) {
    if let new = askForNewName(String(localized: "Rename “\(name)”"), current: name,
                               info: String(localized: "Applications and browser tabs see the device under this name. Empty: its default name."))
    {
        model.renameMasterChainDevice(uid, to: new)
    }
}

struct InputMixerView: View {
    @Environment(RouterModel.self) private var model
    @AppStorage(Keys.mixerShowsIdleDevices) private var showsIdleDevices = false
    @AppStorage(Keys.mixerShowsIdleSources) private var showsIdleSources = true
    @AppStorage(Keys.mixerShowsGroupBar) private var showsGroupBar = true
    @State private var showsProcesses = false
    /// The strips' width (all of them, scrolled or not), and the room they are shown in.
    @State private var stripsSize = CGSize.zero
    /// In the overview: as high as the part it is given (its own window has a smallest size).
    var embedded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SafetyMuteBanner()
            if let error = model.audioState.errorMessage {
                MessageBanner(text: error)
            }
            // One line that never overlaps: the main actions, then the rest in a menu; texts
            // shorten instead of running into each other.
            HStack(alignment: .center, spacing: 10) {
                Button {
                    model.addMix()
                } label: {
                    Label("New mix", systemImage: "plus")
                        .lineLimit(1)
                }
                .fixedSize()
                .disabled(model.inputMixes.count >= InputMix.maxMixes)
                // MasterChain's own devices (for browser tabs, apps' output settings): whether
                // they are there.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    // Only the ones that work (with outputs) count.
                    let devices = MasterChainDevices.usable()
                    let count = devices.count
                    HStack(spacing: 4) {
                        Menu {
                            ForEach(devices, id: \.uid) { device in
                                Button(String(localized: "Rename “\(device.name)”…")) { rename(device) }
                            }
                            if devices.isEmpty {
                                Text("No MasterChain devices yet")
                            }
                            Divider()
                            // More than the standard four, and removing those again.
                            Button("Add a MasterChain device") { model.addMasterChainDevice() }
                                .disabled(MasterChainDevices.count >= MasterChainDevices.maxCount)
                            let added = MasterChainDevices.existing().filter { MasterChainDevices.isAdded($0.uid) }
                            if !added.isEmpty {
                                Menu("Remove") {
                                    ForEach(added, id: \.uid) { device in
                                        Button(String(localized: "Remove “\(device.name)”")) { remove(device) }
                                    }
                                }
                            }
                            Divider()
                            Button("Make all MasterChain devices anew") { model.recreateMasterChainDevices() }
                        } label: {
                            Label("MasterChain devices: \(count) of \(MasterChainDevices.count)", systemImage: "hifispeaker.and.appletv")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .foregroundStyle(count == MasterChainDevices.count ? Color.secondary : Color.orange)
                        if count < MasterChainDevices.count {
                            Button("Create") { model.createMasterChainDevices() }
                                .controlSize(.small)
                                .fixedSize()
                        }
                    }
                    .font(.callout)
                    .help("Audio devices other applications and browser tabs can play to (MasterChain Tab 1–4, and the ones you add)")
                }
                .fixedSize()
                // Only while there are some (read every 2 s: applications start and stop).
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    if model.hasUnassignedSources {
                        Button {
                            model.showUnassignedSources()
                        } label: {
                            Label("Show unassigned sources", systemImage: "questionmark.square.dashed")
                        }
                        .controlSize(.small)
                        .help("The matrix, with the applications and MasterChain devices that are in no mix marked")
                    }
                }
                .fixedSize()
                if !model.audioState.isRunning {
                    Label("MasterChain is stopped: the mixes play once it runs.", systemImage: "pause.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 0)
                // How mixes work: a tooltip, not a paragraph in the bar.
                InfoBadge(text: Text("Applications in a mix play only through it. What plays in no mix of its own (“Everything else”) plays in the mixes it is routed to (input matrix, a screen marks them). Applications that start playing without a rule arrive in the mixes chosen for them (a tray marks them; Settings → Mixer, rules, input matrix). A source's effect chain is shared by its mixes (it runs once), unless a mix gives it one of its own. The pin on a mix docks it on the left."))
                // The less used options.
                Menu {
                    Toggle("Show the outputs as strips", isOn: Bindable(model.mixerState).mixerShowsOutputs)
                    Toggle("Show idle sources", isOn: $showsIdleSources)
                        .help("Applications in a mix that play nothing now: shown, or their strips hidden until they play")
                    Toggle("Show idle MasterChain devices", isOn: $showsIdleDevices)
                    // Only when there are groups (without them the bar is not there).
                    if !model.mixerGroups.isEmpty {
                        Toggle("Show the groups bar", isOn: $showsGroupBar)
                            .help("A bar on the right: the mute groups' buttons and the fader links with their strips")
                    }
                    Divider()
                    Button("Hide all sources (mixes folded)") { model.setAllMixesCollapsed(true) }
                    Button("Show all sources") { model.setAllMixesCollapsed(false) }
                    Divider()
                    Button("Show all plugin views") { model.setAllMixerViews(true) }
                    Button("Hide all plugin views") { model.setAllMixerViews(false) }
                    Divider()
                    Button("Graph…") { model.showGraph() }
                    Button("Rules/Defaults…") { model.showRules() }
                    Divider()
                    // The mixes as REAPER tracks, and back.
                    Menu("REAPER") {
                        Button("Export as track template…") { model.exportReaperMixer(project: false) }
                        Button("Export as project…") { model.exportReaperMixer(project: true) }
                        Divider()
                        Button("Import mixes from REAPER…") { model.importReaperMixer() }
                    }
                    Divider()
                    Button("Audio processes…") { showsProcesses = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: idle MasterChain devices, the graph, rules for applications, REAPER export and import, audio processes (diagnosis)")
            }
            GeometryReader { geo in
                // All mixes side by side in their order, and the outputs. A mix pinned (its pin): docked
                // on the left, the others scroll beside it.
                HStack(alignment: .top, spacing: 10) {
                    if let docked = model.dockedMix {
                        MixerMixGroup(id: docked)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.bottom, 8)
                    }
                    // The room the strips are given (read from outside the scroll view: nothing in it
                    // feeds back into its size).
                    GeometryReader { room in
                        ScrollView(.horizontal) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(model.mixerOrder.filter { $0 != model.dockedMix }, id: \.self) { id in
                                    MixerMixGroup(id: id)
                                }
                                if model.mixerState.mixerShowsOutputs {
                                    // Set apart from the mixes: more room and a double line, like a desk's
                                    // master section.
                                    HStack(spacing: 3) {
                                        ForEach(0 ..< 2, id: \.self) { _ in
                                            Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 2)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 24)
                                    .frame(maxHeight: .infinity)
                                    OutputsGroup()
                                }
                            }
                            .padding(.bottom, 8)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .measuresScrollContent($stripsSize)
                            // Fewer strips than the room: centered.
                            .frame(minWidth: room.size.width, minHeight: room.size.height, alignment: .top)
                        }
                        .reportsScrollFit(content: CGSize(width: stripsSize.width, height: .nan))
                    }
                    if showsGroupBar, !model.mixerGroups.isEmpty {
                        MixerGroupBar()
                            .frame(width: 160)
                            .padding(.bottom, 8)
                    }
                }
                // The faders (with pan, mute/solo and the value) a share of the panel's height (60 %
                // unless changed with the handle above them), the effects above them the rest.
                .environment(\.stripTopHeight, RouterModel.mixerFaderHeight(panel: geo.size.height - 28,
                                                                            share: model.mixerState.mixerFaderDragShare ?? model.mixerState.mixerFaderShare))
                .environment(\.stripPanelHeight, geo.size.height - 28)
            }
        }
        .padding(embedded ? 8 : 14)
        .frame(minWidth: embedded ? 0 : 520, maxWidth: .infinity, minHeight: embedded ? 0 : 440, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showsProcesses) {
            AudioProcessesView { showsProcesses = false }
                .environment(model)
        }
    }
}

private extension InputMixerView {
    /// Asks for a MasterChain device's new name (empty: its default name).
    func rename(_ device: (uid: String, name: String)) {
        askToRenameMasterChainDevice(device.uid, name: device.name, model: model)
    }

    func remove(_ device: (uid: String, name: String)) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(device.name)”?")
        alert.informativeText = String(localized: "Applications and browser tabs playing to it go back to their default output. Its strips leave the mixes.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.removeMasterChainDevice(device.uid)
    }
}

/// Diagnosis: the processes Core Audio knows, with PID, bundle ID, executable and whether they
/// play or record right now (e.g. to see whether a browser plays each site in a process of its
/// own). Updated every second; can be copied as text.
struct AudioProcessesView: View {
    @Environment(RouterModel.self) private var model
    let onClose: () -> Void
    @State private var onlyActive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio processes").font(.title3.weight(.semibold))
            Text("Every process that uses audio. ▶ plays now, ● records now. Compare the PIDs with Firefox's about:processes.")
                .font(.callout)
                .foregroundStyle(.secondary)
            // What MasterChain captures on its own (applications, MasterChain devices).
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let diagnosis = model.captureDiagnosis()
                VStack(alignment: .leading, spacing: 2) {
                    let layout = diagnosis.layoutVerified.map { $0 ? " – channel order as expected" : " – channel order DIFFERENT (see Console)" } ?? ""
                    Text("MasterChain: \(diagnosis.inputChannels) input channels – main tap \(diagnosis.mainTapChannels), captures \(diagnosis.captureChannels)\(layout)")
                        .font(.callout.monospacedDigit())
                    ForEach(diagnosis.captures) { capture in
                        let levels = model.captureLevel(capture.key)
                        let running = capture.deviceRunning.map { $0 ? " – device plays" : " – device idle" } ?? ""
                        Text("\(capture.tapped ? "✓" : "✗") \(capture.key): \(capture.channels) ch from \(capture.first)\(running) – level \(String(format: "%.3f / %.3f", levels.0, levels.1))")
                            .font(.caption.monospacedDigit())
                            .textSelection(.enabled)
                    }
                }
            }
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
                        TableColumn("Plays to") { p in
                            Text(p.outputDevices.map { MasterChainDevices.displayName(ofUID: $0) }.joined(separator: ", "))
                                .textSelection(.enabled)
                        }
                    }
                    HStack {
                        Button("Copy as text") {
                            let diagnosis = model.captureDiagnosis()
                            let head = "MasterChain: \(diagnosis.inputChannels) input channels, main tap \(diagnosis.mainTapChannels), captures \(diagnosis.captureChannels)\n"
                                + diagnosis.captures.map { capture in
                                    let running = capture.deviceRunning.map { $0 ? "\tdevice plays" : "\tdevice idle" } ?? ""
                                    return "\(capture.tapped ? "tap" : "no tap")\t\(capture.key)\t\(capture.channels) ch from \(capture.first)\(running)"
                                }.joined(separator: "\n")
                            let text = head + "\n\n" + processes.map {
                                "\($0.pid)\t\($0.playing ? "plays" : "-")\t\($0.recording ? "records" : "-")\t\($0.bundleID)\t\($0.executable)\t\($0.outputDevices.map { MasterChainDevices.displayName(ofUID: $0) }.joined(separator: ", "))"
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

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("not used")
    }

    @objc private func run() {
        handler()
    }
}
