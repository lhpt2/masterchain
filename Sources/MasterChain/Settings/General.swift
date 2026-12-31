import AppKit
import Combine
import CoreAudio
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

// MARK: Categories

struct GeneralSettings: View {
    @Environment(RouterModel.self) private var model
    @State private var language = AppLanguage.current
    /// Bumped when the Dock's quit behavior is chosen (it is kept in the defaults, not the model).
    @State private var dockQuitRevision = 0
    /// The language MasterChain runs in now (a change takes effect at the next launch).
    private static let launchedLanguage = AppLanguage.current

    /// The Dock's quit behavior as a binding (it is kept in the defaults; a change bumps the view).
    private var dockQuitChoice: Binding<DockQuitBehavior> {
        Binding(get: { _ = dockQuitRevision; return DockQuitBehavior.current },
                set: { (choice: DockQuitBehavior) in
                    DockQuitBehavior.current = choice
                    dockQuitRevision += 1
                })
    }

    var body: some View {
        Section("General") {
            Toggle("Launch at login", isOn: Bindable(model).launchAtLogin)
            Toggle("Volume keys control MasterChain", isOn: Bindable(model).volumeKeysEnabled)
            Toggle("Volume keys also change outputs nothing plays to", isOn: Bindable(model.audioState).volumeKeysChangeIdleOutputs)
                .disabled(!model.volumeKeysEnabled)
                .help("Off: outputs nothing is routed to (no channel, no mix) keep their volume when the volume keys are pressed")
            LinkedFadersNote()
            Picker("Quit in the Dock", selection: dockQuitChoice) {
                ForEach(DockQuitBehavior.allCases) { Text($0.title).tag($0) }
            }
            .help("What \"Quit\" in the Dock (or ⌘Q in a window) does; the Quit button in the menu always quits")
            #if !MINIMAL
            HStack {
                Toggle("Shortcut for the overview over everything", isOn: Bindable(model).overviewHotKeyEnabled)
                Spacer()
                ShortcutRecorder(shortcut: Bindable(model).overviewShortcut)
                    .disabled(!model.overviewHotKeyEnabled)
            }
            .help("The overview as an overlay above every window (like Spotlight), in any application; the shortcut or Esc hides it again, as does clicking another application. Click the shortcut to record another one.")
            #endif
            Picker("Effects in the menu", selection: Bindable(model.viewState).menuEffectsMode) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
        }
        #if !MINIMAL
        Section {
            Picker("This interface starts with", selection: Binding(
                get: { model.startupScene ?? "" },
                set: { model.setStartupScene($0.isEmpty ? nil : $0) },
            )) {
                Text("Last state").tag("")
                ForEach(model.savedScenes(), id: \.url) { scene in
                    Text(scene.name).tag(scene.url.lastPathComponent)
                }
            }
        } header: {
            InterfaceHeader(title: Text("At launch"))
        }
        #endif
        Section("Language") {
            Picker("Language", selection: Binding(get: { language }, set: { language = $0; $0.choose() })) {
                ForEach(AppLanguage.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            if language != Self.launchedLanguage {
                HStack {
                    Text("Takes effect when MasterChain is launched again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart MasterChain") { model.relaunch() }
                }
            }
        }
        ResetSection(category: .general)
    }
}

/// The app's language: the system's, or one of MasterChain's (from the next launch).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", german = "de"

    var id: String {
        rawValue
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "Like the system"
        case .english: "English"
        case .german: "Deutsch"
        }
    }

    static var current: AppLanguage {
        guard let chosen = (Stored.defaults.array(forKey: Keys.appleLanguages) as? [String])?.first,
              Stored.defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] != nil
        else { return .system }
        return chosen.hasPrefix("de") ? .german : .english
    }

    /// Takes effect at the next launch.
    func choose() {
        if self == .system {
            Stored.defaults.removeObject(forKey: Keys.appleLanguages)
        } else {
            Stored.defaults.set([rawValue], forKey: Keys.appleLanguages)
        }
    }
}
