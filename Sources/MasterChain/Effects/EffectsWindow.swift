import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI

/// Opens the effects editor in a regular window (the menu bar popover is too small for it).
/// While it is open, MasterChain shows its icon in the Dock (and in the app switcher), like a
/// regular app; otherwise it lives in the menu bar only.
@MainActor
final class EffectsWindowController: NSObject, NSWindowDelegate {
    private unowned let model: RouterModel
    private var window: NSWindow?
    private let selection = EffectsSelection()
    private var tintObservers: [AnyCancellable] = []

    init(model: RouterModel) {
        self.model = model
        super.init()
    }

    /// The Dock icon while the window is open.
    private func showInDock(_ shown: Bool) {
        DockIcon.set(shown, for: "effects")
    }

    func windowWillClose(_: Notification) {
        showInDock(false)
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func hide() {
        window?.orderOut(nil)
        showInDock(false)
    }

    /// Shown on a chain with the plugin browser (Minimal: a 10-band EQ added right away).
    func showBrowser(pair: Int, replacing slotID: UUID? = nil) {
        show(pair: pair, slot: slotID)
        #if !MINIMAL
            if let slotID {
                selection.jsfxBrowser = .replace(slotID: slotID)
                return
            }
        #endif
        guard model.chain(for: pair).count < EffectChain.maxSlotsPerPair else { return }
        #if MINIMAL
            if let id = model.addEQ(to: pair) {
                selection.slotID = id
            }
        #else
            selection.jsfxBrowser = .add
        #endif
    }

    func show(pair: Int?, slot: UUID?) {
        if let pair {
            selection.pair = pair
        }
        if let slot {
            selection.slotID = slot
        }
        if window == nil {
            let view = EffectsEditorView(selection: selection).environment(model)
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Effects")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 960, height: 680))
            window.setFrameAutosaveName("MasterChainEffects")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
            // Tinted in the color of the selected pair (when color coding is on).
            // (The model is followed by what the tint reads; the selection is an ObservableObject.)
            tintObservers.append(ModelObservation.applying { [weak self] in self?.updateTint() })
            tintObservers.append(selection.objectWillChange.sink { [weak self] _ in
                onMainSoon { self?.updateTint() }
            })
        }
        showInDock(true)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func updateTint() {
        guard let window else { return }
        PairWindowTint.apply(model.pairColor(selection.pair), to: window, style: .titleBarOnly, widget: false)
    }
}

/// Which pair and which slot the editor shows.
@MainActor
final class EffectsSelection: ObservableObject {
    @Published var pair = 0
    @Published var slotID: UUID?
    /// Open plugin browser, if any.
    @Published var jsfxBrowser: JSFXBrowserMode?
}

/// Category filter of the plugin browser.
enum BrowserCategory: Hashable {
    /// The plugins marked as favorites (any format).
    case favorites
    case all
    case builtIn
    case jsfxAll
    case tag(String)
    case untagged
    case folder(String)
    case auAll
    case auManufacturer(String)
    case clapAll
    case clapVendor(String)
}

/// What the plugin browser is used for.
enum JSFXBrowserMode: Identifiable, Equatable {
    case add
    case replace(slotID: UUID)

    var id: String {
        switch self {
        case .add: "add"
        case let .replace(slotID): slotID.uuidString
        }
    }
}
