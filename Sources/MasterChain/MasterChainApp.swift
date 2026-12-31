import AppKit
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

@main
struct MasterChainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: RouterModel

    init() {
        // The settings file first: everything after reads the settings from it.
        SettingsFile.start()
        let model = RouterModel()
        // Its windows: the model opens them through `ui` (it knows none of their types).
        model.ui = AppWindows(model: model)
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environment(model)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }

    /// What the menu bar shows: a problem (a message to read), a clip (a lamp lit in the mixer),
    /// else whether MasterChain plays.
    private var menuBarSymbol: String {
        if model.audioState.safetyMuted != 0 {
            return "exclamationmark.octagon.fill"
        }
        if model.audioState.errorMessage != nil {
            return "exclamationmark.triangle.fill"
        }
        if model.viewState.outputClipped {
            return "waveform.badge.exclamationmark"
        }
        if model.audioState.isStarting {
            return "hourglass"
        }
        return model.audioState.isRunning ? "hifispeaker.2.fill" : "hifispeaker.2"
    }
}

/// Opening MasterChain again while it runs (Finder, Spotlight, the Dock): the overview comes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    override init() {
        // Tooltips after 0.3 s instead of the system's 1.5 s (MasterChain explains much in them).
        Stored.defaults.register(defaults: ["NSInitialToolTipDelay": 300])
        super.init()
    }

    /// MasterChain's own "Quit" (menu, settings, command line): quits without asking.
    private static var quitting = false

    @MainActor
    static func quit() {
        quitting = true
        NSApp.terminate(nil)
    }

    /// "Quit" from the Dock (or ⌘Q in a window): as set in Settings → General – close the
    /// windows and keep running in the menu bar, ask, or quit.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        if Self.quitting {
            return .terminateNow
        }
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
            if window.isVisible {
                window.close()
            }
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        NotificationCenter.default.post(name: .masterChainReopened, object: nil)
        return false
    }
}

/// What "Quit" in the Dock does.
enum DockQuitBehavior: String, CaseIterable, Identifiable {
    case ask, keepRunning, quit

    var id: String {
        rawValue
    }

    static var current: DockQuitBehavior {
        get { Stored.defaults.string(forKey: Keys.dockQuitBehavior).flatMap(DockQuitBehavior.init(rawValue:)) ?? .ask }
        set { Stored.defaults.set(newValue.rawValue, forKey: Keys.dockQuitBehavior) }
    }

    var title: String {
        switch self {
        case .ask: String(localized: "Ask")
        case .keepRunning: String(localized: "Close the windows, keep running in the menu bar")
        case .quit: String(localized: "Quit MasterChain")
        }
    }
}
