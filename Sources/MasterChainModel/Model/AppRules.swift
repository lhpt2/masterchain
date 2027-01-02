import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    /// The rules' applications left out of the stereo mix (the enabled "exclude" rules).
    package var excludedByRules: Set<String> {
        appRules.excluded
    }

    /// Main thread, every few seconds and when applications start: an application a "mix" rule
    /// names that plays now (and isn't in a mix) goes into its mix, with the rule's chain – once
    /// per launch of it, so taking it out by hand sticks until it starts again.
    package func applyAppRules() {
        let rules = appRules.filter { $0.mix != nil }
        guard !rules.isEmpty else { return }
        let processes = CA.audioProcesses()
        for rule in rules {
            // Plays first (Core Audio, already read), then the application by its bundle ID: asking
            // each running application for its ID cost a Launch Services round trip apiece.
            guard !CA.processObjects(ofApp: rule.bundleID, in: processes).isEmpty,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: rule.bundleID).first else { continue }
            let launch = "\(rule.bundleID)#\(app.processIdentifier)"
            guard !appliedRuleLaunches.contains(launch) else { continue }
            appliedRuleLaunches.insert(launch)
            let key = "app:\(rule.bundleID)"
            guard let mixID = rule.mixToJoin(in: inputMixes) else { continue }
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
    package func startAppRules() {
        router.setExcludedApps(excludedByRules)
        appRulesTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyAppRules()
                self?.routeNewApps()
            }
        }
    }

    /// The rules changed: saved, the exclusions to the stereo mix right away.
    package func appRulesChanged() {
        if let data = try? JSONEncoder().encode(appRules) {
            defaults.set(data, forKey: Keys.appRules)
        }
        router.setExcludedApps(excludedByRules)
        applyAppRules()
    }

    package static func loadAppRules() -> [AppRule] {
        guard let data = Stored.defaults.data(forKey: Keys.appRules),
              let rules = try? JSONDecoder().decode([AppRule].self, from: data) else { return [] }
        return rules
    }

    /// The applications to offer for a new rule: the running ones with a window, by name.
    package func ruleCandidates() -> [(bundleID: String, name: String)] {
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
    package func chooseRuleApplication() -> (bundleID: String, name: String)? {
        guard let url = Dialogs.openFile(title: String(localized: "Choose an application"), types: ["app"],
                                         folder: URL(fileURLWithPath: "/Applications")),
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? url.deletingPathExtension().lastPathComponent
        return (id, name)
    }
}
