import AppKit
import MultiStereoCore
import SwiftUI

/// Where the rack window sits.
enum RackPlacement: String, CaseIterable, Identifiable {
    /// A regular window.
    case normal
    /// Stays above other windows, on all Spaces.
    case floating
    /// Sits on the desktop behind all windows, on all Spaces, like a desktop widget.
    case desktop

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .normal: "Window"
        case .floating: "Always on top"
        case .desktop: "On desktop"
        }
    }
}

/// The rack: every pair's effect chain at a glance, with EQ curves and plugin graphics.
@MainActor
final class RackWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    init(model: RouterModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let hosting = NSHostingController(rootView: RackView().environmentObject(model))
        window = NSWindow(contentViewController: hosting)
        super.init()
        window.title = String(localized: "MultiStereo Rack")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 420, height: 600))
        window.contentMinSize = NSSize(width: 300, height: 200)
        window.center()
        // Remember size and position between launches.
        window.setFrameAutosaveName("MultiStereoRack")
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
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
        switch placement {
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

struct RackView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Placement", selection: $model.rackPlacement) {
                    ForEach(RackPlacement.allCases) { placement in
                        Text(placement.label).tag(placement)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Toggle("Gain staging", isOn: $model.showGainStaging)
                    .toggleStyle(.checkbox)
                    .help("Show input/output gain and level meters for each effect")
                Button("Edit…") { model.showEffectsEditor() }
            }
            .padding(10)

            Divider()

            if model.pairCount == 0 {
                Text("Select an output device first.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(0..<model.pairCount, id: \.self) { pair in
                            RackPairView(pair: pair)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(minWidth: 300, minHeight: 200)
    }
}

/// One output pair in the rack: its volume and its chain, top to bottom.
private struct RackPairView: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int

    var body: some View {
        let chain = model.chain(for: pair)
        let volume = model.volume(for: pair)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ChainBypassToggle(pair: pair)
                Text(model.pairLabel(pair)).font(.headline).monospacedDigit()
                Spacer()
                ChainsMenu(pair: pair, compact: true)
                    .menuStyle(.borderlessButton)
                Image(systemName: volume.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(volume.muted ? Color.red : Color.secondary)
                Text("\(Int((volume.level * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if chain.isEmpty {
                Text("No effects")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(chain) { slot in
                RackSlotView(pair: pair, slot: slot)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        .opacity(model.isChainBypassed(pair) ? 0.6 : 1)
    }
}

/// One effect in the rack: name, bypass, and its graphics (EQ curve or plugin UI).
private struct RackSlotView: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    let slot: EffectSlot
    @State private var showControls = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { !slot.bypassed },
                    set: { on in model.updateSlot(slot.id, in: pair) { $0.bypassed = !on } }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help("Bypass")
                Text(model.slotName(slot))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if case .jsfx = slot.kind, model.jsfxInfo(slot.id) != nil {
                    JSFXPresetsMenu(slotID: slot.id, pair: pair, compact: true)
                        .menuStyle(.borderlessButton)
                }
                if case .jsfx = slot.kind, model.jsfxInfo(slot.id)?.hasGraphics == true {
                    zoomMenu
                }
                if case .jsfx = slot.kind, model.jsfxInfo(slot.id)?.hasGraphics == true {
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
            content
            if model.showGainStaging {
                GainStagingStrip(slot: slot, pair: pair, compact: true)
            }
        }
        .opacity(slot.bypassed ? 0.55 : 1)
    }

    /// Size of the plugin's graphics in the rack: fit to the rack, or a fixed zoom.
    private var zoomMenu: some View {
        let zoom = model.rackZoom[slot.id]
        return Menu {
            Button {
                model.setRackZoom(nil, for: slot.id)
            } label: {
                if zoom == nil { Label("Fit to rack", systemImage: "checkmark") } else { Text("Fit to rack") }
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
        .help(zoom.map { String(localized: "Size in the rack: \(Int(($0 * 100).rounded())) %") } ?? String(localized: "Size in the rack: fit"))
    }

    @ViewBuilder
    private var content: some View {
        switch slot.kind {
        case .eq(let profileID):
            if let profile = model.eqProfile(profileID) {
                EQCurveView(profile: profile)
                    .frame(height: 70)
                DisclosureGroup("Controls", isExpanded: $showControls) {
                    EQBandControls(profileID: profileID, compact: true)
                        .padding(.top, 4)
                }
                .font(.caption)
            }
        case .jsfx(_, let values):
            if let error = model.jsfxErrors[slot.id] {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let info = model.jsfxInfo(slot.id) {
                let sliders = info.sliders.filter(\.isVisible)
                if info.hasGraphics, let renderer = model.graphicsRenderer(slot.id) {
                    JSFXGraphicsPanel(renderer: renderer, maxHeight: 280, zoom: model.rackZoom[slot.id])
                    // Plugins with graphics: the generated controls on request.
                    if !sliders.isEmpty {
                        DisclosureGroup("Controls", isExpanded: $showControls) {
                            JSFXSliderControls(slotID: slot.id, pair: pair, sliders: sliders, values: values, compact: true)
                                .padding(.top, 4)
                        }
                        .font(.caption)
                    }
                } else if sliders.isEmpty {
                    Text("This plugin has no adjustable sliders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    // Plugins without graphics: their controls right here.
                    JSFXSliderControls(slotID: slot.id, pair: pair, sliders: sliders, values: values, compact: true)
                }
            }
        }
    }
}
