import Combine
import AppKit
import MasterChainCore
import SwiftUI

/// A rack window: all chains side by side, the chain of one pair, or the chain of one mixer
/// source (its strip).
@MainActor
final class RackWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void
    private var placement: RackPlacement = .normal
    private var glassObserver: AnyCancellable?
    private weak var model: RouterModel?
    /// The pair whose chain it shows (nil: all chains, or a mixer source's).
    private let pair: Int?
    /// The mixer source's chain it shows, by its key (its index changes with the mixes).
    private let sourceChain: String?
    private var rackKey: String {
        sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
    }
    /// While the window is resized by hand: its content size and the plugins' zooms when the
    /// resize began (the zooms scale with the window).
    private var resizeStart: (size: NSSize, zooms: [UUID: Double], fitScale: Double)?
    /// A height or width the content asked for during a resize by hand (applied after it).
    private var pendingHeight: CGFloat?
    private var pendingWidth: CGFloat?
    /// The height the content needs, as last reported.
    private var contentHeight: CGFloat = 0

    /// `pair == nil` and `sourceChain == nil`: all pairs side by side.
    init(model: RouterModel, pair: Int?, sourceChain: String? = nil, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.model = model
        self.pair = pair
        self.sourceChain = sourceChain
        var fit: ((CGFloat) -> Void)?
        var fitWidth: ((CGFloat) -> Void)?
        let hosting = NSHostingController(rootView: RackView(pair: pair, sourceChain: sourceChain, onContentHeight: { fit?($0) },
                                                             onNeededWidth: { fitWidth?($0) }).environmentObject(model))
        hosting.sizingOptions = [.minSize]
        window = NSWindow(contentViewController: hosting)
        super.init()
        updateTitle()
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        let columns = pair == nil && sourceChain == nil ? max(1, min(model.pairCount, 3)) : 1
        window.setContentSize(NSSize(width: CGFloat(columns) * 372 + 24, height: 640))
        window.center()
        // Remember size and position between launches, per rack.
        window.setFrameAutosaveName("MasterChainRack-" + rackKey)

        // Controls in the title bar, like the FX windows: all controls / compact, gain staging,
        // effects window, placement.
        let bar = NSHostingView(rootView: RackTitleBarAccessory(pair: pair, sourceChain: sourceChain).environmentObject(model))
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)

        // Glass background and minimal title bar on request (racks have no pair tint of their
        // own; their columns do).
        // Applied after the setting is stored, hence async.
        glassObserver = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    PairWindowTint.apply(nil, to: self.window, style: .titleBarOnly)
                    // A source's name, or the mixes its own chain is in, may have changed.
                    if self.sourceChain != nil { self.updateTitle() }
                }
            }
        }
        PairWindowTint.apply(nil, to: window, style: .titleBarOnly)
        fit = { [weak self] height in self?.fitHeight(to: height) }
        fitWidth = { [weak self] width in self?.fitWidth(to: width) }
    }

    /// When the width the widest plugins need changes, the window takes that width (at least
    /// its minimum, at most the screen); otherwise the width is yours. Keeps the left edge.
    private func fitWidth(to contentWidth: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, contentWidth > 0 else { return }
                // Not while the window is resized by hand (that size wins; it scales the plugins).
                if self.window.inLiveResize {
                    self.pendingWidth = contentWidth
                    return
                }
                var frame = self.window.frame
                let wanted = self.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: max(contentWidth, 300),
                                                                          height: frame.height)).width
                let width = min(wanted, self.window.screen?.visibleFrame.width ?? wanted)
                guard abs(width - frame.width) >= 1 else { return }
                frame.size.width = width
                self.window.setFrame(frame, display: true)
            }
        }
    }

    /// The window gets smaller when its content needs less height (e.g. when a plugin's size in
    /// the rack changes), keeping its top edge; it never grows by itself (higher content
    /// scrolls). Deferred: never resize during layout.
    private func fitHeight(to contentHeight: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, contentHeight > 0 else { return }
                self.contentHeight = contentHeight
                if self.window.inLiveResize {
                    self.pendingHeight = contentHeight
                    return
                }
                var frame = self.window.frame
                let wanted = self.window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: frame.width,
                                                                          height: max(contentHeight, 200))).height
                // Only smaller, never larger: content higher than the window scrolls (sometimes
                // wanted); a larger window is up to you.
                let height = min(wanted, frame.height)
                guard abs(height - frame.height) >= 1 else { return }
                frame.origin.y += frame.height - height
                frame.size.height = height
                self.window.setFrame(frame, display: true)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func updateTitle() {
        guard let model else { return }
        let title: String
        if let sourceChain {
            title = model.chainIndex(ofSourceChain: sourceChain).map { String(localized: "Rack – \(model.pairLabel($0))") }
                ?? String(localized: "Rack")
        } else if let pair {
            title = String(localized: "Rack – \(model.pairLabel(pair))")
        } else {
            title = String(localized: "MasterChain Rack")
        }
        if window.title != title { window.title = title }
    }

    // MARK: Resizing by hand scales the plugins

    /// The effects in this rack.
    private var slotIDs: [UUID] {
        guard let model else { return [] }
        let pairs: [Int]
        if let sourceChain {
            pairs = model.chainIndex(ofSourceChain: sourceChain).map { [$0] } ?? []
        } else {
            pairs = pair.map { [$0] } ?? model.chainPairs
        }
        return pairs.flatMap { model.chain(for: $0).map(\.id) }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard let model else { return }
        // Plugins at a fixed zoom (those that fill the rack follow its width anyway; those that
        // fit it, up to their highest size, which scales too).
        let zooms = Dictionary(uniqueKeysWithValues: slotIDs.compactMap { id -> (UUID, Double)? in
            // (A fixed zoom is above 0; fill and fit are 0 and -1.)
            guard let zoom = model.rackZoom[id], zoom > 0 else { return nil }
            return (id, zoom)
        })
        resizeStart = (window.contentLayoutRect.size, zooms, model.rackFitScale(rackKey))
        pendingHeight = nil
        pendingWidth = nil
    }

    func windowDidResize(_ notification: Notification) {
        guard window.inLiveResize, let start = resizeStart, start.size.width > 0 else { return }
        // Everything follows the window's width; the height then follows the content.
        let factor = window.contentLayoutRect.width / start.size.width
        model?.scaleRackZooms(start.zooms, by: Double(factor))
        // Plugins that fit the rack: their highest size too.
        model?.setRackFitScale(start.fitScale * Double(factor), for: rackKey)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        resizeStart = nil
        // The height follows what the scaled content needs, only smaller: if the panels don't
        // need the height (more content scrolls).
        if let height = pendingHeight ?? (contentHeight > 0 ? contentHeight : nil) { fitHeight(to: height) }
        if let width = pendingWidth, width > window.contentLayoutRect.width + 1 { fitWidth(to: width) }
        pendingHeight = nil
        pendingWidth = nil
    }

    func show(placement: RackPlacement, activate: Bool) {
        apply(placement)
        if activate {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
    }

    func apply(_ placement: RackPlacement) {
        self.placement = placement
        placement.apply(to: window)
    }

    /// Position, size and placement, to save with a chain.
    var rackState: ChainPreset.RackWindowState {
        let frame = window.frame
        return ChainPreset.RackWindowState(x: frame.origin.x, y: frame.origin.y,
                                           width: frame.width, height: frame.height,
                                           placement: placement.rawValue)
    }

    /// Moves the window to a saved frame; centered at the saved size if that is off all screens.
    func restoreFrame(_ frame: NSRect) {
        let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame.insetBy(dx: 40, dy: 40)) }
        if visible {
            window.setFrame(frame, display: true)
        } else {
            window.setContentSize(window.contentRect(forFrameRect: frame).size)
            window.center()
        }
    }

    func close() {
        window.close()
    }
}

/// Rack window title bar: all controls / compact (dial, like the FX windows' gain staging
/// button), gain staging, effects window, and placement.
private struct RackTitleBarAccessory: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int?
    /// A mixer source's rack: its chain's key.
    var sourceChain: String?

    private var rackKey: String {
        sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
    }

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { !model.rackCompact }, set: { model.rackCompact = !$0 })) {
                Image(systemName: "dial.medium")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show all controls (off: compact – only the plugins' graphics and the EQ curves)")
            Toggle(isOn: $model.showGainStaging) {
                Image(systemName: "gauge.with.needle")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show input/output gain and level meters beside each effect (also in the compact rack)")
            Button {
                model.showEffectsEditor(pair: sourceChain.map { model.chainIndex(ofSourceChain: $0) } ?? pair)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Effects window")
            Picker("Placement", selection: Binding(
                get: { model.rackPlacement(key: rackKey) },
                set: { model.setRackPlacement($0, key: rackKey) }
            )) {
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
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

struct RackView: View {
    @EnvironmentObject private var model: RouterModel
    /// Highest size of plugins that fit the rack, at the rack's scale (100 %).
    static let fitHeight: CGFloat = 280
    /// `nil`: all pairs side by side.
    let pair: Int?
    /// A mixer source's rack: its chain's key (shown wherever the source's chain is now).
    var sourceChain: String?
    /// Height the content needs (so the window can follow it).
    var onContentHeight: ((CGFloat) -> Void)?
    /// Width the widest plugins need, when it changes (so the window can follow it).
    var onNeededWidth: ((CGFloat) -> Void)?
    /// The plugins as wide as the rack, however high that makes them (the overview's columns);
    /// else up to the rack's fit height.
    var fillsWidth = false
    /// Its name as a place for plugin interfaces (nil: "rack-" and its key).
    var place: String?

    /// The chain shown alone: the pair's, or the mixer source's (nil: all chains, or a source
    /// in no mix any more).
    private var shownPair: Int? {
        sourceChain.map { model.chainIndex(ofSourceChain: $0) } ?? pair
    }

    private var rackKey: String {
        sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
    }

    /// Window content width the plugins at a fixed zoom need (0: any width).
    private var neededWidth: CGFloat {
        if sourceChain != nil, shownPair == nil { return 0 }
        if let pair = shownPair {
            let column = model.rackNeededWidth(pair: pair)
            return column > 0 ? column + 24 + Self.scrollerReserve : 0
        }
        let columns = model.chainPairs.map { max(Self.columnWidth, model.rackNeededWidth(pair: $0) + Self.scrollerReserve) }
        guard model.chainPairs.contains(where: { model.rackNeededWidth(pair: $0) > 0 }) else { return 0 }
        return columns.reduce(0, +) + 12 * CGFloat(max(columns.count - 1, 0)) + 24
    }

    /// Width of one chain column.
    static let columnWidth: CGFloat = 360

    /// See `ScrollBar.reserve`.
    static var scrollerReserve: CGFloat { ScrollBar.reserve }

    var body: some View {
        VStack(spacing: 0) {
            if sourceChain != nil, shownPair == nil {
                Text("This source is in no mix any more.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sourceChain == nil, model.pairCount == 0 || (pair ?? 0) >= model.pairCount {
                Text("Select an output device first.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let pair = shownPair {
                GeometryReader { geo in
                    ScrollView {
                        // The panel fills the window's height (its content as high as it needs).
                        RackPairView(pair: pair, inAllChainsRack: false, fillHeight: geo.size.height - 24)
                            .padding(12)
                            // In the overview, as wide as its column (plugins at a fixed zoom are
                            // cut there instead of reaching into the next column).
                            .frame(width: fillsWidth ? max(geo.size.width - Self.scrollerReserve, 100)
                                       : max(geo.size.width - Self.scrollerReserve, model.rackNeededWidth(pair: pair) + 24, 100))
                    }
                }
                .onPreferenceChange(RackContentHeightKey.self) { onContentHeight?($0 + 24) }
            } else {
                // All chains side by side, each column scrolling on its own. Columns share the
                // window's width (at least `columnWidth` each), so "fill rack width" grows with it.
                GeometryReader { geo in
                    let count = CGFloat(max(model.chainPairs.count, 1))
                    let available = geo.size.width - 24 - 12 * (count - 1)
                    let width = max(Self.columnWidth, available / count)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(model.chainPairs, id: \.self) { pair in
                                ScrollView {
                                    // Each panel fills the column's height.
                                    RackPairView(pair: pair, inAllChainsRack: true,
                                                 fillHeight: geo.size.height - Self.scrollerReserve - 24)
                                        .frame(width: max(width - Self.scrollerReserve, model.rackNeededWidth(pair: pair)))
                                }
                                .frame(width: max(width, model.rackNeededWidth(pair: pair) + Self.scrollerReserve))
                            }
                        }
                        .padding(12)
                        .frame(height: max(geo.size.height - Self.scrollerReserve, 100), alignment: .top)
                    }
                }
                .onPreferenceChange(RackContentHeightKey.self) { onContentHeight?($0 + 24 + Self.scrollerReserve) }
            }
        }
        // In the overview as narrow as its column (the plugins get smaller with it).
        .frame(minWidth: fillsWidth ? 0 : 300, minHeight: fillsWidth ? 0 : 200)
        .environment(\.rackFitHeight, fillsWidth ? 4000 : Self.fitHeight * model.rackFitScale(rackKey))
        .environment(\.rackPlace, place ?? "rack-" + rackKey)
        .environment(\.rackCapsWidth, fillsWidth)
        .onChange(of: neededWidth) { onNeededWidth?(neededWidth) }
        // With minimal title bars, the rack reaches under the title bar.
        .ignoresSafeArea(.container, edges: model.minimalTitleBars ? .top : [])
    }
}

/// A rack's own choice whether its effects show the gain staging strips (nil: the global
/// "show gain staging").
private struct RackShowsGainStagingKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

/// A rack's own choice whether it is compact (nil: the global "compact rack").
private struct RackShowsCompactKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

/// Plugins at a fixed zoom are at most as wide as the panel (the overview's racks); else they
/// keep their size and the rack gets wider.
private struct RackCapsWidthKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var rackShowsGainStaging: Bool? {
        get { self[RackShowsGainStagingKey.self] }
        set { self[RackShowsGainStagingKey.self] = newValue }
    }

    var rackShowsCompact: Bool? {
        get { self[RackShowsCompactKey.self] }
        set { self[RackShowsCompactKey.self] = newValue }
    }

    var rackCapsWidth: Bool {
        get { self[RackCapsWidthKey.self] }
        set { self[RackCapsWidthKey.self] = newValue }
    }

    var rackPlace: String {
        get { self[RackPlaceKey.self] }
        set { self[RackPlaceKey.self] = newValue }
    }
}

/// Which rack shows a plugin's interface (Audio Units, CLAP: one place at a time).
private struct RackPlaceKey: EnvironmentKey {
    static let defaultValue = "rack"
}

private struct RackFitHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = RackView.fitHeight
}

extension EnvironmentValues {
    /// Highest size of the plugins that fit the rack (grows and shrinks with the rack window).
    var rackFitHeight: CGFloat {
        get { self[RackFitHeightKey.self] }
        set { self[RackFitHeightKey.self] = newValue }
    }
}

/// One output pair in the rack: its volume and its chain, top to bottom.
private struct RackPairView: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    /// In the rack with all chains: offer to open this chain in a rack of its own.
    let inAllChainsRack: Bool
    /// A rack of its own choice (the overview's columns); else the global setting.
    @Environment(\.rackShowsCompact) private var ownCompact
    private var compact: Bool { ownCompact ?? model.rackCompact }
    /// The panel (its colored frame) is at least this high: the rack window's height, so it
    /// grows and shrinks with the window.
    var fillHeight: CGFloat = 0

    /// Whether an effect appears in the compact rack: Audio Units only with their live interface
    /// (not while loading, after an error or with "Reduce graphics load").
    private func showsInCompactRack(_ slot: EffectSlot) -> Bool {
        guard case .audioUnit = slot.kind else { return true }
        #if AUDIO_UNITS
        return model.audioUnit(slot.id) != nil && !model.reduceGraphics
        #else
        return false
        #endif
    }

    /// A mixer source's or a mix's chain (not a pair's): no volume.
    private var isSourceChain: Bool { pair >= RouterModel.sourceChainBase }

    /// The pair's or the mix's color (mix sources have none of their own).
    private var color: Color? { model.sourceIndex(ofChain: pair) != nil ? nil : model.pairColor(pair) }

    var body: some View {
        let chain = model.chain(for: pair)
        let volume = model.volume(for: pair)
        VStack(alignment: .leading, spacing: 8) {
            // The compact rack shows only the effects; the chain's color frame marks the pair.
            if !compact {
                HStack {
                    ChainBypassToggle(pair: pair)
                    if model.sourceIndex(ofChain: pair) == nil { PairColorDot(pair: pair) }
                    Text(model.pairLabel(pair)).font(.headline).monospacedDigit()
                    Spacer()
                    ChainsMenu(pair: pair, compact: true)
                        .menuStyle(.borderlessButton)
                    if inAllChainsRack {
                        Button { model.showRack(pair: pair) } label: {
                            Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                        }
                        .buttonStyle(.borderless)
                        .help("Open this chain in a rack window of its own")
                    }
                }
                HStack {
                    AutoGainToggle(pair: pair)
                        .controlSize(.small)
                    Spacer()
                    if !isSourceChain {
                        Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .foregroundStyle(volume.muted ? Color.red : Color.secondary)
                        Text("\(Int((volume.level * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if chain.isEmpty {
                Text("No effects")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if compact && chain.allSatisfy(\.bypassed) {
                Text("All effects bypassed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // The compact rack leaves bypassed effects out completely.
            // The compact rack leaves out bypassed effects and Audio Units without a live interface.
            ForEach(chain.filter { !(compact && ($0.bypassed || !showsInCompactRack($0))) }) { slot in
                RackSlotView(pair: pair, slot: slot)
            }
        }
        .padding(10)
        // The height its content needs (the window follows it), before it fills the window.
        .background(GeometryReader { g in
            Color.clear.preference(key: RackContentHeightKey.self, value: g.size.height)
        })
        .frame(maxWidth: .infinity, minHeight: max(fillHeight, 0), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        .background {
            if let color {
                RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.05))
            }
        }
        .overlay {
            if let color {
                RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.8), lineWidth: 1.5)
            }
        }
        .opacity(model.isChainBypassed(pair) ? 0.6 : 1)
    }
}

/// One effect in the rack: name, bypass, and its graphics (EQ curve or plugin UI).
private struct RackSlotView: View {
    @EnvironmentObject private var model: RouterModel
    /// Highest size of plugins that fit the rack (it grows with the rack window).
    @Environment(\.rackFitHeight) private var fitHeight
    /// A rack of its own choice (the overview's columns); else the global setting.
    @Environment(\.rackShowsGainStaging) private var ownGainStaging
    @Environment(\.rackShowsCompact) private var ownCompact
    /// This rack as a place for plugin interfaces (each rack its own: one shows an interface,
    /// another one offers to bring it).
    @Environment(\.rackPlace) private var rackPlace
    let pair: Int
    let slot: EffectSlot
    @State private var showControls = false
    /// Zoom while the resize handle is being dragged (saved when the drag ends).
    @State private var dragZoom: Double?
    @State private var dragStartWidth: CGFloat?
    /// Width the plugin's graphics currently take in the rack. A plain reference (not
    /// published), so measuring it doesn't re-render the slot.
    @State private var panelWidth = MeasuredSize()
    @State private var dragStartHeight: CGFloat?

    var body: some View {
        if ownCompact ?? model.rackCompact {
            // Its interface elsewhere: a small line to bring it into this rack.
            InterfaceHereButton(slot: slot, place: rackPlace, compact: true)
            // Compact too: the gain staging beside the graphics when it is on.
            if showsGainStaging, !slot.bypassed {
                withGainStaging(compactBody)
            } else {
                compactBody
            }
        } else {
            fullBody
        }
    }

    /// The rack's own choice (overview columns), else the global setting.
    private var showsGainStaging: Bool { ownGainStaging ?? model.showGainStaging }

    /// In left, Out right of the effect, as in the plugin windows.
    private func withGainStaging(_ effect: some View) -> some View {
        HStack(alignment: .top, spacing: 4) {
            GainStagingSideStrip(slotID: slot.id, side: .input)
            // Its parts (interface, controls) one below the other, between the strips.
            VStack(alignment: .leading, spacing: 6) {
                effect
            }
            .frame(maxWidth: .infinity)
            GainStagingSideStrip(slotID: slot.id, side: .output)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Compact rack: only the graphics (plugin UI or EQ curve), the name as a tooltip;
    /// effects without graphics as one line. Double-click opens the effect's own window.
    @ViewBuilder
    private var compactBody: some View {
        Group {
            switch slot.kind {
            case .eq(let profileID):
                if let profile = model.eqProfile(profileID) {
                    eqCurve(profile)
                        .onTapGesture(count: 2) { model.openJSFXGraphics(slot.id) }
                }
            case .jsfx:
                #if JSFX_GRAPHICS
                if model.jsfxInfo(slot.id)?.hasGraphics == true, let renderer = model.graphicsRenderer(slot.id) {
                    JSFXGraphicsPanel(renderer: renderer, maxHeight: fitHeight, zoom: dragZoom ?? model.rackPluginZoom(slot.id),
                                      onDisplayedWidth: { [panelWidth] in panelWidth.value = $0 }) {
                        resizeHandle(renderer)
                    }
                } else {
                    jsfxLine
                }
                #else
                jsfxLine
                #endif
            case .audioUnit:
                #if AUDIO_UNITS
                // With "Reduce graphics load", the rack shows Audio Units as a line (no live interface).
                if let unit = model.audioUnit(slot.id), !model.reduceGraphics, interfaceMode == .controls {
                    // Its controls (chosen in the zoom menu, or its interface is elsewhere).
                    AUParameterList(unit: unit)
                } else if let unit = model.audioUnit(slot.id), !model.reduceGraphics {
                    // The Audio Unit's own interface, scaled to the rack's width (its controls below).
                    VStack(alignment: .leading, spacing: 6) {
                        AUInterfacePanel(unit: unit, slotID: slot.id, place: rackPlace, maxHeight: fitHeight,
                                         zoom: dragZoom ?? model.rackPluginZoom(slot.id),
                                         corner: AnyView(resizeHandle(canvasWidth: model.auInterfaceSizes[slot.id]?.width ?? 400)),
                                         hidesWhenUnavailable: true)
                            .id(ObjectIdentifier(unit))
                        if interfaceMode == .both {
                            AUParameterList(unit: unit)
                        }
                    }
                } else {
                // One line; double-click opens the Audio Unit's window.
                HStack(spacing: 6) {
                    Image(systemName: model.auErrors[slot.id] == nil ? "waveform" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.auErrors[slot.id] == nil ? Color.secondary : Color.orange)
                    Text(model.slotName(slot))
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.openEffect(slot.id, in: pair) }
                }
                #else
                jsfxLine // just the name (Audio Units are part of the Full version)
                #endif
            case .clap:
                #if CLAP
                // Its interface (not with "Reduce graphics load"); else one line.
                if let node = model.clapNode(slot.id), node.hasGUI, !model.reduceGraphics, interfaceMode == .controls {
                    CLAPParameterList(slotID: slot.id, node: node, compact: true)
                } else if let node = model.clapNode(slot.id), node.hasGUI, !model.reduceGraphics {
                    VStack(alignment: .leading, spacing: 6) {
                        CLAPInterfacePanel(slotID: slot.id, node: node, place: rackPlace, maxHeight: fitHeight)
                            .id(ObjectIdentifier(node))
                        if interfaceMode == .both {
                            CLAPParameterList(slotID: slot.id, node: node, compact: true)
                        }
                    }
                } else {
                    jsfxLine
                }
                #else
                jsfxLine
                #endif
            }
        }
        .opacity(slot.bypassed ? 0.45 : 1)
        .help(slot.bypassed ? Text("Bypassed") : Text(model.slotName(slot)))
        .contextMenu {
            Button("Open") { model.openJSFXGraphics(slot.id) }
                .disabled(!model.canOpenWindow(slot.id))
            reloadButton
            EffectTransferMenus(slotID: slot.id, from: pair)
        }
    }

    /// Loads the plugin anew (its settings stay) – for an interface drawn wrongly; then a divider.
    @ViewBuilder
    private var reloadButton: some View {
        if model.canReloadPlugin(slot.id) {
            Button("Reload plugin") { model.reloadPlugin(slot.id) }
            Divider()
        }
    }

    /// A JSFX plugin without graphics in the compact rack: one line; double-click to edit.
    private var jsfxLine: some View {
        HStack(spacing: 6) {
            Image(systemName: model.jsfxErrors[slot.id] == nil ? "puzzlepiece.extension" : "exclamationmark.triangle.fill")
                .foregroundStyle(model.jsfxErrors[slot.id] == nil ? Color.secondary : Color.orange)
            Text(model.slotName(slot))
                .font(.caption)
                .lineLimit(1)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.showEffectsEditor(pair: pair, slot: slot.id) }
    }

    private var fullBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                EffectPowerButton(pair: pair, slot: slot)
                Text(model.slotName(slot))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(slot.bypassed ? .secondary : .primary)
                Spacer()
                // Its interface elsewhere: bring it into this rack.
                InterfaceHereButton(slot: slot, place: rackPlace)
                #if JSFX
                if case .jsfx = slot.kind, model.jsfxInfo(slot.id) != nil {
                    JSFXPresetsMenu(slotID: slot.id, pair: pair, compact: true)
                        .menuStyle(.borderlessButton)
                }
                #endif
                if case .eq(let profileID) = slot.kind, model.eqProfile(profileID) != nil {
                    EQPresetsMenu(profileID: profileID, compact: true)
                        .menuStyle(.borderlessButton)
                }
                #if AUDIO_UNITS
                if case .audioUnit = slot.kind, model.audioUnit(slot.id) != nil {
                    AUPresetsMenu(slotID: slot.id, compact: true)
                        .menuStyle(.borderlessButton)
                }
                #endif
                if case .jsfx = slot.kind, model.jsfxInfo(slot.id)?.hasGraphics == true {
                    zoomMenu
                }
                #if AUDIO_UNITS
                if case .audioUnit = slot.kind, model.audioUnit(slot.id) != nil {
                    zoomMenu
                }
                #endif
                if case .eq = slot.kind {
                    eqZoomMenu
                }
                #if CLAP
                if case .clap = slot.kind, hasInterface {
                    // Its interface takes the plugin's own size: only what to show here.
                    Menu {
                        interfaceModeButtons
                        Divider()
                        reloadButton
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Interface or controls")
                }
                #endif
                if model.canOpenWindow(slot.id) {
                    Button { model.openJSFXGraphics(slot.id) } label: {
                        Image(systemName: "macwindow")
                    }
                    .buttonStyle(.borderless)
                    .help("Open in window")
                }
                Button { model.showEffectsEditor(pair: pair, slot: slot.id) } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("Edit")
            }
            // A bypassed effect is just its line; graphics and controls come back when it's on.
            if !slot.bypassed {
                if showsGainStaging {
                    withGainStaging(content)
                } else {
                    content
                }
            }
        }
    }

    /// Drag to resize the plugin's graphics (25–300 % of its own size); double-click: back to
    /// the default (the rack's width).
    #if JSFX_GRAPHICS
    private func resizeHandle(_ renderer: JSFXGraphicsRenderer) -> some View {
        resizeHandle(canvasWidth: renderer.size.width)
    }

    /// Drag to resize graphics of this width (25–300 % of it); double-click: the rack's width.
    private func resizeHandle(canvasWidth width: CGFloat) -> some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.black.opacity(0.45)))
            .padding(4)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                dragZoom = nil
                model.setRackZoom(nil, for: slot.id)
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let canvasWidth = max(width, 1)
                        let current = panelWidth.value > 0 ? panelWidth.value : canvasWidth
                        let start = dragStartWidth ?? current
                        dragStartWidth = start
                        let zoom = Double((start + drag.translation.width) / canvasWidth)
                        dragZoom = min(max(zoom, 0.25), 3)
                    }
                    .onEnded { _ in
                        if let dragZoom { model.setRackZoom((dragZoom * 100).rounded() / 100, for: slot.id) }
                        dragZoom = nil
                        dragStartWidth = nil
                    }
            )
            .help(Text("Drag to resize, double-click for the rack's width"))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
    }
    #endif

    /// Default height of the EQ curve in the rack (zoom 1).
    private static let eqCurveHeight: CGFloat = 70

    /// The EQ curve, always as wide as the rack; its height follows the slot's rack zoom.
    private func eqCurve(_ profile: EQProfile) -> some View {
        // At its default height, it scales with the rack window like the plugins that fit it.
        let zoom = dragZoom ?? model.rackZoom[slot.id] ?? Double(fitHeight / RackView.fitHeight)
        return EQCurveView(profile: profile)
            .frame(height: Self.eqCurveHeight * zoom)
            .overlay(alignment: .bottomTrailing) { eqResizeHandle }
    }

    /// Drag up or down to change the EQ curve's height (50–400 %); double-click for the default.
    private var eqResizeHandle: some View {
        Image(systemName: "arrow.up.and.down")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.black.opacity(0.45)))
            .padding(4)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                dragZoom = nil
                model.setRackZoom(nil, for: slot.id)
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = dragStartHeight ?? Self.eqCurveHeight * (model.rackZoom[slot.id] ?? 1)
                        dragStartHeight = start
                        let zoom = Double((start + drag.translation.height) / Self.eqCurveHeight)
                        dragZoom = min(max(zoom, 0.5), 4)
                    }
                    .onEnded { _ in
                        if let dragZoom { model.setRackZoom((dragZoom * 100).rounded() / 100, for: slot.id) }
                        dragZoom = nil
                        dragStartHeight = nil
                    }
            )
            .help(Text("Drag to change the height, double-click for the default height"))
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
    }

    /// Height of the EQ curve in the rack.
    private var eqZoomMenu: some View {
        let zoom = model.rackZoom[slot.id]
        return Menu {
            Button {
                model.setRackZoom(nil, for: slot.id)
            } label: {
                if zoom == nil { Label("Default height", systemImage: "checkmark") } else { Text("Default height") }
            }
            Divider()
            ForEach(RouterModel.rackZoomLevels, id: \.self) { level in
                Button {
                    model.setRackZoom(level, for: slot.id)
                } label: {
                    let title = "\(Int((level * 100).rounded())) %"
                    if zoom == level { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
            Divider()
            Button("Zoom in") { model.stepRackZoom(slot.id, by: 1) }
            Button("Zoom out") { model.stepRackZoom(slot.id, by: -1) }
        } label: {
            Image(systemName: "plus.magnifyingglass")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(Text("Height of the EQ curve in the rack: \(Int(((zoom ?? 1) * 100).rounded())) %"))
    }

    private func zoomDescription(_ zoom: Double?) -> String {
        switch zoom {
        case nil: return String(localized: "Size in the rack: fit")
        case .some(RouterModel.fillRackWidth): return String(localized: "Size in the rack: full width")
        case let zoom?: return String(localized: "Size in the rack: \(Int((zoom * 100).rounded())) %")
        }
    }

    /// Size of the plugin's graphics in the rack: fill its width (the default), fit to the
    /// rack, or a fixed zoom.
    private var zoomMenu: some View {
        let zoom = model.rackPluginZoom(slot.id)
        return Menu {
            if hasInterface {
                // Its interface or its controls here.
                interfaceModeButtons
                Divider()
            }
            reloadButton
            #if AUDIO_UNITS
            if case .audioUnit = slot.kind {
                Picker("Interface scaling", selection: Binding(get: { model.audioUnitScaling(slot.id) },
                                                               set: { model.setAudioUnitScaling($0, for: slot.id) })) {
                    ForEach(AUScaling.allCases) { Text($0.title).tag($0) }
                }
                .help("How the plugin's interface is scaled: Automatic chooses; As a picture for plugins that draw at their own size when scaled (JUCE ones); Own size: not at all")
                Divider()
            }
            #endif
            Button {
                model.setRackZoom(RouterModel.fitRack, for: slot.id)
            } label: {
                if zoom == nil { Label("Fit to rack", systemImage: "checkmark") } else { Text("Fit to rack") }
            }
            Button {
                model.setRackZoom(nil, for: slot.id)
            } label: {
                let title = String(localized: "Fill rack width")
                if zoom == RouterModel.fillRackWidth { Label(title, systemImage: "checkmark") } else { Text(title) }
            }
            Divider()
            ForEach(RouterModel.rackZoomLevels, id: \.self) { level in
                Button {
                    model.setRackZoom(level, for: slot.id)
                } label: {
                    let title = "\(Int((level * 100).rounded())) %"
                    if zoom == level { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
            Divider()
            Button("Zoom in") { model.stepRackZoom(slot.id, by: 1) }
            Button("Zoom out") { model.stepRackZoom(slot.id, by: -1) }
        } label: {
            Image(systemName: "plus.magnifyingglass")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(zoomDescription(zoom))
    }

    /// Interface, controls, both: the one shown checked.
    @ViewBuilder
    private var interfaceModeButtons: some View {
        ForEach(RackInterfaceMode.allCases, id: \.self) { mode in
            Button { chooseInterface(mode) } label: {
                if interfaceMode == mode { Label(mode.title, systemImage: "checkmark") } else { Text(mode.title) }
            }
        }
    }

    /// Whether the effect has an interface of its own that can be shown here (Audio Units; CLAP).
    private var hasInterface: Bool {
        switch slot.kind {
        case .audioUnit:
            #if AUDIO_UNITS
            return model.audioUnit(slot.id) != nil
            #else
            return false
            #endif
        case .clap:
            #if CLAP
            return model.clapNode(slot.id)?.hasGUI == true
            #else
            return false
            #endif
        default:
            return false
        }
    }

    /// The place that shows the effect's interface now (nil: none).
    private var interfaceOwner: String? {
        switch slot.kind {
        case .audioUnit:
            #if AUDIO_UNITS
            return model.audioUnitInterfaceOwner(slot.id)
            #else
            return nil
            #endif
        case .clap:
            #if CLAP
            return model.clapGUIOwners[slot.id]
            #else
            return nil
            #endif
        default:
            return nil
        }
    }

    /// What it shows here: as chosen in the zoom menu, or – not chosen – its interface when that is
    /// here or comes here first, else its controls.
    private var interfaceMode: RackInterfaceMode {
        model.rackInterfaceMode(slot.id, place: rackPlace)
            ?? (interfaceOwner == nil || interfaceOwner == rackPlace ? .interface : .controls)
    }

    /// Interface (or both): it comes here. Controls: shown here, the interface free for other places.
    private func chooseInterface(_ mode: RackInterfaceMode) {
        model.setRackInterfaceMode(mode, for: slot.id, place: rackPlace)
        #if AUDIO_UNITS
        if case .audioUnit = slot.kind {
            if mode.showsInterface {
                model.claimAudioUnitInterface(slot.id, place: rackPlace)
            } else {
                model.releaseAudioUnitInterface(slot.id, place: rackPlace)
            }
        }
        #endif
        #if CLAP
        if case .clap = slot.kind {
            if mode.showsInterface {
                model.claimCLAPInterface(slot.id, place: rackPlace)
            } else {
                model.releaseCLAPInterface(slot.id, place: rackPlace)
            }
        }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch slot.kind {
        case .eq(let profileID):
            if let profile = model.eqProfile(profileID) {
                eqCurve(profile)
                DisclosureGroup("Controls", isExpanded: $showControls) {
                    EQBandControls(profileID: profileID, compact: true)
                        .padding(.top, 4)
                }
                .font(.caption)
            }
        case .audioUnit(let component, _):
            #if AUDIO_UNITS
            let _ = component
            if let error = model.auErrors[slot.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let unit = model.audioUnit(slot.id) {
                if !model.reduceGraphics, interfaceMode.showsInterface {
                    AUInterfacePanel(unit: unit, slotID: slot.id, place: rackPlace, maxHeight: fitHeight,
                                     zoom: dragZoom ?? model.rackPluginZoom(slot.id),
                                     corner: AnyView(resizeHandle(canvasWidth: model.auInterfaceSizes[slot.id]?.width ?? 400)))
                        .id(ObjectIdentifier(unit))
                    if interfaceMode == .both {
                        // Both: its controls below the interface, folded as "Controls" (Interface:
                        // the interface only).
                        DisclosureGroup("Controls", isExpanded: $showControls) {
                            AUParameterList(unit: unit)
                                .padding(.top, 4)
                        }
                        .font(.caption)
                    }
                } else {
                    // Its controls (chosen in the zoom menu, or its interface is elsewhere).
                    AUParameterList(unit: unit)
                        .font(.caption)
                }
            } else {
                Text("Loading…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #else
            Text("“\(component.name)” is an Audio Unit – they are part of the Full version of MasterChain.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        case .clap(_, let name, _, _):
            #if CLAP
            if let error = model.jsfxErrors[slot.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let node = model.clapNode(slot.id) {
                if node.hasGUI, !model.reduceGraphics, interfaceMode.showsInterface {
                    CLAPInterfacePanel(slotID: slot.id, node: node, place: rackPlace, maxHeight: fitHeight)
                        .id(ObjectIdentifier(node))
                    if interfaceMode == .both {
                        // Both: its controls below the interface, folded as "Controls".
                        DisclosureGroup("Controls", isExpanded: $showControls) {
                            CLAPParameterList(slotID: slot.id, node: node, compact: true)
                                .padding(.top, 4)
                        }
                        .font(.caption)
                    }
                } else {
                    CLAPParameterList(slotID: slot.id, node: node, compact: true)
                        .font(.caption)
                }
            } else {
                Text("Loading…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #else
            Text("“\(name)” is a CLAP effect – they are part of the Full version of MasterChain.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        case .jsfx(_, let values):
            #if JSFX
            if let error = model.jsfxErrors[slot.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let info = model.jsfxInfo(slot.id) {
                let sliders = info.sliders.filter(\.isVisible)
                #if JSFX_GRAPHICS
                if info.hasGraphics, let renderer = model.graphicsRenderer(slot.id) {
                    JSFXGraphicsPanel(renderer: renderer, maxHeight: fitHeight, zoom: dragZoom ?? model.rackPluginZoom(slot.id),
                                      onDisplayedWidth: { [panelWidth] in panelWidth.value = $0 }) {
                        resizeHandle(renderer)
                    }
                    // Plugins with graphics: the generated controls on request.
                    if !sliders.isEmpty {
                        DisclosureGroup("Controls", isExpanded: $showControls) {
                            JSFXSliderControls(slotID: slot.id, pair: pair, sliders: sliders, values: values, compact: true)
                                .padding(.top, 4)
                        }
                        .font(.caption)
                    }
                } else {
                    jsfxControls(sliders: sliders, values: values)
                }
                #else
                jsfxControls(sliders: sliders, values: values)
                #endif
            }
            #else
            let _ = values
            Text("JSFX plugins aren't part of this version of MasterChain; audio passes through this effect unchanged.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        }
    }

    #if JSFX
    /// Plugins without (shown) graphics: their controls right here.
    @ViewBuilder
    private func jsfxControls(sliders: [JSFXSlider], values: [Int: Double]) -> some View {
        if sliders.isEmpty {
            Text("This plugin has no adjustable sliders.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            JSFXSliderControls(slotID: slot.id, pair: pair, sliders: sliders, values: values, compact: true)
        }
    }
    #endif
}

/// A size measured during layout, kept outside SwiftUI's state so updating it re-renders nothing.
final class MeasuredSize {
    var value: CGFloat = 0
}

/// Height of the rack's content (the tallest chain).
private struct RackContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
