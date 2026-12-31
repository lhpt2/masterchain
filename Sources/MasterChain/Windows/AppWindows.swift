import AppKit
import Foundation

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
