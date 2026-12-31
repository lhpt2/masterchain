import Foundation

/// What the model asks of the app's UI: its windows and the app itself. The app hands it in at
/// launch (`RouterModel.ui`, its `AppWindows`); the model knows none of the windows' types – the
/// way to the model as a module of its own. Without one (tests), nothing opens.
@MainActor
protocol AppUI: AnyObject {
    /// The mixer window (on the tab `mixerState.mixerTab`).
    func showMixer()
    func showSettings()
    /// The overview: as a window, or as an overlay over everything (toggled).
    func showOverview()
    func toggleOverviewOverlay()

    /// For the toggles of remote control (open: closed again): whether a window is open, and
    /// closing it. The overview counts as a window, not as the overlay.
    var isMixerVisible: Bool { get }
    var isSettingsVisible: Bool { get }
    var isOverviewOpenAsWindow: Bool { get }
    func hideMixer()
    func hideSettings()
    func closeOverview()

    /// The effects window: on a chain and slot (nil: what it showed last), with the plugin
    /// browser to add an effect or to replace `slotID`.
    var isEffectsEditorVisible: Bool { get }
    func showEffectsEditor(pair: Int?, slot: UUID?)
    func hideEffectsEditor()
    func showPluginBrowser(pair: Int, replacing slotID: UUID?)

    /// The menu bar menu: whether it's open; a click on MasterChain's status item.
    var isMenuBarMenuOpen: Bool { get }
    func clickMenuBarMenu()

    func quit()
}

extension Notification.Name {
    /// MasterChain opened again while it runs (Finder, Spotlight, the Dock): the overview comes.
    static let masterChainReopened = Notification.Name("MasterChainReopened")
}
