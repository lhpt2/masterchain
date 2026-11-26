import AppKit
import MasterChainCore
import SwiftUI

@main
struct MasterChainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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

/// Opening MasterChain again while it runs (Finder, Spotlight, the Dock): the overview comes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let reopened = Notification.Name("MasterChainReopened")

    /// MasterChain's own "Quit" (menu, settings, command line): quits without asking.
    private static var quitting = false

    @MainActor
    static func quit() {
        quitting = true
        NSApp.terminate(nil)
    }

    /// "Quit" from the Dock (or ⌘Q in a window): as set in Settings → General – close the
    /// windows and keep running in the menu bar, ask, or quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.quitting { return .terminateNow }
        // Logging out, restarting, shutting down: always.
        if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason) != nil {
            return .terminateNow
        }
        return MainActor.assumeIsolated {
            switch DockQuitBehavior.current {
            case .quit:
                return .terminateNow
            case .keepRunning:
                Self.closeWindows()
                return .terminateCancel
            case .ask:
                let alert = NSAlert()
                alert.messageText = String(localized: "Keep MasterChain running in the menu bar?")
                alert.informativeText = String(localized: "Its windows close; the audio and the menu bar icon stay. (Settings → General: what Quit in the Dock does.)")
                alert.addButton(withTitle: String(localized: "Keep running"))
                alert.addButton(withTitle: String(localized: "Quit"))
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = String(localized: "Don't ask again")
                let keep = alert.runModal() == .alertFirstButtonReturn
                if alert.suppressionButton?.state == .on {
                    DockQuitBehavior.current = keep ? .keepRunning : .quit
                }
                if keep {
                    Self.closeWindows()
                    return .terminateCancel
                }
                return .terminateNow
            }
        }
    }

    /// Every window closes (the Dock icon goes with them); the menu bar icon stays.
    @MainActor
    private static func closeWindows() {
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) {
            window.performClose(nil)
            if window.isVisible { window.close() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: Self.reopened, object: nil)
        return false
    }
}


/// What "Quit" in the Dock does.
enum DockQuitBehavior: String, CaseIterable, Identifiable {
    case ask, keepRunning, quit

    var id: String { rawValue }

    static var current: DockQuitBehavior {
        get { UserDefaults.standard.string(forKey: "dockQuitBehavior").flatMap(DockQuitBehavior.init(rawValue:)) ?? .ask }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "dockQuitBehavior") }
    }

    var title: String {
        switch self {
        case .ask: return String(localized: "Ask")
        case .keepRunning: return String(localized: "Close the windows, keep running in the menu bar")
        case .quit: return String(localized: "Quit MasterChain")
        }
    }
}


struct ContentView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MasterChain").font(.headline)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.isRunning },
                    set: { $0 ? model.start() : model.stop() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            ScenesMenu()

            StereoMixCapturePicker(title: Text("Redirect from"))

            // MasterChain's own outputs (Settings → Audio: their channels and the interfaces
            // behind them).
            HStack {
                let interfaces = InterfaceCombination.current?.members.filter { !InterfaceCombination.isPlaceholder($0.uid) } ?? []
                Text(String(localized: "Outputs: \(model.outputChannelCount) channels"))
                Text(interfaces.map(\.name).joined(separator: " + "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Interfaces…") { model.showSettings() }
                    .controlSize(.small)
            }

            if let device = model.selectedDevice {
                RoutingView(device: device)
                Divider()
                VolumeView()
                Divider()
                EffectsSummaryView()
            }

            if model.systemOutputIsAggregate, model.captureDevice == nil {
                Label("The system output is an aggregate device: MasterChain only gets silence from it, and the apps stay muted. Set the system output (System Settings → Sound) to your audio interface; choose the aggregate device in MasterChain only.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if let suggestion = model.suggestedSystemOutput {
                    Button("Use “\(suggestion.name)” as system output") { model.useSuggestedSystemOutput() }
                        .controlSize(.small)
                }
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
                Button("About") { AboutWindow.show() }
                Button("Quit") {
                    model.stop()
                    AppDelegate.quit()
                }
            }
        }
        .padding(14)
        // Wide enough for the outputs' names next to their routing (source, input, mixes).
        .frame(width: 470)
        .fitsWindowToContent()
    }
}

/// Switches a pair's whole effect chain on or off (bypass), keeping each effect's own setting.
struct ChainBypassToggle: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        let bypassed = model.isChainBypassed(pair)
        Button {
            model.setChainBypassed(!bypassed, for: pair)
        } label: {
            Image(systemName: "power")
                // Red while bypassed: the pair plays without its effects.
                .foregroundStyle(model.chain(for: pair).isEmpty ? Color.secondary : (bypassed ? Color.red : Color.green))
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .disabled(model.chain(for: pair).isEmpty)
        .help(bypassed ? Text("Effects of this pair are bypassed. Click to turn them on.")
                       : Text("Click to bypass all effects of this pair."))
    }
}

/// Effect chain summary per output pair, with a button to open the effects editor.
struct EffectsSummaryView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(model.chainPairs, id: \.self) { pair in
                pairHeader(pair)
                if !model.isChainBypassed(pair), !model.chain(for: pair).isEmpty {
                    switch model.menuEffectsMode {
                    case .compact:
                        EmptyView()
                    case .list:
                        MenuEffectList(pair: pair)
                    case .single:
                        MenuSinglePlugin(pair: pair)
                    }
                }
            }
        }
    }

    /// "Effects", then icons: view (compact / list / one plugin), rack, effects window, more.
    private var header: some View {
        HStack(spacing: 10) {
            Text("Effects").font(.subheadline).foregroundStyle(.secondary)
            Spacer()

            Picker("View", selection: $model.menuEffectsMode) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .help(Text(mode.label))
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Compact summary, list of all effects, or one plugin at a time")

            #if !MINIMAL
            // A rack per chain: the outputs', the stereo mix's, the mixes'.
            Menu {
                Section("Outputs") {
                    ForEach(model.chainPairs, id: \.self) { pair in
                        Button("Chain \(model.pairLabel(pair))") { model.showRack(pair: pair) }
                    }
                }
                Section("Mixes") {
                    Button(model.pairLabel(RouterModel.stereoMixChain)) { model.showMixRack(model.stereoMix.id) }
                    ForEach(model.inputMixes) { mix in
                        Button(model.mixChain(of: mix.id).map { model.pairLabel($0) } ?? mix.name) { model.showMixRack(mix.id) }
                    }
                }
            } label: {
                Image(systemName: "rectangle.split.3x1")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Rack: the plugins of one chain in a window of their own – also usable as a desktop widget")
            #endif

            Button { model.showEffectsEditor() } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Effects window")

            Button { model.showMixer() } label: {
                Image(systemName: "slider.vertical.3")
            }
            .buttonStyle(.borderless)
            .help("Input mixer: mixes of applications and inputs, each with its own effect chain")

            Button { model.showGraph() } label: {
                Image(systemName: "point.3.connected.trianglepath.dotted")
            }
            .buttonStyle(.borderless)
            .help("Audio graph: sources → mixes → outputs; drag to reroute")

            Button { model.showOverview() } label: {
                Image(systemName: "rectangle.split.3x1")
            }
            .buttonStyle(.borderless)
            .help("Overview: columns of plugins with their graphics, the mixer below")

            Menu {
                Button("Settings…") { model.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                Button("Rules for applications…") { model.showRules() }
                Divider()
                Toggle("Color by output pair", isOn: $model.colorCodePairs)
                Toggle("Distinct colors automatically", isOn: $model.distinctColors)
                    .disabled(!model.colorCodePairs)
                    .help("Colors you didn't choose are spread evenly over all output pairs, mixes and the stereo mix, so each looks different")
                Button("Reset colors") { model.resetPairColors() }
                    .disabled(!model.colorCodePairs)
                Divider()
                Toggle("Glass windows", isOn: $model.glassWindows)
                    .help("Translucent backgrounds for the rack, effects and plugin windows")
                Toggle("Reduce graphics load", isOn: $model.reduceGraphics)
                    .help("Plugin graphics, meters and previews refresh less often – for many plugins on screen. Audio is not affected.")
                Toggle("Minimal title bars", isOn: $model.minimalTitleBars)
                    .help("Plugin, EQ and rack windows without a title, with a see-through title bar – more like widgets")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More: color coding by output pair, glass windows")
        }
    }

    private func pairHeader(_ pair: Int) -> some View {
        HStack(spacing: 6) {
            ChainBypassToggle(pair: pair)
            PairColorDot(pair: pair)
            Button {
                model.showEffectsEditor(pair: pair)
            } label: {
                HStack {
                    Text(model.pairLabel(pair))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)
                    Text(model.chainTitle(for: pair))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .strikethrough(model.isChainBypassed(pair))
                        .help(model.chainSummary(for: pair))
                        .foregroundStyle(model.chain(for: pair).isEmpty || model.isChainBypassed(pair) ? .secondary : .primary)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Switches one effect on or off (bypass), styled like the chain's power button.
struct EffectPowerButton: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    let slot: EffectSlot

    var body: some View {
        Button {
            model.updateSlot(slot.id, in: pair) { $0.bypassed.toggle() }
        } label: {
            Image(systemName: "power")
                .foregroundStyle(slot.bypassed ? Color.secondary : Color.green)
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .help(slot.bypassed ? Text("This effect is bypassed. Click to turn it on.")
                            : Text("Click to bypass this effect."))
    }
}

/// Buttons to open an effect: its own window (plugins with graphics) and the effects editor.
private struct EffectOpenButtons: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    let slot: EffectSlot

    var body: some View {
        HStack(spacing: 6) {
            Button { model.openJSFXGraphics(slot.id) } label: { Image(systemName: "macwindow") }
                .buttonStyle(.borderless)
                .disabled(!model.canOpenWindow(slot.id))
                .help("Open the effect's own window")
            Button { model.showEffectsEditor(pair: pair, slot: slot.id) } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless)
                .help("Show this effect in the effects window")
        }
    }
}

/// All effects of a pair's chain: bypass each one, open its window or show it in the editor.
private struct MenuEffectList: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.chain(for: pair).enumerated()), id: \.element.id) { index, slot in
                HStack(spacing: 6) {
                    PairColorBar(pair: pair)
                    EffectPowerButton(pair: pair, slot: slot)
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(model.slotName(slot))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(slot.bypassed ? .secondary : .primary)
                    Spacer(minLength: 4)
                    EffectOpenButtons(pair: pair, slot: slot)
                }
                .font(.callout)
            }
        }
        .padding(.leading, 28)
    }
}

/// One effect of a pair's chain at a time – with its graphics or EQ curve – switchable with ‹ ›.
private struct MenuSinglePlugin: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        let chain = model.chain(for: pair)
        if let slot = model.menuSlot(for: pair) {
            let index = chain.firstIndex { $0.id == slot.id } ?? 0
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button { model.stepMenuSlot(for: pair, by: -1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                        .disabled(chain.count < 2)
                        .help("Previous effect")
                    Text("\(index + 1)/\(chain.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button { model.stepMenuSlot(for: pair, by: 1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                        .disabled(chain.count < 2)
                        .help("Next effect")
                    EffectPowerButton(pair: pair, slot: slot)
                    Text(model.slotName(slot))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    EffectOpenButtons(pair: pair, slot: slot)
                }
                .font(.callout)

                Group {
                    switch slot.kind {
                    case .eq(let profileID):
                        if let profile = model.eqProfile(profileID) {
                            EQCurveView(profile: profile).frame(height: 60)
                        }
                    case .jsfx:
                        #if JSFX_GRAPHICS
                        if let renderer = model.graphicsRenderer(slot.id) {
                            JSFXGraphicsPanel(renderer: renderer, maxHeight: 180)
                        }
                        #else
                        EmptyView()
                        #endif
                    case .audioUnit:
                        #if AUDIO_UNITS
                        // Its interface (not with "Reduce graphics load"; then use its window).
                        if let unit = model.audioUnit(slot.id), !model.reduceGraphics {
                            AUInterfacePanel(unit: unit, slotID: slot.id, place: "menu", maxHeight: 180)
                                .id(ObjectIdentifier(unit))
                        }
                        #else
                        EmptyView()
                        #endif
                    case .clap:
                        // No CLAP windows on the Mac yet: its parameters are in the effects window.
                        EmptyView()
                    }
                }
                .opacity(slot.bypassed ? 0.5 : 1)
            }
            .padding(.leading, 8)
            .overlay(alignment: .leading) { PairColorBar(pair: pair) }
            .padding(.leading, 20)
        }
    }
}

/// Volume slider, mute and "follows volume keys" switch per output pair.
struct VolumeView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Volume").font(.subheadline).foregroundStyle(.secondary)

            ForEach(model.activePairs, id: \.self) { pair in
                let volume = model.volume(for: pair)
                HStack(spacing: 8) {
                    PairColorDot(pair: pair)
                    Text(model.pairLabel(pair))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)

                    Button {
                        model.updateVolume(for: pair) { $0.muted.toggle() }
                    } label: {
                        Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 20)
                            .foregroundStyle(volume.muted ? Color.red : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .help(volume.muted ? Text("Unmute") : Text("Mute"))

                    Slider(value: Binding(
                        get: { volume.level },
                        set: { level in model.updateVolume(for: pair) { $0.level = level; $0.muted = false } }
                    ), in: 0...1)
                    .disabled(volume.muted)

                    Text("\(Int((volume.level * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)

                    Toggle(isOn: Binding(
                        get: { volume.followsVolumeKeys },
                        set: { follows in model.updateVolume(for: pair) { $0.followsVolumeKeys = follows } }
                    )) {
                        Image(systemName: "keyboard")
                    }
                    .toggleStyle(.button)
                    .disabled(!model.volumeKeysEnabled)
                    .help("Control this pair with the volume keys")
                }
            }

            Toggle("Control with volume keys", isOn: $model.volumeKeysEnabled)
                .toggleStyle(.checkbox)

            if model.needsAccessibilityPermission {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MasterChain needs the Accessibility permission to use the volume keys.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Accessibility settings") { model.openAccessibilitySettings() }
                        .controlSize(.small)
                }
            }
        }
        .onAppear { model.ensureRoutes() }
    }
}

/// List of all outputs of the selected device with a source picker per channel.
struct RoutingView: View {
    @EnvironmentObject private var model: RouterModel
    let device: OutputDevice
    /// Interfaces with many outputs: show all, or only the first pairs (no scroll bar in the menu).
    @AppStorage("routingShowsAllOutputs") private var showsAll = false
    /// Routing one channel at a time instead of stereo pairs (shared with the routing matrix).
    @AppStorage("routingMatrixSinglePoints") private var singleChannels = false
    private static let collapsedChannels = 8 // 4 pairs

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Outputs").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.showRoutingMatrix()
                } label: {
                    Label("Matrix", systemImage: "square.grid.3x3")
                }
                .buttonStyle(.borderless)
                .help("The routing as a matrix: sources down, output channels across (swap left and right there too)")
                // The same switch as in the routing matrix.
                StereoLinkButton(unlinked: $singleChannels)
                    .controlSize(.small)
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

            // The first 4 pairs, and the rest on request. All of them: scrollable above 12 channels
            // (a fixed height – an unbounded ScrollView would collapse in the menu bar window).
            if showsAll && channelCount > 12 {
                ScrollView { rows.padding(.trailing, 8) }
                    .frame(height: 320)
            } else {
                rows
            }
            if channelCount > Self.collapsedChannels {
                Button {
                    showsAll.toggle()
                } label: {
                    Label(showsAll ? String(localized: "Show fewer outputs")
                                   : String(localized: "Show all outputs (\(channelCount))"),
                          systemImage: showsAll ? "chevron.up" : "chevron.down")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .onAppear { model.ensureRoutes() }
    }

    private var channelCount: Int { min(device.outputChannels, StereoRouter.maxChannels) }
    private var shownChannels: Int { showsAll ? channelCount : min(channelCount, Self.collapsedChannels) }

    /// How many mixes each pair's card shows (the others: in the routing matrix).
    private static let mixesInMenu = 6

    private var shownPairs: Int { (shownChannels + 1) / 2 }

    /// One card per output pair: its label (and the driver's names), what it plays in one line,
    /// the mixes on it; below, a row per channel with its source.
    private var rows: some View {
        VStack(spacing: 6) {
            ForEach(0..<shownPairs, id: \.self) { pair in
                pairCard(pair)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pairCard(_ pair: Int) -> some View {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < shownChannels }
        let off = channels.allSatisfy { model.source(for: $0) == .off } && model.mixes(onPair: pair).isEmpty
        return HStack(spacing: 0) {
            // The pair's color (when color coding is on).
            if model.colorCodePairs {
                PairColorBar(pair: pair, width: 4)
                    .padding(.trailing, 6)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.pairLabel(pair))
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                    if let names = pairNames(2 * pair) {
                        Text(names)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(summary(pair, channels: channels))
                        .font(.caption)
                        .foregroundStyle(off ? .tertiary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                // A small output matrix, wide and low: the pair's channels down, the stereo mix
                // and the first mixes across (all of them in the routing matrix).
                HStack(alignment: .bottom, spacing: 6) {
                    OutputMatrix(channels: channels.first!..<(channels.last! + 1),
                                 mixes: Array(0..<min(model.inputMixes.count, Self.mixesInMenu)),
                                 cell: 22, labelWidth: 44, showsHeader: false, transposed: true)
                    Spacer(minLength: 0)
                    if model.inputMixes.count > Self.mixesInMenu {
                        Button(String(localized: "+\(model.inputMixes.count - Self.mixesInMenu) mixes: matrix…")) { model.showRoutingMatrix() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(off ? 0.04 : 0.09)))
        .opacity(off ? 0.65 : 1)
    }

    /// What a pair plays, in one line: the stereo mix (as L/R, mono, or one side), inputs, the
    /// mixes on it, and how many effects its chain runs.
    private func summary(_ pair: Int, channels: [Int]) -> String {
        let sources = channels.map { model.source(for: $0) }
        var parts: [String] = []
        let fromMix = sources.filter { $0 == .left || $0 == .right || $0 == .mono }
        if !fromMix.isEmpty {
            let how: String
            if sources == [.left, .right] {
                how = String(localized: "Stereo mix")
            } else if fromMix.allSatisfy({ $0 == .mono }) {
                how = String(localized: "Stereo mix (mono)")
            } else {
                how = String(localized: "Stereo mix (\(sources.map { short($0) }.joined(separator: "/")))")
            }
            parts.append(how)
        }
        let inputs = sources.compactMap(\.inputIndex).map { String(localized: "In \($0 + 1)") }
        if !inputs.isEmpty { parts.append(inputs.joined(separator: "/")) }
        let mixes = model.mixes(onPair: pair).map { model.mixName($0) }
        parts += mixes
        if parts.isEmpty { return String(localized: "Off") }
        let effects = model.chain(for: pair).filter { !$0.bypassed }.count
        var line = parts.joined(separator: " + ")
        if effects > 0 { line += " · " + String(localized: "\(effects) FX") }
        return line
    }

    private func short(_ source: ChannelSource) -> String {
        switch source {
        case .left: return "L"
        case .right: return "R"
        case .mono: return "L+R"
        case .off: return "–"
        default: return source.inputIndex.map { String(localized: "In \($0 + 1)") } ?? "?"
        }
    }

    /// The driver's own names of a pair's channels (without "5: "), e.g. "Line Out 5/6";
    /// `nil` when they are only the numbers.
    private func pairNames(_ first: Int) -> String? {
        func own(_ channel: Int) -> String? {
            guard channel < device.channelNames.count else { return nil }
            var name = device.channelNames[channel]
            let prefix = "\(channel + 1): "
            if name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
            name = name.trimmingCharacters(in: .whitespaces)
            return name.isEmpty || name == "\(channel + 1)" ? nil : name
        }
        let names = [own(first), first + 1 < channelCount ? own(first + 1) : nil].compactMap { $0 }
        return names.isEmpty ? nil : names.joined(separator: " / ")
    }

    private func name(_ channel: Int) -> String {
        channel < device.channelNames.count ? device.channelNames[channel] : String(localized: "Output \(channel + 1)")
    }
}

/// MasterChain scenes: the whole setup in one preset (outputs, volumes, chains, …).
struct ScenesMenu: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        let states = model.savedScenes()
        Menu {
            Button("Save scene…") { model.saveScene() }
                .disabled(model.selectedDevice == nil)
            if !states.isEmpty {
                Section("Load") {
                    ForEach(states, id: \.url) { state in
                        // A settings scene changes only the settings: marked so.
                        if model.isSettingsScene(state.url) {
                            Button(String(localized: "\(state.name) (settings only)")) { model.loadScene(state.url) }
                        } else {
                            Button(state.name) { model.loadScene(state.url) }
                        }
                    }
                }
                // Only some of a scene's parts (asked which).
                let setups = states.filter { !model.isSettingsScene($0.url) }
                if !setups.isEmpty {
                    Menu("Load parts") {
                        ForEach(setups, id: \.url) { state in
                            Button(String(localized: "\(state.name)…")) { model.loadSceneParts(state.url) }
                        }
                    }
                }
                Menu("Delete") {
                    ForEach(states, id: \.url) { state in
                        Button(state.name) { model.deleteScene(state.url) }
                    }
                }
            }
            Divider()
            Menu {
                Button {
                    model.setStartupScene(nil)
                } label: {
                    if model.startupScene == nil { Label("Last state", systemImage: "checkmark") } else { Text("Last state") }
                }
                if !states.isEmpty {
                    Divider()
                    ForEach(states, id: \.url) { state in
                        Button {
                            model.setStartupScene(state.url.lastPathComponent)
                        } label: {
                            if model.startupScene == state.url.lastPathComponent {
                                Label(state.name, systemImage: "checkmark")
                            } else {
                                Text(state.name)
                            }
                        }
                    }
                }
            } label: {
                if let name = model.startupScene.map({ URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }) {
                    Text("At launch: \(name)")
                } else {
                    Text("At launch: last state")
                }
            }
            .help("What this audio interface starts with: the last state, or a saved scene with everything (it takes precedence over the pairs' launch chains)")
            Divider()
            Toggle("Save and load window layout with scenes", isOn: $model.sceneIncludesWindows)
                .help("Open FX, EQ and rack windows with their positions, sizes and placements")
            Toggle("Save and load display settings with scenes", isOn: $model.sceneIncludesDisplay)
                .help("Glass windows, minimal title bars, reduce graphics load, compact rack, gain staging, menu view")
            Divider()
            Button("Show scenes folder") { model.revealScenesFolder() }
        } label: {
            if let name = model.currentScene {
                // ✱: changed since the scene was loaded or saved.
                Text("Scene: \(model.isCurrentSceneModified ? name + " ✱" : name)")
            } else {
                Text("Scene: –")
            }
        }
        .help("MasterChain scenes: the whole setup in one preset – load, save, choose one for launch")
    }
}

/// What the stereo mix captures: the system output (it follows System Settings → Sound), every
/// interface, or one device (e.g. BlackHole, so only the apps playing there go through
/// MasterChain). In the menu bar, the mixer and the settings.
struct StereoMixCapturePicker: View {
    @EnvironmentObject private var model: RouterModel
    let title: Text

    var body: some View {
        Picker(selection: $model.captureUID) {
            Text(model.systemOutputName.map { String(localized: "System output (\($0))") } ?? String(localized: "System output"))
                .tag("")
            Text("All interfaces (every app, wherever it plays)").tag(RouterModel.captureAllDevices)
            if !model.captureUID.isEmpty, !model.capturesAllDevices, model.captureDevice == nil {
                Text("– device not connected –").tag(model.captureUID)
            }
            Divider()
            ForEach(model.devices) { device in
                Text(device.name).tag(device.uid)
            }
        } label: {
            title
        }
        .help("What the stereo mix takes: the apps playing to the system output (follows System Settings → Sound), the apps on every interface, or those playing to one device – e.g. BlackHole, so only they go through MasterChain")
    }
}
