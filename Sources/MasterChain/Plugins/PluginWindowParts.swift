import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// What a plugin window shows: its placement and whether the gain staging strips are visible.
@MainActor
final class PluginWindowState: ObservableObject {
    @Published var placement: RackPlacement
    @Published var showGainStaging: Bool
    /// The plugin gets the window's size (for plugins with resizable interfaces); otherwise
    /// resizing the window zooms the plugin.
    @Published var reflow: Bool
    /// Whether the window offers the reflow switch (plugin windows; not the EQ).
    let offersReflow: Bool
    init(placement: RackPlacement, showGainStaging: Bool, reflow: Bool = false, offersReflow: Bool = false) {
        self.placement = placement
        self.showGainStaging = showGainStaging
        self.reflow = reflow
        self.offersReflow = offersReflow
    }
}

/// Buttons in a plugin window's title bar: gain staging strips, and the placement
/// (window / always on top / on desktop).
struct PluginWindowAccessory: View {
    @ObservedObject var state: PluginWindowState
    /// The plugin's slot: its own "minimal title bar" switch (needs the model in the environment).
    var slotID: UUID?
    let onHide: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if state.offersReflow {
                Toggle(isOn: $state.reflow) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Plugin follows the window size (for plugins with resizable interfaces). Off: resizing the window zooms the plugin, and the other views keep its own size.")
            }
            Toggle(isOn: $state.showGainStaging) {
                Image(systemName: "dial.medium")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show gain staging: input/output gain, meters and Match, left and right of the plugin")
            if let slotID {
                PluginMinimalTitleBarToggle(slotID: slotID)
                PluginReloadButton(slotID: slotID)
                PluginRevealButton(slotID: slotID)
                PluginScaleToggle(slotID: slotID)
            }
            PlacementPicker(selection: $state.placement)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// An Audio Unit's interface scaled (default) or at its own size – for plugins that draw
/// wrongly when scaled.
struct PluginScaleToggle: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        #if AUDIO_UNITS
            if case .audioUnit = model.locateSlot(slotID)?.slot.kind {
                Menu {
                    Picker("Interface scaling", selection: Binding(get: { model.audioUnitScaling(slotID) },
                                                                   set: { model.setAudioUnitScaling($0, for: slotID) }))
                    {
                        ForEach(AUScaling.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    if model.effectState.remoteAudioUnits.contains(slotID) {
                        Divider()
                        Text("Runs in a process of its own – shown at its own size (scaled, its buttons would miss).")
                    }
                    Divider()
                    Button("Copy diagnostics") {
                        // Every place the plugin's view is in (one shows it, the others are empty).
                        let roots = AUWindowContentView.all.allObjects.filter { $0.window != nil }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(roots.map { PluginDiagnostics.report(for: $0) }.joined(separator: "\n\n"), forType: .string)
                    }
                    .help("Copies what happened with the plugin's interface (for finding out why it doesn't take clicks)")
                } label: {
                    Image(systemName: model.effectState.remoteAudioUnits.contains(slotID) ? "exclamationmark.magnifyingglass" : "arrow.up.left.and.down.right.magnifyingglass")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("How the plugin's interface is scaled (for plugins that draw wrongly when scaled)")
            }
        #endif
    }
}

/// Loads the plugin anew (its state kept) – when its interface is drawn wrongly.
struct PluginReloadButton: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        if model.canReloadPlugin(slotID) {
            Button { model.reloadPlugin(slotID) } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .help("Reload the plugin (its settings stay) – after editing its file, or when its interface is drawn wrongly")
            .accessibilityLabel(Text("Reload the plugin"))
        }
    }
}

/// Shows the plugin's file in Finder (an EQ: its presets folder) – in every plugin's window and
/// in the effects window.
struct PluginRevealButton: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        Button { model.revealPlugin(slotID) } label: {
            Image(systemName: "folder")
        }
        .controlSize(.small)
        .help(Text(model.revealPluginHelp(slotID)))
        .accessibilityLabel(Text(model.revealPluginHelp(slotID)))
    }
}

/// "Both": the controls below the interface, folded away with their heading (the interface
/// then takes their room) – the same for every plugin in the effects window.
struct CollapsibleControls<Content: View>: View {
    @AppStorage(Keys.effectsControlsCollapsed) private var collapsed = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { collapsed.toggle() }
            } label: {
                Label("Controls", systemImage: collapsed ? "chevron.right" : "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? Text("Show the controls") : Text("Fold the controls away – more room for the interface"))
            if !collapsed {
                content
            }
        }
    }
}

/// A plugin's interface, its controls, or both (the interface above, the controls below) – the
/// same choice for every plugin in the effects window.
struct PluginDetailModePicker: View {
    @Binding var mode: RackInterfaceMode

    var body: some View {
        Picker("", selection: $mode) {
            Text("Interface").tag(RackInterfaceMode.interface)
            Text("Controls").tag(RackInterfaceMode.controls)
            Text("Both").tag(RackInterfaceMode.both)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("The plugin's own interface, its controls, or both (the interface above, the controls below)")
    }
}

/// "Minimal title bar" for one plugin's window (instead of the setting for all).
struct PluginMinimalTitleBarToggle: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        Toggle(isOn: Binding(get: { model.pluginMinimalTitleBar(slotID) },
                             set: { model.setPluginMinimalTitleBar($0, for: slotID) }))
        {
            Image(systemName: "menubar.rectangle")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .help("Minimal title bar for this plugin's window (the window reaches under it; ⌘-drag moves the window)")
    }
}

/// ⌘-drag anywhere in a window moves it – for windows whose content reaches under a minimal
/// title bar, where a plain drag would go to the plugin.
@MainActor
enum CommandDragMovesWindow {
    private static var monitor: Any?
    private static let windows = NSHashTable<NSWindow>.weakObjects()

    static func install(on window: NSWindow) {
        windows.add(window)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.modifierFlags.contains(.command), let window = event.window,
                  MainActor.assumeIsolated({ windows.contains(window) }) else { return event }
            window.performDrag(with: event)
            return nil
        }
    }
}

/// Where a rack or plugin window sits.
enum RackPlacement: String, CaseIterable, Identifiable {
    /// A regular window.
    case normal
    /// Stays above other windows, on all Spaces.
    case floating
    /// Sits on the desktop behind all windows, on all Spaces, like a desktop widget.
    case desktop

    var id: String {
        rawValue
    }

    var label: LocalizedStringKey {
        switch self {
        case .normal: "Window"
        case .floating: "Always on top"
        case .desktop: "On desktop"
        }
    }

    var symbol: String {
        switch self {
        case .normal: "macwindow"
        case .floating: "pin"
        case .desktop: "menubar.dock.rectangle"
        }
    }

    func apply(to window: NSWindow) {
        switch self {
        case .normal:
            window.level = .normal
            window.collectionBehavior = []
        case .floating:
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        case .desktop:
            // Just above the desktop icons, below all regular windows.
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
    }
}

enum ScrollBar {
    /// Room kept free for a scroll bar (none with overlay scroll bars). Content that fits its
    /// width to the space always leaves it, so a scroll bar appearing doesn't narrow the
    /// content: otherwise width-fitted graphics would shrink, the scroll bar vanish, the
    /// graphics grow again, … – a layout loop that made the views lag.
    static var reserve: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
}

/// What every plugin window has, whatever the plugin's format (EQ, JSFX, Audio Unit, CLAP): the
/// buttons on the right of the title bar (gain staging, placement, minimal title bar), the
/// pair's badge on the left, the tint in the pair's color, the placement, ⌘-drag to move. One
/// place for all of them, so the windows stay alike.
@MainActor
final class PluginWindowChrome {
    let accessory = NSTitlebarAccessoryViewController()
    private var observers: [AnyCancellable] = []

    init(window: NSWindow, state: PluginWindowState, slotID: UUID, model: RouterModel,
         tint style: PairWindowTint.Style = .strong, showPlacementControls: Bool = true,
         onHidePlacementControls: @escaping () -> Void = {},
         onPlacementChange: @escaping (RackPlacement) -> Void, onChange: @escaping () -> Void)
    {
        window.isReleasedWhenClosed = false
        // ⌘-drag moves the window (its content may reach under a minimal title bar).
        CommandDragMovesWindow.install(on: window)

        let bar = NSHostingView(rootView: PluginWindowAccessory(state: state, slotID: slotID, onHide: onHidePlacementControls).environment(model))
        bar.frame.size = bar.fittingSize
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        accessory.isHidden = !showPlacementControls
        window.addTitlebarAccessoryViewController(accessory)

        // Which outputs the plugin is on, in their color (follows moves between pairs).
        let badge = NSHostingView(rootView: PluginPairBadge(slotID: slotID).environment(model))
        badge.frame.size = NSSize(width: 92, height: 28)
        let badgeAccessory = NSTitlebarAccessoryViewController()
        badgeAccessory.view = badge
        badgeAccessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(badgeAccessory)
        // Once the window is laid out: measured again and put into the bar anew (AppKit
        // sometimes leaves accessories added before the window was shown out of sight).
        onMainSoon { [weak window, accessory] in
            guard let window else { return }
            bar.frame.size = bar.fittingSize
            let accessories = window.titlebarAccessoryViewControllers
            for index in accessories.indices.reversed() {
                window.removeTitlebarAccessoryViewController(at: index)
            }
            for item in accessories {
                window.addTitlebarAccessoryViewController(item)
            }
            _ = accessory
        }

        state.placement.apply(to: window)
        observers.append(state.$placement.dropFirst().removeDuplicates().sink { [weak window] placement in
            MainActor.assumeIsolated {
                guard let window else { return }
                placement.apply(to: window)
                onPlacementChange(placement)
                onChange()
            }
        })

        // Tinted in the color of the plugin's outputs (follows color changes and moves).
        let tint = { [weak window, weak model] in
            guard let window, let model else { return }
            PairWindowTint.apply(model.locateSlot(slotID).flatMap { model.pairColor($0.pair) }, to: window, style: style,
                                 minimal: model.pluginMinimalTitleBar(slotID))
        }
        observers.append(ModelObservation.applying { [weak model] in
            // (The glass and title bar settings are read from the defaults: followed here.)
            _ = (model?.viewState.glassWindows, model?.minimalTitleBars)
            tint()
        })
    }

    func setPlacementControlsVisible(_ visible: Bool) {
        accessory.isHidden = !visible
    }
}

extension NSWindow {
    /// Plugin windows resize like this whatever their format: for the plugin's own size, the
    /// top-left corner stays (they grow down and right); for the gain staging strips
    /// (`keepingCenter`), the middle stays, so the plugin doesn't move on screen.
    func setPluginContentSize(_ size: NSSize, keepingCenter: Bool = false) {
        let current = contentRect(forFrameRect: frame).size
        guard abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 else { return }
        let old = frame
        setContentSize(size)
        var new = frame
        new.origin.y = old.maxY - new.height
        new.origin.x = keepingCenter ? old.midX - new.width / 2 : old.minX
        setFrame(new, display: true)
    }
}

/// "Show interface here": brings an Audio Unit's (or CLAP effect's) interface to this place,
/// wherever it is now – shown whenever this place doesn't show it (a plugin has one interface).
struct InterfaceHereButton: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    let place: String
    var compact = false

    var body: some View {
        if canComeHere {
            Button {
                bringHere()
            } label: {
                Label("Show interface here", systemImage: "rectangle.and.hand.point.up.left")
                    .font(compact ? .caption2 : .caption)
            }
            .buttonStyle(.borderless)
            .help("Show the plugin's interface here (it leaves the place that shows it now)")
        }
    }

    /// The plugin has an interface, and this place doesn't show it.
    private var canComeHere: Bool {
        switch slot.kind {
        case .audioUnit:
            #if AUDIO_UNITS
                model.audioUnit(slot.id) != nil && !model.viewState.reduceGraphics && model.audioUnitInterfaceOwner(slot.id) != place
            #else
                false
            #endif
        case .clap:
            #if CLAP
                model.clapNode(slot.id)?.hasGUI == true && !model.viewState.reduceGraphics && model.clapGUIOwners[slot.id] != place
            #else
                false
            #endif
        default:
            false
        }
    }

    private func bringHere() {
        #if AUDIO_UNITS
            if case .audioUnit = slot.kind {
                model.claimAudioUnitInterface(slot.id, place: place)
            }
        #endif
        #if CLAP
            if case .clap = slot.kind {
                model.claimCLAPInterface(slot.id, place: place)
            }
        #endif
    }
}

/// Where a window sits (normal, always on top, on the desktop), as symbols in its title bar.
struct PlacementPicker: View {
    @Binding var selection: RackPlacement

    var body: some View {
        Picker("Placement", selection: $selection) {
            ForEach(RackPlacement.allCases) { placement in
                Image(systemName: placement.symbol)
                    .help(Text(placement.label))
                    .tag(placement)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }
}
