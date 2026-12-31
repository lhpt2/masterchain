import AppKit
import Foundation
import MasterChainModel

/// The app's windows, for the model (`AppUI`, `RouterModel.ui`) and for the views
/// (`model.windows`). Made at launch, right after the model.
@MainActor
final class AppWindows: AppUI {
    let mixer = InputMixerWindow()
    let overview = OverviewWindow()
    let settings = SettingsWindow()
    let effects: EffectsWindowController
    #if JSFX && !MINIMAL
        let jsfxRenderers = JSFXRenderers()
    #endif
    private unowned let model: RouterModel

    init(model: RouterModel) {
        self.model = model
        effects = EffectsWindowController(model: model)
    }

    func showMixer() {
        mixer.show(model: model)
    }

    func showSettings() {
        settings.show(model: model)
    }

    func showOverview() {
        overview.show(model: model)
    }

    func toggleOverviewOverlay() {
        overview.toggleOverlay(model: model)
    }

    var isMixerVisible: Bool {
        mixer.isVisible
    }

    var isSettingsVisible: Bool {
        settings.isVisible
    }

    var isOverviewOpenAsWindow: Bool {
        overview.isOpenAsWindow
    }

    func hideMixer() {
        mixer.hide()
    }

    func hideSettings() {
        settings.hide()
    }

    func closeOverview() {
        overview.close()
    }

    var isEffectsEditorVisible: Bool {
        effects.isVisible
    }

    func showEffectsEditor(pair: Int?, slot: UUID?) {
        effects.show(pair: pair, slot: slot)
    }

    func hideEffectsEditor() {
        effects.hide()
    }

    func showPluginBrowser(pair: Int, replacing slotID: UUID?) {
        effects.showBrowser(pair: pair, replacing: slotID)
    }

    var isMenuBarMenuOpen: Bool {
        MenuBarMenu.isOpen
    }

    func clickMenuBarMenu() {
        MenuBarMenu.click()
    }

    func quit() {
        AppDelegate.quit()
    }

    #if !MINIMAL
        func makeRackWindow(pair: Int?, sourceChain: String?, onClose: @escaping () -> Void) -> any RackWindow {
            RackWindowController(model: model, pair: pair, sourceChain: sourceChain, onClose: onClose)
        }
    #endif

    func makePluginWindow(_ request: PluginWindowRequest, error: inout String?) -> (any EffectWindow)? {
        let r = request
        switch r.kind {
        case .jsfx:
            #if JSFX && !MINIMAL
                guard let renderer = model.graphicsRenderer(r.slotID) else { return nil }
                return JSFXGraphicsWindowController(
                    title: r.title, renderer: renderer, slotID: r.slotID, model: model, placement: r.placement,
                    showPlacementControls: r.showPlacementControls, showGainStaging: r.showGainStaging, reflow: r.reflow,
                    onPlacementChange: r.onPlacementChange, onGainStagingChange: r.onGainStagingChange,
                    onReflowChange: r.onReflowChange, onHidePlacementControls: r.onHidePlacementControls, onClose: r.onClose,
                )
            #else
                return nil
            #endif
        case .eq:
            return EQWindowController(
                title: r.title, slotID: r.slotID, model: model, placement: r.placement,
                showPlacementControls: r.showPlacementControls, showGainStaging: r.showGainStaging,
                onPlacementChange: r.onPlacementChange, onGainStagingChange: r.onGainStagingChange,
                onHidePlacementControls: r.onHidePlacementControls, onClose: r.onClose,
            )
        #if AUDIO_UNITS
            case let .audioUnit(unit):
                return AUWindowController(
                    title: r.title, unit: unit, slotID: r.slotID, model: model, placement: r.placement,
                    showPlacementControls: r.showPlacementControls, showGainStaging: r.showGainStaging,
                    onPlacementChange: r.onPlacementChange, onGainStagingChange: r.onGainStagingChange,
                    onHidePlacementControls: r.onHidePlacementControls, onClose: r.onClose,
                )
        #endif
        #if CLAP
            case let .clap(node):
                return CLAPWindowController(
                    title: r.title, node: node, slotID: r.slotID, model: model, placement: r.placement,
                    showPlacementControls: r.showPlacementControls, showGainStaging: r.showGainStaging,
                    onPlacementChange: r.onPlacementChange, onGainStagingChange: r.onGainStagingChange,
                    onHidePlacementControls: r.onHidePlacementControls, onClose: r.onClose, error: &error,
                )
        #endif
        }
    }

    #if AUDIO_UNITS
        func releaseParkedView(_ view: NSView) {
            AUViewParking.release(view)
        }
    #endif

    #if JSFX && !MINIMAL
        func graphicsSize(_ slotID: UUID) -> CGSize? {
            jsfxRenderers.renderer(slotID, model: model, embedded: false)?.size
        }

        func dropGraphics(where drop: (UUID) -> Bool) -> [UUID] {
            jsfxRenderers.drop(where: drop)
        }
    #endif
}

extension RouterModel {
    /// The app's windows (for views that change their own window).
    var windows: AppWindows? {
        ui as? AppWindows
    }
}
