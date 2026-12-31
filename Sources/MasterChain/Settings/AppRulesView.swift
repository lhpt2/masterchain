import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var stored = NewItemDefaults()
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
                chainPicker("Chain", \.mixChain)
                Spacer()
            }
            Divider()
            HStack(spacing: 10) {
                Text("New output").frame(width: 180, alignment: .leading)
                chainPicker("Pre", \.outputChain)
                chainPicker("Post", \.outputPostChain)
                Picker("Limiter", selection: binding(\.limitDB)) {
                    Text("Off").tag(Double?.none)
                    ForEach(LimiterMenu.ceilings, id: \.self) { db in
                        Text(String(format: "%.1f dBFS", db)).tag(Double?.some(db))
                    }
                }
                .frame(width: 170)
                .help("The brickwall limiter a new output gets")
                Spacer()
            }
            HStack(spacing: 10) {
                Text("New output in the menu bar").frame(width: 180, alignment: .leading)
                Picker("Shows", selection: binding(\.menuShows)) {
                    Text("Pre and post").tag(NewItemDefaults.MenuShows.both)
                    Text("Pre").tag(NewItemDefaults.MenuShows.pre)
                    Text("Post").tag(NewItemDefaults.MenuShows.post)
                    Text("Nothing").tag(NewItemDefaults.MenuShows.none)
                }
                .frame(width: 200)
                .help("Which of a new output's chains the menu bar's effects show")
                Picker("View", selection: binding(\.menuView)) {
                    Text("As before").tag(MenuEffectsMode?.none)
                    ForEach(MenuEffectsMode.allCases) { mode in
                        Text(mode.label).tag(MenuEffectsMode?.some(mode))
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
            stored = model.newItemDefaults
            otherAppsChain = model.newAppChain ?? ""
        }
        // A scene brought others.
        .onChange(of: model.mixerState.outputDefaultChainsVersion) { stored = model.newItemDefaults }
    }

    /// One of the choices, stored as soon as it changes.
    private func binding<Value>(_ choice: WritableKeyPath<NewItemDefaults, Value>) -> Binding<Value> {
        Binding(get: { stored[keyPath: choice] }, set: { value in
            stored[keyPath: choice] = value
            model.newItemDefaults = stored
        })
    }

    /// A saved chain, or none.
    private func chainPicker(_ title: LocalizedStringKey, _ choice: WritableKeyPath<NewItemDefaults, String?>) -> some View {
        Picker(title, selection: binding(choice)) {
            Text("None").tag(String?.none)
            ForEach(model.savedChains(), id: \.url) { chain in
                Text(chain.name).tag(String?.some(chain.url.lastPathComponent))
            }
        }
        .frame(width: 200)
    }
}
