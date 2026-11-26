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

    /// `pair == nil` and `sourceChain == nil`: all pairs side by side.
    init(model: RouterModel, pair: Int?, sourceChain: String? = nil, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.model = model
        self.pair = pair
        self.sourceChain = sourceChain
        // The chain as a single view (a column or a row – it took the place of the rack).
        let key = sourceChain.map { RouterModel.rackKey(sourceChain: $0) } ?? RouterModel.rackKey(pair: pair)
        model.ensureSingleView(key)
        let hosting = NSHostingController(rootView: SingleChainView(key: key).environmentObject(model))
        hosting.sizingOptions = []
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
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    private func updateTitle() {
        guard let model else { return }
        let title: String
        if let sourceChain {
            title = model.chainIndex(ofSourceChain: sourceChain).map { String(localized: "View – \(model.pairLabel($0))") }
                ?? String(localized: "View")
        } else if let pair {
            title = String(localized: "View – \(model.pairLabel(pair))")
        } else {
            title = String(localized: "MasterChain View")
        }
        if window.title != title { window.title = title }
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
            // A column (effects one below the other) or a row (side by side).
            Picker("Layout", selection: Binding(
                get: { model.singleViews[rackKey]?.isRow == true },
                set: { row in model.singleViews[rackKey]?.isRow = row }
            )) {
                Image(systemName: "rectangle.split.1x2").help(Text("Column: the effects one below the other")).tag(false)
                Image(systemName: "rectangle.split.3x1").help(Text("Row: the effects side by side")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Button {
                model.showEffectsEditor(pair: sourceChain.map { model.chainIndex(ofSourceChain: $0) } ?? pair)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Effects window")
            PlacementPicker(selection: Binding(
                get: { model.rackPlacement(key: rackKey) },
                set: { model.setRackPlacement($0, key: rackKey) }
            ))
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// Plugins at a fixed zoom are at most as wide as the panel (the overview's columns); else they
/// keep their size.
private struct RackCapsWidthKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var rackCapsWidth: Bool {
        get { self[RackCapsWidthKey.self] }
        set { self[RackCapsWidthKey.self] = newValue }
    }
}
