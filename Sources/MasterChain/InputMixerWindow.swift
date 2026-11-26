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
    /// Follows "Glass windows".
    private var glass: AnyCancellable?
    private weak var model: RouterModel?

    func show(model: RouterModel) {
        self.model = model
        model.setMixerVisible(true)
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
            glass = WindowGlass.follow(window, model: model)
            self.window = window
        }
        DockIcon.set(true, for: "mixer")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() {
        window?.orderOut(nil)
        model?.setMixerVisible(false)
        DockIcon.set(false, for: "mixer")
    }

    func windowWillClose(_ notification: Notification) {
        model?.setMixerVisible(false)
        DockIcon.set(false, for: "mixer")
    }
}

/// Below every strip's fader: the same height in all strips (a mix's outputs, the stereo mix's
/// outputs and what it takes; nothing in a source's), so all faders line up.
private let stripFooterHeight: CGFloat = 24
/// Below this panel height the strips' effects lists are hidden (the FX bar with the chain's
/// power button stays) and the faders take all the room up to it.
private let stripListsHiddenBelow: CGFloat = 420

/// Asks for a new name (a mix's, a MasterChain device's): the one typed, without spaces at its
/// ends, or nil when cancelled.
@MainActor
func askForNewName(_ title: String, current: String, info: String? = nil) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    if let info { alert.informativeText = info }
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
                               info: String(localized: "Applications and browser tabs see the device under this name. Empty: its default name.")) {
        model.renameMasterChainDevice(uid, to: new)
    }
}

struct InputMixerView: View {
    @EnvironmentObject private var model: RouterModel
    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false
    @State private var showsProcesses = false
    /// In the overview: as high as the part it is given (its own window has a smallest size).
    var embedded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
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
                            if devices.isEmpty { Text("No MasterChain devices yet") }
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
                if !model.isRunning {
                    Label("MasterChain is stopped: the mixes play once it runs.", systemImage: "pause.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 0)
                // How mixes work: a tooltip, not a paragraph in the bar.
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .help("Applications in a mix play only through it; what plays in no other mix plays in the main mix. Applications without a rule arrive in the main mix (marked, Settings → Mixer, rules). A source's effect chain is shared by its mixes (it runs once), unless a mix gives it one of its own.")
                // The less used options.
                Menu {
                    Toggle("Show the outputs as strips", isOn: $model.mixerShowsOutputs)
                    Toggle("Show idle MasterChain devices", isOn: $showsIdleDevices)
                    Divider()
                    Button("Graph…") { model.showGraph() }
                    Button("Rules for applications…") { model.showRules() }
                    Divider()
                    Button("Audio processes…") { showsProcesses = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: idle MasterChain devices, the graph, rules for applications, audio processes (diagnosis)")
            }
            GeometryReader { geo in
            // All mixes side by side in their order – the stereo mix among them, a mix like the
            // others (it takes what plays in no other mix) – and the outputs.
            // The mix new applications go to: docked on the left (unless switched off), the
            // others scroll beside it.
            HStack(alignment: .top, spacing: 10) {
            if model.mixerDocksDefaultMix {
                MixerMixGroup(id: model.defaultMix)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.bottom, 8)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(model.mixerOrder.filter { !(model.mixerDocksDefaultMix && $0 == model.defaultMix) }, id: \.self) { id in
                        MixerMixGroup(id: id)
                    }
                    if model.mixerShowsOutputs {
                        // Set apart from the mixes: more room and a double line, like a desk's
                        // master section.
                        HStack(spacing: 3) {
                            ForEach(0..<2, id: \.self) { _ in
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
            }
            }
            // The faders (with pan, mute/solo and the value) a share of the panel's height (60 %
            // unless changed with the handle above them), the effects above them the rest.
            .environment(\.stripTopHeight, RouterModel.mixerFaderHeight(panel: geo.size.height - 28,
                                                                        share: model.mixerFaderDragShare ?? model.mixerFaderShare))
            .environment(\.stripPanelHeight, geo.size.height - 28)
            }
        }
        .padding(embedded ? 8 : 14)
        .frame(minWidth: embedded ? 0 : 520, maxWidth: .infinity, minHeight: embedded ? 0 : 440, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showsProcesses) {
            AudioProcessesView { showsProcesses = false }
                .environmentObject(model)
        }
    }
}

extension InputMixerView {
    /// Asks for a MasterChain device's new name (empty: its default name).
    fileprivate func rename(_ device: (uid: String, name: String)) {
        askToRenameMasterChainDevice(device.uid, name: device.name, model: model)
    }

    fileprivate func remove(_ device: (uid: String, name: String)) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(device.name)”?")
        alert.informativeText = String(localized: "Applications and browser tabs playing to it go back to their default output. Mixes keep its strip.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.removeMasterChainDevice(device.uid)
    }
}

/// Diagnosis: the processes Core Audio knows, with PID, bundle ID, executable and whether they
/// play or record right now (e.g. to see whether a browser plays each site in a process of its
/// own). Updated every second; can be copied as text.
private struct AudioProcessesView: View {
    @EnvironmentObject private var model: RouterModel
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

/// A mix as in REAPER's mixer: a strip per source, then the mix's own strip.
private struct MixGroup: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int
    let mix: InputMix
    @State private var targeted = false

    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            // MasterChain devices nothing plays to are hidden (unless asked for); checked every
            // two seconds.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let shown = showsIdleDevices ? mix.sources : mix.sources.filter { !model.isIdleDevice($0.kind) }
                HStack(alignment: .top, spacing: 4) {
                    ForEach(shown) { source in
                        SourceStrip(mix: mix, source: source)
                    }
                }
            }
            AddSourceStrip(mix: mix)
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

/// The stereo mix: a strip per application playing in it (in no input mix) – with its chain
/// and fader like a mix's sources – and its own strip. Sources dropped here leave their mix.
private struct StereoMixGroup: View {
    @EnvironmentObject private var model: RouterModel
    @State private var targeted = false
    @AppStorage("mixerShowsIdleDevices") private var showsIdleDevices = false

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            // Which applications play is checked every two seconds.
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let apps = model.stereoMixApps()
                // All of them, side by side, as wide as they are (the panel grows to the left);
                // MasterChain devices nothing plays to hidden unless asked for.
                HStack(alignment: .top, spacing: 4) {
                    ForEach(apps.filter { showsIdleDevices || !model.isIdleDevice($0.kind) }) { source in
                        SourceStrip(mix: model.stereoMix, source: source)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            AddSourceStrip(mix: model.stereoMix)
            MainMixStrip()
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        // Framed like the other mixes (it stands among them).
        .background(RoundedRectangle(cornerRadius: 8).fill(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(targeted ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: targeted ? 2 : 1))
        .dropDestination(for: String.self) { items, _ in
            model.dropInMixer(items, on: nil)
        } isTargeted: { targeted = $0 }
    }
}

private struct StripFaderHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 240
}

private struct StripPanelHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 600
}

extension EnvironmentValues {
    /// The height of the strips' panel (the faders' share is of it).
    var stripPanelHeight: CGFloat {
        get { self[StripPanelHeightKey.self] }
        set { self[StripPanelHeightKey.self] = newValue }
    }

    /// The height of a strip's fader (its meters beside it).
    var stripTopHeight: CGFloat {
        get { self[StripFaderHeightKey.self] }
        set { self[StripFaderHeightKey.self] = newValue }
    }
}

/// The top of a strip: a large icon and the name.
private struct StripHeader<Icon: View, Title: View>: View {
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title

    var body: some View {
        // Only as high as its content, so the effects below get the room (the faders still line
        // up: they have the same height at the strips' bottom).
        VStack(spacing: 2) {
            icon.frame(width: 24, height: 24)
            title
                .font(.callout.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A name that is renamed with a double-click (when it can be).
struct RenameOnDoubleClick: ViewModifier {
    let rename: (() -> Void)?

    func body(content: Content) -> some View {
        if let rename {
            content
                .onTapGesture(count: 2, perform: rename)
                .help("Double-click to rename")
        } else {
            content
        }
    }
}

/// A strip's fader and meters: the same height in all strips (about 60 % of the panel with the
/// controls around it).
private struct FaderArea<Content: View>: View {
    @Environment(\.stripTopHeight) private var height
    @Environment(\.stripPanelHeight) private var panelHeight
    @ViewBuilder let content: Content

    var body: some View {
        // Its height when there is room; in a low mixer (effects lists hidden) all the room up
        // to the FX bar, so nothing runs out at the bottom.
        HStack(alignment: .bottom, spacing: 4) { content }
            .frame(minHeight: 30, maxHeight: panelHeight < stripListsHiddenBelow ? .infinity : height)
            .layoutPriority(1)
    }
}

/// Above a strip's pan control: drag to change the height of all faders together (like the
/// strips' width at their edge), double-click (or its menu) for the usual height.
private struct FaderHeightHandle: View {
    @EnvironmentObject private var model: RouterModel
    @Environment(\.stripTopHeight) private var height
    @Environment(\.stripPanelHeight) private var panelHeight
    /// The fader's height when the handle was grabbed.
    @State private var dragStart: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(active ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: 36, height: active ? 4 : 3)
        }
        .frame(height: 8)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                NSCursor.resizeUpDown.set()
            case .ended:
                hovering = false
                if dragStart == nil { NSCursor.arrow.set() }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                NSCursor.resizeUpDown.set()
                let start = dragStart ?? height
                dragStart = start
                // Up: longer faders (they keep their bottom).
                model.mixerFaderDragShare = RouterModel.mixerFaderShare(height: start - drag.translation.height, panel: panelHeight)
            }
            .onEnded { _ in
                if let share = model.mixerFaderDragShare { model.mixerFaderShare = share }
                model.mixerFaderDragShare = nil
                dragStart = nil
                if !hovering { NSCursor.arrow.set() }
            })
        .onTapGesture(count: 2) { model.mixerFaderShare = RouterModel.defaultMixerFaderShare }
        .contextMenu {
            Button("Reset fader height") { model.mixerFaderShare = RouterModel.defaultMixerFaderShare }
        }
        .help("Drag to change the height of all faders; double-click for their usual height")
    }

    private var active: Bool { hovering || dragStart != nil }
}

/// The fader height handle only when the effects lists are shown (else the faders take all the
/// room anyway).
private struct FaderHeightHandleIfLists: View {
    @Environment(\.stripPanelHeight) private var panelHeight

    var body: some View {
        if panelHeight >= stripListsHiddenBelow { FaderHeightHandle() }
    }
}

/// A strip's top part (effects and their views, outputs): what the fader leaves.
private struct StripTop: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxHeight: .infinity, alignment: .top)
    }
}

/// A channel strip's frame.
private struct StripBackground: ViewModifier {
    @EnvironmentObject private var model: RouterModel
    var highlighted = false
    /// A mix's color (color coding on): its tint and frame.
    var tint: Color? = nil
    /// Its width is kept under this key (resizable by dragging its edge); nil: fixed.
    var key: String?
    /// Resized at its left edge (strips at the window's right, like the stereo mix's).
    var fromLeading = false
    /// The width while its edge is dragged.
    @State private var dragWidth: CGFloat?
    /// The mouse is over its edge.
    @State private var hovering = false

    private var defaultWidth: CGFloat { highlighted ? 124 : 108 }

    private var width: CGFloat {
        dragWidth ?? key.map { model.mixerStripWidth($0, default: defaultWidth) } ?? defaultWidth
    }

    func body(content: Content) -> some View {
        content
            .padding(6)
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 6).fill(highlighted ? (tint ?? Color.accentColor).opacity(0.12) : Color.secondary.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(tint.map { $0.opacity(0.8) } ?? Color.secondary.opacity(0.25), lineWidth: tint == nil ? 1 : 1.5))
            .overlay(alignment: fromLeading ? .leading : .trailing) {
                if let key { resizeHandle(key) }
            }
    }

    /// The edge: drag to change the width, double-click (or its menu) for the default. A zone
    /// of 12 points at the strip's border (reaching into the gap to the next one), with a grip
    /// that stands out when the mouse is over it.
    private func resizeHandle(_ key: String) -> some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(handleActive ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: handleActive ? 4 : 3, height: 36)
        }
        .frame(width: 12)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        // Into the gap between the strips (the next strip would cover more of it).
        .offset(x: fromLeading ? -2 : 2)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                NSCursor.resizeLeftRight.set()
            case .ended:
                hovering = false
                if dragWidth == nil { NSCursor.arrow.set() }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                NSCursor.resizeLeftRight.set()
                let start = model.mixerStripWidth(key, default: defaultWidth)
                // Dragging the left edge to the left makes it wider.
                let change = fromLeading ? -drag.translation.width : drag.translation.width
                dragWidth = min(max(start + change, RouterModel.stripWidthRange.lowerBound),
                                RouterModel.stripWidthRange.upperBound)
            }
            .onEnded { _ in
                if let dragWidth { model.setMixerStripWidth(Double(dragWidth), for: key) }
                dragWidth = nil
                if !hovering { NSCursor.arrow.set() }
            })
        .onTapGesture(count: 2) { model.setMixerStripWidth(nil, for: key) }
        .contextMenu {
            Button("Reset width") { model.setMixerStripWidth(nil, for: key) }
            Button("Reset all strip widths") { model.resetMixerStripWidths() }
        }
        .help("Drag to change the strip's width; double-click for its usual width")
        .zIndex(2)
    }

    private var handleActive: Bool { hovering || dragWidth != nil }
}

/// A source: its effect chain (shared by all its mixes), pan, mute, level fader with meter,
/// name.
private struct SourceStrip: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix
    let source: MixSource

    var body: some View {
        VStack(spacing: 4) {
            StripHeader {
                SourceIcon(kind: source.kind)
            } title: {
                Text(model.sourceName(source.kind))
                    .modifier(RenameOnDoubleClick(rename: deviceRename))
            }
            .contentShape(Rectangle())
            // Drag it by its head onto another mix, or onto the stereo mix to take it out.
            .draggable(RouterModel.MixerDrag.source(mix: mix.id, source: source.id).text) {
                SourceDragPreview(kind: source.kind)
            }
            .help(subtitle)

            // Its input gain, at the start of its chain.
            SourceInputGain(chainKey: source.chainKey)
            SourceFXList(mix: mix, source: source)

            FaderHeightHandleIfLists()
            PanControl(pan: source.pan, stereo: source.kind.isStereo) { pan in
                model.updateSource(source.id, in: mix.id) { $0.pan = pan }
            }

            HStack(spacing: 4) {
                MuteButton(muted: source.muted) {
                    model.updateSource(source.id, in: mix.id) { $0.muted.toggle() }
                }
                SoloButton(solo: source.solo, help: Text("Solo in this mix: it plays only its soloed sources")) {
                    model.updateSource(source.id, in: mix.id) { $0.solo.toggle() }
                }
                // In several mixes: its fader linked with theirs (those linked too).
                if model.mixes(containing: source.kind.key).count > 1 {
                    Button {
                        model.setGainLinked(!source.linkedGain, source: source.id, in: mix.id)
                    } label: {
                        Image(systemName: source.linkedGain ? "link" : "link.badge.plus")
                            .font(.caption)
                            .foregroundStyle(source.linkedGain ? Color.accentColor : Color.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .help(source.linkedGain ? Text("Fader linked: it moves with this source's linked faders in the other mixes (click: unlink)")
                                            : Text("Link the fader with this source's linked faders in the other mixes"))
                }
            }

            FaderArea {
                VerticalFader(db: source.gainDB, range: MixSource.gainRange,
                              help: Text("Level in the mix (double-click: 0 dB)")) { db in
                    model.updateSource(source.id, in: mix.id) { $0.gainDB = db }
                }
                SourceMeters(mixID: mix.id, source: source)
            }

            DecibelText(db: source.gainDB)

            // As high as the mixes' outputs below their faders: all faders at one height.
            Color.clear.frame(height: stripFooterHeight)
        }
        // In the stereo mix (on the right) its left edge resizes it.
        .modifier(StripBackground(key: "source-\(source.id.uuidString)", fromLeading: mix.id == model.stereoMix.id))
        .contextMenu {
            if case .device(let uid, let name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil {
                Button(String(localized: "Rename “\(name)”…")) { askToRenameMasterChainDevice(uid, name: name, model: model) }
                Divider()
            }
            Button("Effects…") { openChain() }
            #if !MINIMAL
            Button("Single view…") { model.showSourceRack(source, in: mix.id) }
            #endif
            ChainChoiceMenu(mix: mix, source: source)
            // A strip of its own in another mix as well (the same chain).
            let others = model.mixerOrder.filter { !model.mixes(containing: source.kind.key).contains($0) }
            if !others.isEmpty {
                Menu("Also in mix") {
                    ForEach(others, id: \.self) { other in
                        Button(model.displayName(ofMix: other)) {
                            model.copySource(source, from: mix.id, to: other)
                        }
                    }
                }
            }
            Divider()
            Button("Remove from the mix", role: .destructive) { model.removeSource(source.id, from: mix.id) }
        }
    }

    private func openChain() {
        model.openSourceChain(source, in: mix.id)
    }

    /// A MasterChain device: renamed with a double-click on its name.
    private var deviceRename: (() -> Void)? {
        guard case .device(let uid, let name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil else { return nil }
        return { [model] in askToRenameMasterChainDevice(uid, name: name, model: model) }
    }

    private var subtitle: String {
        switch source.kind {
        case .app(let bundleID, _):
            return model.isAppRunning(bundleID) ? bundleID : String(localized: "\(bundleID) – not running")
        case .input: return String(localized: "Input of the interface (mono)")
        case .inputPair: return String(localized: "Inputs of the interface (stereo)")
        case .device(let uid, _):
            return CA.deviceID(forUID: uid) == nil ? String(localized: "Audio device – not there")
                                                    : String(localized: "Whatever plays to this audio device")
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
        StripFXList(chainIndex: model.sourceChain(of: source), effects: model.sourceChainEntry(source.chainKey).effects,
                    stripID: source.id, place: "mixer-\(mix.id.uuidString)",
                    rackHelp: Text("The source's effect chain in a window of its own (a column or a row)"),
                    editorHelp: Text("The source's effect chain, in the effects window"),
                    onRack: { model.showSourceRack(source, in: mix.id) },
                    onEditor: { model.openSourceChain(source, in: mix.id) }) {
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
        }
    }
}

/// A mix's own effect chain in its strip (on the sum of its sources, before its pan and fader;
/// the stereo mix's on all of it).
private struct MixFXList: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        StripFXList(chainIndex: model.mixChain(of: mix.id), effects: model.sourceChainEntry(RouterModel.mixChainKey(mix.id)).effects,
                    stripID: mix.id, place: "mixer-own-\(mix.id.uuidString)",
                    rackHelp: Text("The mix's effect chain in a window of its own (a column or a row)"),
                    editorHelp: Text("The mix's effect chain (on the sum of its sources), in the effects window"),
                    onRack: { model.showMixRack(mix.id) },
                    onEditor: { model.openMixChain(mix.id) }) {
            EmptyView()
        }
    }
}

/// An effect chain in a strip as in REAPER's mixer: the effects' names (click opens one) with
/// their power buttons and small views, buttons for the rack and the effects window, the
/// chain's power button.
private struct StripFXList<Link: View>: View {
    @EnvironmentObject private var model: RouterModel
    let chainIndex: Int?
    let effects: [EffectSlot]
    /// The strip (the plugin views are on or off per strip).
    let stripID: UUID
    /// Where the views are shown (Audio Units' interfaces are handed between places).
    let place: String
    let rackHelp: Text
    let editorHelp: Text
    let onRack: () -> Void
    let onEditor: () -> Void
    /// Next to "FX" (a source's choice of chain).
    @ViewBuilder let link: () -> Link
    @Environment(\.stripPanelHeight) private var panelHeight

    var body: some View {
        // The whole chain bypassed: all its effects grayed out, like bypassed ones.
        let chainOff = chainIndex.map { model.isChainBypassed($0) } ?? false
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                if let chainIndex { ChainBypassToggle(pair: chainIndex) }
                Text("FX").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                link()
                Spacer(minLength: 0)
                #if !MINIMAL
                Button(action: onRack) {
                    Image(systemName: "rectangle.portrait.on.rectangle.portrait").font(.caption2)
                }
                .buttonStyle(.borderless)
                .help(rackHelp)
                #endif
                Button(action: onEditor) {
                    Image(systemName: "plus").font(.caption2)
                }
                .buttonStyle(.borderless)
                .help(editorHelp)
            }
            if panelHeight >= stripListsHiddenBelow {
            GeometryReader { geo in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(effects) { slot in
                        let hasView = model.hasMixerView(slot)
                        let showsView = hasView && model.showsMixerView(slot.id, in: stripID)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 2) {
                                // Bypass, like in the effects window.
                                if let chainIndex { EffectPowerButton(pair: chainIndex, slot: slot) }
                                // A label, not a button: a click opens the effect, a drag moves
                                // it (a button would take the drag as a click).
                                Text(model.slotName(slot))
                                    .font(.callout)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                                    .foregroundStyle(slot.bypassed || chainOff ? Color.secondary : Color.primary)
                                    .strikethrough(slot.bypassed)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if let chainIndex { model.openEffect(slot.id, in: chainIndex) }
                                    }
                                    .help("Click to open, drag to move (⌘: duplicate)")
                                // Its small view in this strip, on or off (each effect, each strip).
                                if hasView {
                                    Button {
                                        model.setShowsMixerView(!showsView, slot.id, in: stripID)
                                    } label: {
                                        Image(systemName: showsView ? "eye" : "eye.slash")
                                            .font(.caption2)
                                            .foregroundStyle(showsView ? Color.secondary : Color.secondary.opacity(0.6))
                                    }
                                    .buttonStyle(.borderless)
                                    .help(showsView ? "Hide the plugin view in this strip" : "Show the plugin view in this strip")
                                }
                            }
                            .padding(.horizontal, 3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
                            // Dragged by its entry: to another place, or onto another strip
                            // (moved; with ⌘ held: duplicated).
                            .modifier(EffectDragSource(pair: chainIndex, slot: slot, name: model.slotName(slot)))
                            .contextMenu {
                                if let chainIndex {
                                    Button("Open") { model.openEffect(slot.id, in: chainIndex) }
                                    Button(slot.bypassed ? "Turn on" : "Bypass") {
                                        model.updateSlot(slot.id, in: chainIndex) { $0.bypassed.toggle() }
                                    }
                                    #if !MINIMAL
                                    Button("Replace…") { model.replaceEffectWithBrowser(slot.id, in: chainIndex) }
                                    #endif
                                    #if CLAP && AUDIO_UNITS
                                    OtherFormatButton(slotID: slot.id)
                                    #endif
                                    if model.canReloadPlugin(slot.id) {
                                        Button("Reload plugin") { model.reloadPlugin(slot.id) }
                                    }
                                    #if !MINIMAL
                                    EffectTransferMenus(slotID: slot.id, from: chainIndex)
                                    #endif
                                    Button("Remove", role: .destructive) { model.removeSlot(slot.id, from: chainIndex) }
                                    Divider()
                                }
                                if hasView {
                                    Button(showsView ? "Hide plugin view" : "Show plugin view") {
                                        model.setShowsMixerView(!showsView, slot.id, in: stripID)
                                    }
                                    Button("Show all plugin views in this strip") {
                                        for effect in effects { model.setShowsMixerView(true, effect.id, in: stripID) }
                                    }
                                    Button("Hide all plugin views in this strip") {
                                        for effect in effects { model.setShowsMixerView(false, effect.id, in: stripID) }
                                    }
                                }
                            }
                            // Like the menu's one-plugin view, small: its curve, graphics or
                            // interface – the others just as an entry.
                            if showsView {
                                StripMiniView(slot: slot, place: place)
                                    .opacity(slot.bypassed || chainOff ? 0.5 : 1)
                                    .saturation(slot.bypassed || chainOff ? 0 : 1)
                            }
                        }
                        // Dropped on it: placed before it.
                        .modifier(EffectDropTarget(pair: chainIndex, before: slot.id))
                    }
                    if effects.isEmpty {
                        Text("No effects").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                // As high as the space, so all of it – below and beside the effects, also when
                // there are some – takes a double-click (opens the plugin browser) and a drop
                // (the effect goes at the end). The effects take their own clicks.
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { if let chainIndex { model.addEffectWithBrowser(to: chainIndex) } }
                )
                .modifier(EffectDropTarget(pair: chainIndex, before: nil))
            }
            }
            }
        }
        .modifier(StripTop())
    }
}

/// A source's input gain, before its effect chain (for all mixes it is in): a knob,
/// double-click for 0 dB.
private struct SourceInputGain: View {
    @EnvironmentObject private var model: RouterModel
    let chainKey: String

    var body: some View {
        let db = model.sourceInputGain(chainKey)
        HStack(spacing: 4) {
            Text("Gain").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(String(format: "%+.1f dB", db))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(db == 0 ? .secondary : .primary)
            Knob(value: Binding(get: { db }, set: { model.setSourceInputGain($0, for: chainKey) }),
                 range: RouterModel.sourceInputGainRange, defaultValue: 0)
                .scaleEffect(0.8)
                .frame(width: 22, height: 22)
        }
        .help("Input gain before the effect chain (double-click the knob: 0 dB)")
    }
}

/// A small view of an effect in a strip, like the menu's one-plugin view: the EQ's curve, a
/// JSFX plugin's graphics, an Audio Unit's interface (a preview where another place shows it).
/// Nothing for effects without one (they are shown as their entry only).
private struct StripMiniView: View {
    @EnvironmentObject private var model: RouterModel
    let slot: EffectSlot
    /// Where it is shown (one place per mix: a shared chain is in several strips).
    let place: String

    var body: some View {
        switch slot.kind {
        case .eq(let profileID):
            if let profile = model.eqProfile(profileID) {
                EQCurveView(profile: profile).frame(height: 36)
            }
        case .jsfx:
            #if JSFX_GRAPHICS
            // The plugin's embedded view at the slot's own size (compact if it supports it).
            if let renderer = model.embeddedGraphicsRenderer(slot.id) {
                JSFXGraphicsEmbed(renderer: renderer, drivesCanvasSize: true)
                    .id(ObjectIdentifier(renderer))
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            #else
            EmptyView()
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
            if let unit = model.audioUnit(slot.id), !model.reduceGraphics {
                AUInterfacePanel(unit: unit, slotID: slot.id, place: place, maxHeight: 90)
                    .id(ObjectIdentifier(unit))
            }
            #else
            EmptyView()
            #endif
        case .clap:
            #if CLAP
            if let node = model.clapNode(slot.id), node.hasGUI, !model.reduceGraphics {
                CLAPInterfacePanel(slotID: slot.id, node: node, place: place, maxHeight: 90)
                    .id(ObjectIdentifier(node))
            }
            #else
            EmptyView()
            #endif
        }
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
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: "slider.vertical.3").resizable().scaledToFit()
                    // Dragged onto another mix: put before it (on the stereo mix: at the end).
                    .draggable(RouterModel.mixDragPrefix + mix.id.uuidString)
                    .help("Drag onto another mix to put it there")
            } title: {
                HStack(spacing: 2) {
                    // Its color (any routing entity can have one).
                    if let chain = model.mixChain(of: mix.id) { PairColorDot(pair: chain) }
                    MixNameField(mix: mix)
                }
            }
            if model.defaultMix == mix.id { NewAppsHeader() }

            MixFXList(mix: mix)

            FaderHeightHandleIfLists()
            PanControl(pan: mix.pan, stereo: true) { pan in
                model.updateMix(mix.id) { $0.pan = pan }
            }

            HStack(spacing: 4) {
                MuteButton(muted: mix.muted) {
                    model.updateMix(mix.id) { $0.muted.toggle() }
                }
                SoloButton(solo: mix.solo, help: Text("Solo: only the soloed mixes play (\(model.stereoMixName) plays on)")) {
                    model.updateMix(mix.id) { $0.solo.toggle() }
                }
            }

            FaderArea {
                VerticalFader(db: mix.volumeDB, range: InputMix.volumeRange,
                              help: Text("Volume of the mix (double-click: 0 dB)"),
                              retroAccent: model.mixChain(of: mix.id).flatMap { model.pairColor($0) } ?? .red) { db in
                    model.updateMix(mix.id) { $0.volumeDB = db }
                }
                MixMeters(index: index)
            }

            DecibelText(db: mix.volumeDB)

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
            DefaultMixToggle(mix: mix.id)
            Divider()
            Button("Delete the mix", role: .destructive) { model.removeMix(mix.id) }
        }
    }

    private func renameMix() {
        if let name = askForNewName(String(localized: "Rename “\(model.mixName(index))”"), current: mix.name) {
            model.updateMix(mix.id) { $0.name = name }
        }
    }

}

/// The stereo mix (the captured sum): every application that is in no input mix. Its volume and
/// mute apply before the routing, wherever the outputs play it.
private struct MainMixStrip: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: "desktopcomputer").resizable().scaledToFit()
                    // Dragged onto another mix: put before it.
                    .draggable(RouterModel.mixDragPrefix + model.stereoMix.id.uuidString)
                    .help("Drag onto another mix to put it there")
            } title: {
                HStack(spacing: 2) {
                    PairColorDot(pair: RouterModel.stereoMixChain)
                    MixNameField(mix: model.stereoMix)
                }
            }
            .help("All applications that are in no other mix, where the outputs' routing plays L, R or L+R")
            // What new applications come from, below the name of the mix they go to.
            if model.defaultMix == model.stereoMix.id { NewAppsHeader() }
            // "All interfaces": applications that also send something to a MasterChain device
            // have it twice (the stereo mix takes them whole).
            if model.capturesAllDevices {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    let doubled = MasterChainDevices.alsoPlayingElsewhere()
                    if !doubled.isEmpty {
                        Label(String(localized: "\(doubled.joined(separator: ", ")): also on a MasterChain device – twice in the main mix"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .help("With “All interfaces”, the main mix takes these applications whole – also what they send to a MasterChain device, which plays in its mix as well. With “System output” (or one device) it doesn't.")
                    }
                }
            }

            MixFXList(mix: model.stereoMix)

            FaderHeightHandleIfLists()
            PanControl(pan: model.mainMixPan, stereo: true) { model.mainMixPan = $0 }

            MuteButton(muted: model.mainMixMuted) { model.mainMixMuted.toggle() }

            FaderArea {
                VerticalFader(db: model.mainMixVolumeDB, range: InputMix.volumeRange,
                              help: Text("Volume of the mix, before the outputs' effects (double-click: 0 dB)"),
                              retroAccent: model.pairColor(RouterModel.stereoMixChain) ?? .red) { db in
                    model.mainMixVolumeDB = db
                }
                TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
                    let levels = model.mainMixMeters()
                    HStack(spacing: 2) {
                        VerticalLevelMeter(level: levels.left, width: 6)
                        VerticalLevelMeter(level: levels.right, width: 6)
                    }
                }
                .frame(minHeight: 30)
            }

            DecibelText(db: model.mainMixVolumeDB)

            // Where it plays, below its fader; what it takes.
            HStack(spacing: 4) {
                Text("Outputs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
                MainOutputsMenu()
            }
            .frame(maxWidth: .infinity, minHeight: stripFooterHeight, maxHeight: stripFooterHeight, alignment: .topLeading)
        }
        .modifier(StripBackground(highlighted: true, tint: model.pairColor(RouterModel.stereoMixChain), key: "stereo"))
        .contextMenu {
            let index = model.mixerOrder.firstIndex(of: model.stereoMix.id) ?? 0
            Button("Move left") { model.moveMix(model.stereoMix.id, by: -1) }
                .disabled(index == 0)
            Button("Move right") { model.moveMix(model.stereoMix.id, by: 1) }
                .disabled(index >= model.mixerOrder.count - 1)
            Divider()
            DefaultMixToggle(mix: model.stereoMix.id)
        }
    }
}

/// A mix in the mixer by its ID: the stereo mix's group or an input mix's.
private struct MixerMixGroup: View {
    @EnvironmentObject private var model: RouterModel
    let id: UUID

    var body: some View {
        if id == model.stereoMix.id {
            StereoMixGroup()
        } else if let index = model.inputMixes.firstIndex(where: { $0.id == id }) {
            MixGroup(index: index, mix: model.inputMixes[index])
        }
    }
}

/// The mix new applications go to: what they come from (the stereo mix's capture choice), and
/// that they come here.
private struct NewAppsHeader: View {
    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 3) {
                Label("Main mix", systemImage: "tray.and.arrow.down.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .help("Applications that start playing (without a rule of their own) come to this mix")
                DockToggle()
            }
            StereoMixCaptureMenu()
        }
    }
}

/// Whether the mix for new applications is docked on the mixer's left.
private struct DockToggle: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Button {
            model.mixerDocksDefaultMix.toggle()
        } label: {
            Image(systemName: model.mixerDocksDefaultMix ? "pin.fill" : "pin")
                .font(.caption2)
        }
        .buttonStyle(.borderless)
        .help(model.mixerDocksDefaultMix ? Text("Docked on the mixer's left (click: among the other mixes)")
                                         : Text("Among the other mixes (click: dock it on the mixer's left)"))
    }
}

/// "New applications come here" for a mix (in its menu).
private struct DefaultMixToggle: View {
    @EnvironmentObject private var model: RouterModel
    let mix: UUID

    var body: some View {
        let on = model.defaultMix == mix
        Button {
            model.defaultMixID = on ? nil : (mix == model.stereoMix.id ? nil : mix)
        } label: {
            if on { Label("New applications come here", systemImage: "checkmark") } else { Text("New applications come here") }
        }
        .disabled(on && mix == model.stereoMix.id)
    }
}

/// What the stereo mix takes (the system output, all interfaces, one device), as a menu that
/// looks like the outputs' menus.
private struct StereoMixCaptureMenu: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Menu {
            item(model.systemOutputName.map { String(localized: "System output (\($0))") } ?? String(localized: "System output"), uid: "")
            item(String(localized: "All interfaces (every app, wherever it plays)"), uid: RouterModel.captureAllDevices)
            Divider()
            ForEach(model.devices) { device in item(device.name, uid: device.uid) }
        } label: {
            Text(title).font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .help("Where new applications come from: the apps playing to the system output (follows System Settings → Sound), the apps on every interface, or those playing to one device – e.g. BlackHole, so only they go through MasterChain")
    }

    private func item(_ title: String, uid: String) -> some View {
        Button {
            model.captureUID = uid
        } label: {
            if model.captureUID == uid { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private var title: String {
        if model.captureUID.isEmpty {
            return model.systemOutputName.map { String(localized: "System output (\($0))") } ?? String(localized: "System output")
        }
        if model.capturesAllDevices { return String(localized: "All interfaces") }
        return model.captureDevice?.name ?? String(localized: "– device not connected –")
    }
}

/// A mix's name, edited in place: taken over without spaces at its start and end when the
/// field is left or Return is pressed (while typing, spaces between words stay possible).
private struct MixNameField: View {
    @EnvironmentObject private var model: RouterModel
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
                .onChange(of: focused) { if !focused, editing { commit() } }
        } else {
            let own = RouterModel.hasOwnName(mix.name, stereo: mix.id == model.stereoMix.id)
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
        if name != mix.name { model.updateMix(mix.id) { $0.name = name } }
    }
}

/// The output pairs that play the stereo mix (L/R on both channels; the menu bar sets each
/// channel on its own) – the same as in the menu bar.
private struct MainOutputsMenu: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        let pairs = Array(0..<model.pairCount)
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
        .help("Output pairs that play this mix – through their effect chains (L, R or L+R per channel in the menu bar)")
    }
}

/// The output pairs a mix plays on – the same as the mixes button in the menu bar.
private struct OutputPairsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        Menu {
            ForEach(0..<model.pairCount, id: \.self) { pair in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.updateMix(mix.id) { mix in
                        if on {
                            mix.outputPairs.removeAll { $0 == pair }
                            mix.pairRoutes[String(pair)] = nil
                        } else {
                            mix.outputPairs = (mix.outputPairs + [pair]).sorted()
                        }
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
        .help("Output pairs the mix plays on – through their effect chains")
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
            item.isEnabled = !model.mixes(containing: kind.key).contains(mix.id)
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
        // MasterChain's own devices: whatever other applications (or browser tabs) play to one.
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "MasterChain devices (for browser tabs, apps' output settings)")))
        let devices = MasterChainDevices.usable()
        for device in devices {
            add(.device(uid: device.uid, name: device.name), device.name)
        }
        if devices.count < MasterChainDevices.count {
            menu.addItem(ClosureMenuItem(title: String(localized: "Create MasterChain devices (\(MasterChainDevices.count))")) {
                model.createMasterChainDevices()
            })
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
/// Moved only by dragging its knob (it follows the mouse from where it was grabbed, without
/// jumping); a click elsewhere does nothing. Double-click anywhere on it for 0 dB. A dB scale
/// at its left; its tooltip shows the value.
private struct VerticalFader: View {
    @EnvironmentObject private var model: RouterModel
    let db: Double
    let range: ClosedRange<Double>
    /// What it sets (the tooltip, after the value).
    var help: Text = Text(verbatim: "")
    /// A desk's fader cap (mixes, stereo mix) with its line in this color; nil: a plain one.
    var retroAccent: Color? = nil
    let onChange: (Double) -> Void

    /// The scale's marks (those in the range; the bottom one is -∞).
    private static let marks: [Double] = [12, 6, 0, -6, -12, -24, -40]
    private let scaleWidth: CGFloat = 18
    private let trackWidth: CGFloat = 26

    private var thumbHeight: CGFloat { retroAccent == nil ? 14 : 42 }
    /// How far around the knob a grab still counts.
    private let grabSlop: CGFloat = 3

    private enum Drag: Equatable {
        /// Grabbed at the knob: where the mouse is relative to the knob's center, and the
        /// value when it was grabbed (for the change shown while dragging).
        case knob(offset: CGFloat, startDB: Double)
        /// Started elsewhere: ignored.
        case elsewhere
    }
    @State private var drag: Drag?

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.height - thumbHeight, 1)
            let position = Self.position(db, range: range)
            HStack(spacing: 0) {
                scale(height: geo.size.height, travel: travel)
                    .frame(width: scaleWidth)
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
                    Group {
                        if let retroAccent {
                            RetroFaderCap(accent: retroAccent, glass: model.glassWindows)
                                .frame(width: 28, height: thumbHeight)
                        } else {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(nsColor: .controlColor))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.6)))
                                .overlay(Rectangle().fill(Color.primary.opacity(0.6)).frame(height: 1))
                                .frame(width: 24, height: thumbHeight)
                                .shadow(radius: 1, y: 1)
                        }
                    }
                    .offset(y: -travel * position)
                    // While dragged: the value right above the knob, and how much it changed.
                    if case .knob(_, let startDB) = drag {
                        Text(Self.valueText(db, range: range) + " dB  Δ " + Self.changeText(from: startDB, to: db, range: range) + " dB")
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .fixedSize()
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                            .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
                            .offset(y: -travel * position - thumbHeight - 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if drag == nil {
                            // The knob's center, from the top.
                            let center = geo.size.height - thumbHeight / 2 - travel * position
                            let offset = value.startLocation.y - center
                            drag = abs(offset) <= thumbHeight / 2 + grabSlop ? .knob(offset: offset, startDB: db) : .elsewhere
                        }
                        guard case .knob(let offset, _) = drag else { return }
                        let center = value.location.y - offset
                        let fraction = (geo.size.height - thumbHeight / 2 - center) / travel
                        onChange(Self.decibels(at: Double(min(max(fraction, 0), 1)), range: range))
                    }
                    .onEnded { _ in drag = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
                .frame(width: trackWidth)
            }
        }
        .frame(width: scaleWidth + trackWidth)
        // Above the meters beside it: the value shown while dragging reaches over them.
        .zIndex(1)
        .help(Text(Self.valueText(db, range: range) + " dB") + Text(verbatim: " – ") + help)
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityLabel(Text("Level"))
        .accessibilityValue(Text(String(format: "%.1f dB", db)))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(db + (direction == .increment ? 1 : -1), range.lowerBound), range.upperBound))
        }
    }

    /// The scale: a tick and the value at each mark, at the knob's center for that value.
    private func scale(height: CGFloat, travel: CGFloat) -> some View {
        let values = Self.marks.filter { range.contains($0) && $0 > range.lowerBound } + [range.lowerBound]
        return ZStack(alignment: .topTrailing) {
            ForEach(values, id: \.self) { value in
                let y = height - thumbHeight / 2 - travel * Self.position(value, range: range)
                HStack(spacing: 1) {
                    Text(Self.scaleText(value, range: range))
                        .font(.system(size: 8).monospacedDigit())
                        .foregroundStyle(value == 0 ? Color.primary.opacity(0.7) : Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    Rectangle()
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 3, height: 1)
                }
                .frame(height: 10)
                .offset(y: y - 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func scaleText(_ value: Double, range: ClosedRange<Double>) -> String {
        if value <= range.lowerBound { return "-∞" }
        return value > 0 ? "+\(Int(value))" : "\(Int(value))"
    }

    /// The change during a drag in dB, with its sign ("±∞" to or from the bottom).
    static func changeText(from start: Double, to db: Double, range: ClosedRange<Double>) -> String {
        if start <= range.lowerBound, db <= range.lowerBound { return "0.0" }
        if start <= range.lowerBound { return "+∞" }
        if db <= range.lowerBound { return "-∞" }
        return String(format: "%+.1f", db - start)
    }

    /// The value as in the tooltip: "-∞" at the bottom, else with one decimal and its sign.
    static func valueText(_ db: Double, range: ClosedRange<Double>) -> String {
        db <= range.lowerBound ? "-∞" : String(format: "%+.1f", db)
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
        Text((db <= MixSource.gainRange.lowerBound ? "-∞" : String(format: "%+.1f", db)) + " dB")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

private struct SoloButton: View {
    let solo: Bool
    let help: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("S")
                .font(.caption.weight(.bold))
                .frame(width: 30, height: 18)
                .foregroundStyle(solo ? Color.black : Color.primary)
                .background(RoundedRectangle(cornerRadius: 3).fill(solo ? Color.yellow : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(help)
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

/// Pan (mono) or balance (stereo): a small horizontal slider. Drag to change; a double-click
/// or a click with the middle mouse button (wheel) sets it to the middle.
private struct PanControl: View {
    let pan: Double
    let stereo: Bool
    let onChange: (Double) -> Void

    var body: some View {
        VStack(spacing: 1) {
            GeometryReader { geo in
                let width = max(geo.size.width - 10, 1)
                let x = 5 + width * (min(max(pan, -1), 1) + 1) / 2
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 3)
                    // From the middle to the value.
                    Capsule().fill(Color.accentColor)
                        .frame(width: abs(x - geo.size.width / 2), height: 3)
                        .offset(x: min(x, geo.size.width / 2))
                    Rectangle().fill(Color.secondary.opacity(0.7)).frame(width: 1, height: 7)
                        .offset(x: geo.size.width / 2)
                    Circle().fill(Color(nsColor: .controlColor))
                        .overlay(Circle().stroke(Color.secondary.opacity(0.7)))
                        .frame(width: 10, height: 10)
                        .offset(x: x - 5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let value = (drag.location.x - 5) / width * 2 - 1
                    let clamped = Double(min(max(value, -1), 1))
                    onChange(abs(clamped) < 0.04 ? 0 : clamped)
                })
                .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
                .overlay(MiddleClick { onChange(0) })
            }
            .frame(height: 12)
            Text(text)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .onTapGesture(count: 2) { onChange(0) }
        }
        .frame(height: 24)
        .help(stereo ? Text("Balance (double-click or middle-click: middle)") : Text("Pan (double-click or middle-click: middle)"))
        .accessibilityElement()
        .accessibilityLabel(stereo ? Text("Balance") : Text("Pan"))
        .accessibilityValue(Text(text))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(pan + (direction == .increment ? 0.1 : -0.1), -1), 1))
        }
    }

    private var text: String {
        let percent = Int((pan * 100).rounded())
        if percent == 0 { return "C" }
        return percent < 0 ? "\(-percent)L" : "\(percent)R"
    }
}

/// Catches clicks with the middle mouse button (SwiftUI has no gesture for them); other clicks
/// go through to the views below.
private struct MiddleClick: NSViewRepresentable {
    let action: () -> Void

    final class CatcherView: NSView {
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only take the event while it is a middle click.
            guard let event = NSApp.currentEvent,
                  [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(event.type) else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 { action() } else { super.otherMouseDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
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

/// A mix source's icon: the application's (faded while it isn't running, with `dimsStopped`) or
/// a symbol for an input or a device. Mixer and audio graph.
struct SourceIcon: View {
    @EnvironmentObject private var model: RouterModel
    let kind: MixSource.Kind
    var dimsStopped = true

    var body: some View {
        switch kind {
        case .app(let bundleID, _):
            if let image = model.appIcon(bundleID) {
                Image(nsImage: image).resizable().opacity(!dimsStopped || model.isAppRunning(bundleID) ? 1 : 0.4)
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit()
            }
        case .input:
            Image(systemName: "mic").resizable().scaledToFit()
        case .inputPair:
            Image(systemName: "mic.and.signal.meter").resizable().scaledToFit()
        case .device:
            Image(systemName: "hifispeaker.and.appletv").resizable().scaledToFit()
        }
    }
}

/// A mixing desk's fader cap, as on older consoles: long, light, shaped for the fingertip (two
/// hollows, falling towards a line across its middle – red, or the strip's color with color
/// coding). With glass windows a glass one (the window shows through, white-tinted).
private struct RetroFaderCap: View {
    let accent: Color
    let glass: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            if glass {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.white.opacity(0.35))
            } else {
                shape.fill(Color(white: 0.93))
            }
            // The two hollows: light at the cap's ends, darker towards the middle (where the
            // finger rests), lit again right at the line.
            VStack(spacing: 0) {
                LinearGradient(colors: [.white.opacity(glass ? 0.75 : 0.9), Color(white: 0.55).opacity(glass ? 0.35 : 0.55)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [Color(white: 0.5).opacity(glass ? 0.35 : 0.55), .white.opacity(glass ? 0.6 : 0.85)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipShape(shape)
            // Ribs across each hollow.
            VStack(spacing: 0) {
                ribs
                Spacer(minLength: 6)
                ribs
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 3)
            // The line: where the value is read.
            Rectangle()
                .fill(accent)
                .frame(height: 2.5)
                .shadow(color: accent.opacity(0.6), radius: glass ? 2 : 0.5)
        }
        // Rounded sides, like a cap seen from the front.
        .overlay(
            LinearGradient(colors: [.black.opacity(0.18), .clear, .clear, .black.opacity(0.22)],
                           startPoint: .leading, endPoint: .trailing)
                .clipShape(shape)
        )
        .overlay(shape.strokeBorder(glass ? Color.white.opacity(0.7) : Color.black.opacity(0.35), lineWidth: 0.8))
        .overlay(alignment: .top) {
            Capsule().fill(Color.white.opacity(0.9)).frame(height: 1).padding(.horizontal, 3).padding(.top, 1)
        }
        .shadow(color: .black.opacity(glass ? 0.25 : 0.4), radius: 2, y: 2)
    }

    private var ribs: some View {
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { _ in
                Rectangle()
                    .fill(Color.black.opacity(glass ? 0.12 : 0.15))
                    .frame(height: 0.8)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.6)).frame(height: 0.5).offset(y: 0.8)
                    }
            }
        }
    }
}

/// The outputs as strips (when shown): each pair with its effect chain, mute, volume and meters
/// (after the volume) – what the outputs play, as at a desk's master section.
private struct OutputsGroup: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .top, spacing: 4) {
            ForEach(model.chainPairs, id: \.self) { pair in
                OutputStrip(pair: pair)
            }
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(shape.fill(model.glassWindows ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color.secondary.opacity(0.12))))
        .overlay(shape.strokeBorder(
            LinearGradient(colors: [Color.primary.opacity(0.35), Color.primary.opacity(0.12)], startPoint: .top, endPoint: .bottom),
            lineWidth: 1.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        // Its label in the frame's top edge, like a section of a desk (the strips keep the
        // mixes' height, so the faders line up).
        .overlay(alignment: .top) {
            Label("Outputs", systemImage: "hifispeaker.2.fill")
                .font(.system(size: 9, weight: .bold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .offset(y: -7)
        }
        .padding(.top, 4)
    }
}

/// An output pair's strip: its chain, mute, volume (as the volume keys and the menu set it) and
/// its meters.
private struct OutputStrip: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    /// The volume's range in dB (its level is a gain up to 1, i.e. 0 dB; the bottom is silence).
    private static let range: ClosedRange<Double> = -60...0

    /// A stable ID for the strip's plugin views.
    private var stripID: UUID {
        UUID(uuidString: String(format: "0000FFFF-0000-0000-0000-%012d", pair)) ?? UUID()
    }

    private func db(_ level: Double) -> Double {
        level <= 0 ? Self.range.lowerBound : max(40 * log10(level), Self.range.lowerBound)
    }

    private func level(_ db: Double) -> Double {
        db <= Self.range.lowerBound + 0.01 ? 0 : min(pow(10, db / 40), 1)
    }

    var body: some View {
        let volume = model.volume(for: pair)
        let volumeDB = db(volume.level)
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: "hifispeaker.2").resizable().scaledToFit()
            } title: {
                HStack(spacing: 2) {
                    PairColorDot(pair: pair)
                    Text(String(localized: "Outputs \(model.pairLabel(pair))"))
                }
            }
            // What it plays, right below its name (like the stereo mix's capture menu).
            PairSourcesMenu(pair: pair)

            StripFXList(chainIndex: pair, effects: model.chain(for: pair), stripID: stripID, place: "mixer-out-\(pair)",
                        rackHelp: Text("The outputs' effect chain in a window of its own (a column or a row)"),
                        editorHelp: Text("The outputs' effect chain, in the effects window"),
                        onRack: { model.showRack(pair: pair) },
                        onEditor: { model.showEffectsEditor(pair: pair) }) {
                EmptyView()
            }

            FaderHeightHandleIfLists()

            MuteButton(muted: volume.muted) {
                model.updateVolume(for: pair) { $0.muted.toggle() }
            }

            FaderArea {
                VerticalFader(db: volumeDB, range: Self.range,
                              help: Text("Volume of the outputs (as the volume keys set it; double-click: 0 dB)"),
                              retroAccent: model.pairColor(pair) ?? .red) { db in
                    let new = level(db)
                    model.updateVolume(for: pair) { $0.level = new }
                }
                TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
                    let levels = model.outputMeters(pair)
                    HStack(spacing: 2) {
                        VerticalLevelMeter(level: levels.left, width: 6)
                        VerticalLevelMeter(level: levels.right, width: 6)
                    }
                }
                .frame(minHeight: 120)
            }

            DecibelText(db: volume.level <= 0 ? -.infinity : volumeDB)

            Toggle(isOn: Binding(get: { volume.followsVolumeKeys },
                                 set: { on in model.updateVolume(for: pair) { $0.followsVolumeKeys = on } })) {
                Text("Volume keys").font(.caption)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .frame(maxWidth: .infinity, minHeight: stripFooterHeight, maxHeight: stripFooterHeight, alignment: .topLeading)
            .help("The keyboard's volume keys change these outputs")
        }
        .modifier(StripBackground(highlighted: true, tint: model.pairColor(pair), key: "out-\(pair)"))
    }
}

/// What an output pair plays: the stereo mix and the input mixes, each switched on or off here
/// (the same as the mixes' outputs menus).
private struct PairSourcesMenu: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        Menu {
            let stereo = model.playsMainMix(onPair: pair)
            Button {
                model.setMainMix(onPair: pair, !stereo)
            } label: {
                if stereo { Label(model.stereoMixName, systemImage: "checkmark") } else { Text(model.stereoMixName) }
            }
            if !model.inputMixes.isEmpty { Divider() }
            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.updateMix(mix.id) { mix in
                        if on {
                            mix.outputPairs.removeAll { $0 == pair }
                            mix.pairRoutes[String(pair)] = nil
                        } else {
                            mix.outputPairs = (mix.outputPairs + [pair]).sorted()
                        }
                    }
                } label: {
                    if on { Label(model.mixName(index), systemImage: "checkmark") } else { Text(model.mixName(index)) }
                }
            }
        } label: {
            Text(title).font(.caption).lineLimit(2)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("What these outputs play: the mixes (through the outputs' effect chain)")
    }

    private var title: String {
        var names: [String] = []
        if model.playsMainMix(onPair: pair) { names.append(model.stereoMixName) }
        for (index, mix) in model.inputMixes.enumerated() where mix.outputPairs.contains(pair) {
            names.append(model.mixName(index))
        }
        return names.isEmpty ? String(localized: "Nothing") : names.joined(separator: ", ")
    }
}
