import AppKit
import Combine
import MasterChainCore
import SwiftUI
import UniformTypeIdentifiers

/// A rule for an application: what MasterChain does with it on its own.
struct AppRule: Codable, Equatable, Identifiable {
    enum Action: Codable, Equatable, Hashable {
        /// Never processed: left out of the stereo mix, it plays as without MasterChain.
        case exclude
        /// Into this mix (an input mix, or the stereo mix with settings of its own) once it plays.
        case mix(UUID)
    }

    var id = UUID()
    var bundleID: String
    var name: String
    var action: Action
    /// A saved chain (its file name in the chains folder) the application gets in the mix –
    /// when its chain is still empty.
    var chain: String?
    var enabled = true
}

extension RouterModel {
    /// The rules' applications left out of the stereo mix (the enabled "exclude" rules).
    var excludedByRules: Set<String> {
        Set(appRules.filter { $0.enabled && $0.action == .exclude }.map(\.bundleID))
    }

    /// Main thread, every few seconds and when applications start: an application a "mix" rule
    /// names that plays now (and isn't in a mix) goes into its mix, with the rule's chain – once
    /// per launch of it, so taking it out by hand sticks until it starts again.
    func applyAppRules() {
        let rules = appRules.filter { rule in
            guard rule.enabled, case .mix = rule.action else { return false }
            return true
        }
        guard !rules.isEmpty else { return }
        let processes = CA.audioProcesses()
        for rule in rules {
            guard case let .mix(ruleMix) = rule.action,
                  let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == rule.bundleID }),
                  !CA.processObjects(ofApp: rule.bundleID, in: processes).isEmpty else { continue }
            let launch = "\(rule.bundleID)#\(app.processIdentifier)"
            guard !appliedRuleLaunches.contains(launch) else { continue }
            appliedRuleLaunches.insert(launch)
            let key = "app:\(rule.bundleID)"
            let mixID = ruleMix
            guard !inputMixes.contains(where: { $0.sources.contains { $0.kind.key == key } }),
                  inputMixes.contains(where: { $0.id == mixID }) else { continue }
            Log.model.note("rule – %@ into a mix", rule.bundleID)
            addSource(.app(bundleID: rule.bundleID, name: app.localizedName ?? rule.name), to: mixID)
            // Its chain, if it has none yet.
            if let chain = rule.chain,
               let source = inputMixes.first(where: { $0.id == mixID })?.sources.first(where: { $0.kind.key == key }),
               let index = sourceChain(of: source), self.chain(for: index).isEmpty,
               let url = chainFile(named: chain)
            {
                loadChain(url, into: index, append: false)
            }
        }
    }

    /// Starts following the rules (at launch): when applications start, and every 3 seconds
    /// (an application may start playing later).
    func startAppRules() {
        router.setExcludedApps(excludedByRules)
        appRulesTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyAppRules()
                self?.routeNewApps()
            }
        }
    }

    /// The rules changed: saved, the exclusions to the stereo mix right away.
    func appRulesChanged() {
        if let data = try? JSONEncoder().encode(appRules) {
            defaults.set(data, forKey: Keys.appRules)
        }
        router.setExcludedApps(excludedByRules)
        applyAppRules()
    }

    static func loadAppRules() -> [AppRule] {
        guard let data = UserDefaults.standard.data(forKey: Keys.appRules),
              let rules = try? JSONDecoder().decode([AppRule].self, from: data) else { return [] }
        return rules
    }

    /// The applications to offer for a new rule: the running ones with a window, by name.
    func ruleCandidates() -> [(bundleID: String, name: String)] {
        let known = Set(appRules.map(\.bundleID))
        let own = Bundle.main.bundleIdentifier
        var candidates: [(bundleID: String, name: String)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != own, !known.contains(id) else { continue }
            candidates.append((bundleID: id, name: app.localizedName ?? id))
        }
        candidates.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return candidates
    }

    /// Another application (not running): chosen in the Applications folder.
    func chooseRuleApplication() -> (bundleID: String, name: String)? {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose an application")
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
        return (id, name)
    }
}

/// The rules for applications (a view of the mixer window).
@MainActor
struct AppRulesView: View {
    @Environment(RouterModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What MasterChain does with an application on its own: leave it out of MasterChain (it plays as without it), or put it into a mix as soon as it plays – with a saved chain, if you like. A rule acts once each time the application starts, so taking it out of the mix by hand sticks. Applications without a rule are handled as set under “Defaults for new …”.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DefaultChainsView()
            if model.appRules.isEmpty {
                Text("No rules yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List {
                    ForEach(Bindable(model).appRules) { $rule in
                        AppRuleRow(rule: $rule)
                    }
                    .onDelete { model.appRules.remove(atOffsets: $0) }
                }
                .listStyle(.inset)
            }
            HStack {
                Menu {
                    let candidates = model.ruleCandidates()
                    if candidates.isEmpty {
                        Text("No other running applications")
                    }
                    ForEach(candidates, id: \.bundleID) { app in
                        Button(app.name) { add(app) }
                    }
                    Divider()
                    Button("Other application…") {
                        if let app = model.chooseRuleApplication() {
                            add(app)
                        }
                    }
                } label: {
                    Label("Add a rule", systemImage: "plus")
                }
                .fixedSize()
                Spacer()
            }
        }
        .padding(14)
        .frame(minWidth: 620, minHeight: 260)
    }

    private func add(_ app: (bundleID: String, name: String)) {
        let action: AppRule.Action = model.inputMixes.first.map { .mix($0.id) } ?? .exclude
        model.appRules.append(AppRule(bundleID: app.bundleID, name: app.name, action: action))
    }
}

private struct AppRuleRow: View {
    @Environment(RouterModel.self) private var model
    @Binding var rule: AppRule

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $rule.enabled)
                .labelsHidden()
                .help("Rule on or off")
            Image(nsImage: icon)
                .resizable()
                .frame(width: 20, height: 20)
            Text(rule.name)
                .lineLimit(1)
                .frame(width: 140, alignment: .leading)
                .help(rule.bundleID)
            Picker("", selection: $rule.action) {
                Text("Leave out of MasterChain").tag(AppRule.Action.exclude)
                Divider()
                ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                    Text(String(localized: "Into “\(model.mixName(index))”")).tag(AppRule.Action.mix(mix.id))
                }
                // A mix that was deleted meanwhile.
                if case let .mix(id) = rule.action, !model.inputMixes.contains(where: { $0.id == id }) {
                    Text("– mix deleted –").tag(rule.action)
                }
            }
            .labelsHidden()
            .frame(width: 240)
            Picker("", selection: Binding(get: { rule.chain ?? "" }, set: { rule.chain = $0.isEmpty ? nil : $0 })) {
                Text("Its own chain").tag("")
                ForEach(model.savedChains(), id: \.url) { chain in
                    Text(chain.name).tag(chain.url.lastPathComponent)
                }
            }
            .labelsHidden()
            .frame(width: 160)
            .disabled(rule.action == .exclude)
            .help("A saved chain the application gets in the mix (when its chain is still empty)")
            Spacer(minLength: 0)
            Button(role: .destructive) {
                // The ID first: `rule` reads the rules (a binding into them) while they change.
                let id = rule.id
                model.appRules.removeAll { $0.id == id }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete the rule")
        }
    }

    private var icon: NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
}

/// The saved chains a new mix and a new output (its chain and its post-fader chain) get.
@MainActor
struct DefaultChainsView: View {
    @Environment(RouterModel.self) private var model
    /// Mirrors the stored choices (not observed).
    @State private var chains: [String: String] = [:]
    /// The chain for applications without a rule (mirrors `model.newAppChain`, not observed).
    @State private var otherAppsChain = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Defaults for new …", systemImage: "square.stack.3d.up")
                .fontWeight(.semibold)
            // Applications without a rule of their own (the same as the matrix's “New
            // applications” row and the audio settings).
            HStack(spacing: 10) {
                Text("New applications").frame(width: 180, alignment: .leading)
                NewAppMixesMenu(prefix: String(localized: "Into"))
                    .frame(width: 200, alignment: .leading)
                Picker("Chain", selection: Binding(get: { otherAppsChain }, set: { chain in
                    otherAppsChain = chain
                    model.newAppChain = chain.isEmpty ? nil : chain
                })) {
                    Text("Its own chain").tag("")
                    ForEach(model.savedChains(), id: \.url) { chain in
                        Text(chain.name).tag(chain.url.lastPathComponent)
                    }
                }
                .frame(width: 200)
                .help("A saved chain each of these applications gets in its mixes (when its chain is still empty)")
                Spacer()
            }
            HStack(spacing: 10) {
                Color.clear.frame(width: 180, height: 1)
                StereoMixCapturePicker(title: Text("Captured from"))
                    .frame(width: 410)
                Spacer()
            }
            Divider()
            HStack(spacing: 10) {
                Text("New mix").frame(width: 180, alignment: .leading)
                picker("mix", title: "Chain")
                Spacer()
            }
            Divider()
            HStack(spacing: 10) {
                Text("New output").frame(width: 180, alignment: .leading)
                picker("pre", title: "Pre")
                picker("post", title: "Post")
                Picker("Limiter", selection: Binding(get: { chains["limit"] ?? "" }, set: { value in
                    chains["limit"] = value.isEmpty ? nil : value
                    model.setDefaultChain(value.isEmpty ? nil : value, for: "limit")
                })) {
                    Text("Off").tag("")
                    ForEach(LimiterMenu.ceilings, id: \.self) { db in
                        Text(String(format: "%.1f dBFS", db)).tag(String(db))
                    }
                }
                .frame(width: 170)
                .help("The brickwall limiter a new output gets")
                Spacer()
            }
            HStack(spacing: 10) {
                Text("New output in the menu bar").frame(width: 180, alignment: .leading)
                Picker("Shows", selection: binding("menuShow", default: "both")) {
                    Text("Pre and post").tag("both")
                    Text("Pre").tag("pre")
                    Text("Post").tag("post")
                    Text("Nothing").tag("none")
                }
                .frame(width: 200)
                .help("Which of a new output's chains the menu bar's effects show")
                Picker("View", selection: binding("menuView", default: "")) {
                    Text("As before").tag("")
                    ForEach(MenuEffectsMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .frame(width: 200)
                .help("How the menu bar's effects show a new output: compact, as a list, or one plugin at a time")
                Spacer()
            }
        }
        .help("A saved chain a mix gets when it is made, and an output (its chain and its post-fader chain) when it is there for the first time")
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        .onAppear {
            chains = model.defaultChains
            otherAppsChain = model.newAppChain ?? ""
        }
        // A scene brought others.
        .onChange(of: model.mixerState.outputDefaultChainsVersion) { chains = model.defaultChains }
    }

    /// A stored choice ("" or the default: none stored).
    private func binding(_ key: String, default value: String) -> Binding<String> {
        Binding(get: { chains[key] ?? value }, set: { new in
            let stored = new == value ? nil : new
            chains[key] = stored
            model.setDefaultChain(stored, for: key)
        })
    }

    private func picker(_ key: String, title: LocalizedStringKey) -> some View {
        Picker(title, selection: Binding(get: { chains[key] ?? "" }, set: { chain in
            chains[key] = chain.isEmpty ? nil : chain
            model.setDefaultChain(chain.isEmpty ? nil : chain, for: key)
        })) {
            Text("None").tag("")
            ForEach(model.savedChains(), id: \.url) { chain in
                Text(chain.name).tag(chain.url.lastPathComponent)
            }
        }
        .frame(width: 200)
    }
}
