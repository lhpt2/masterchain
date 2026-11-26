import Combine
import AppKit
import MasterChainCore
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

    func windowWillClose(_ notification: Notification) {
        showInDock(false)
    }

    var isVisible: Bool { window?.isVisible ?? false }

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
        if let id = model.addEQ(to: pair) { selection.slotID = id }
        #else
        selection.jsfxBrowser = .add
        #endif
    }

    func show(pair: Int?, slot: UUID?) {
        if let pair { selection.pair = pair }
        if let slot { selection.slotID = slot }
        if window == nil {
            let view = EffectsEditorView(selection: selection).environmentObject(model)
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
            // Gain staging in the title bar, like the rack and plugin windows.
            let bar = NSHostingView(rootView: EffectsTitleBarAccessory().environmentObject(model))
            bar.frame.size = bar.fittingSize
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = bar
            accessory.layoutAttribute = .trailing
            window.addTitlebarAccessoryViewController(accessory)
            self.window = window
            // Tinted in the color of the selected pair (when color coding is on).
            for publisher in [model.objectWillChange.eraseToAnyPublisher(), selection.objectWillChange.eraseToAnyPublisher()] {
                tintObservers.append(publisher.sink { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateTint() } }
                })
            }
            updateTint()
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

/// Effects window title bar: the gain staging toggle (same button as in the rack).
private struct EffectsTitleBarAccessory: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        Toggle(isOn: $model.showGainStaging) {
            Image(systemName: "gauge.with.needle")
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .help("Show input/output gain and level meters for each effect")
        .padding(.horizontal, 8)
        .frame(height: 28)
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
        case .add: return "add"
        case .replace(let slotID): return slotID.uuidString
        }
    }
}

/// Chain editor for one output pair, plus the settings of the selected effect.
struct EffectsEditorView: View {
    @EnvironmentObject private var model: RouterModel
    @ObservedObject var selection: EffectsSelection

    private var chain: [EffectSlot] { model.chain(for: selection.pair) }
    private var selectedSlot: EffectSlot? { chain.first { $0.id == selection.slotID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.pairCount == 0 {
                Text("Select an output device first.")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                pairPicker
                // Like REAPER's FX window: the chain on the left, the selected effect on the right.
                HStack(alignment: .top, spacing: 0) {
                    sidebar
                        .frame(width: 260)
                        .frame(maxHeight: .infinity, alignment: .top)
                    Divider()
                    // The detail's size goes to the plugin graphics, which scale with the window.
                    // Its width leaves room for a scroll bar, so one appearing can't shrink the
                    // graphics (and make itself disappear again, in a loop).
                    GeometryReader { geo in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) { detail }
                                .padding(.leading, 16)
                                .padding(.trailing, 4)
                                .frame(width: max(geo.size.width - ScrollBar.reserve, 200), alignment: .topLeading)
                        }
                        .environment(\.effectsDetailHeight, geo.size.height)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: fixSelection)
        .onChange(of: selection.pair) { fixSelection() }
        .onChange(of: model.pairEffects) { fixSelection() }
        .onChange(of: model.inputMixes.map(\.sources)) { fixSelection() }
        .onChange(of: model.inputMixes.map(\.id)) { fixSelection() }
        .onChange(of: model.routes) { fixSelection() }
        #if !MINIMAL
        .sheet(item: $selection.jsfxBrowser) { mode in
            PluginBrowser(mode: mode) { choice in
                pick(choice, mode: mode)
            } onCancel: {
                selection.jsfxBrowser = nil
            }
            .environmentObject(model)
        }
        #endif
    }

    #if !MINIMAL
    private func pick(_ choice: PluginChoice, mode: JSFXBrowserMode) {
        selection.jsfxBrowser = nil
        let pair = selection.pair
        switch (mode, choice) {
        case (.add, .eq):
            if let id = model.addEQ(to: pair) { selection.slotID = id }
        case (.add, .jsfx(let path)):
            if let id = model.addJSFX(path: path, to: pair) { selection.slotID = id }
        case (.add, .audioUnit(let component)):
            #if AUDIO_UNITS
            if let id = model.addAudioUnit(component, to: pair) { selection.slotID = id }
            #else
            _ = component
            #endif
        case (.replace(let slotID), .eq):
            model.replaceWithEQ(slotID, in: pair)
        case (.replace(let slotID), .jsfx(let path)):
            model.replaceJSFX(slotID, in: pair, path: path)
        case (.replace(let slotID), .audioUnit(let component)):
            #if AUDIO_UNITS
            model.replaceWithAudioUnit(slotID, in: pair, component: component)
            #else
            _ = (slotID, component)
            #endif
        case (.add, .clap(let id, let name)):
            #if CLAP
            if let slotID = model.addCLAP(id: id, name: name, to: pair) { selection.slotID = slotID }
            #else
            _ = (id, name)
            #endif
        case (.replace(let slotID), .clap(let id, let name)):
            #if CLAP
            model.replaceWithCLAP(slotID, in: pair, id: id, name: name)
            #else
            _ = (slotID, id, name)
            #endif
        }
    }
    #endif

    /// The effect list's context menu (on its empty space): add an effect.
    @ViewBuilder
    private var addEffectMenu: some View {
        Button("Add effect…") { addEffect() }
            .disabled(chain.count >= EffectChain.maxSlotsPerPair)
        #if !MINIMAL
        Button("Add 10-band EQ") {
            if let id = model.addEQ(to: selection.pair) { selection.slotID = id }
        }
        .disabled(chain.count >= EffectChain.maxSlotsPerPair)
        #endif
    }

    /// Add an effect: the plugin browser, or – in the Minimal version, which has only the EQ –
    /// a 10-band EQ right away.
    private func addEffect() {
        guard chain.count < EffectChain.maxSlotsPerPair else { return }
        #if MINIMAL
        if let id = model.addEQ(to: selection.pair) { selection.slotID = id }
        #else
        selection.jsfxBrowser = .add
        #endif
    }

    private func fixSelection() {
        let active = model.editorPairs
        if !active.contains(selection.pair), let first = active.first { selection.pair = first }
        if selectedSlot == nil { selection.slotID = chain.first?.id }
    }

    // MARK: Pair and chain

    private var pairPicker: some View {
        HStack {
            Picker("Output pair", selection: $selection.pair) {
                ForEach(model.chainPairs, id: \.self) { pair in
                    Text(model.pairLabel(pair)).tag(pair)
                }
            }
            .pickerStyle(.segmented)
            // The input mixer's sources (applications, inputs) with their chains.
            if !model.mixSources.isEmpty {
                let current = model.sourceIndex(ofChain: selection.pair)
                Menu {
                    ForEach(model.mixSources.indices, id: \.self) { index in
                        Button {
                            selection.pair = model.sourceChain(index)
                        } label: {
                            let title = model.pairLabel(model.sourceChain(index))
                            if current == index { Label(title, systemImage: "checkmark") } else { Text(title) }
                        }
                    }
                } label: {
                    Label(current.map { model.pairLabel(model.sourceChain($0)) } ?? String(localized: "Mixer sources"),
                          systemImage: "slider.vertical.3")
                }
                .fixedSize()
                .help("Effect chains of the input mixer's sources")
            }
            // The mixes' own chains (on the sum of their sources), the stereo mix's.
            let currentMix = model.mix(ofChain: selection.pair)
            Menu {
                ForEach(model.mixChainIndices, id: \.self) { index in
                    Button {
                        selection.pair = index
                    } label: {
                        let title = model.pairLabel(index)
                        if selection.pair == index { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            } label: {
                Label(currentMix != nil ? model.pairLabel(selection.pair) : String(localized: "Mixes"),
                      systemImage: "square.stack.3d.up")
            }
            .fixedSize()
            .help("Effect chains of the mixes (on the sum of their sources, before their pan and fader) and of the stereo mix")
            PairColorDot(pair: selection.pair)
            AutoGainToggle(pair: selection.pair)
        }
    }

    /// The chain, top to bottom, with buttons to add, remove and reorder effects.
    private var sidebar: some View {
        let bypassed = model.isChainBypassed(selection.pair) && !chain.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ChainBypassToggle(pair: selection.pair)
                if bypassed {
                    Text("Chain – bypassed").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                } else {
                    Text("Chain").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                // The same toggle as in the title bar, next to the chain's menu.
                Toggle(isOn: $model.showGainStaging) {
                    Image(systemName: "gauge.with.needle")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Show input/output gain and level meters for each effect")
                ChainsMenu(pair: selection.pair)
            }

            GeometryReader { geo in
            ScrollView {
                VStack(spacing: 3) {
                    if chain.isEmpty {
                        Text("No effects on this pair.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    ForEach(Array(chain.enumerated()), id: \.element.id) { index, slot in
                        // Their own height: the list's extra space (it fills the window) goes
                        // below them, never into the rows.
                        slotRow(slot, index: index)
                            .fixedSize(horizontal: false, vertical: true)
                            // Dragged to another place (or chain, ⌘: duplicated); a drop on it
                            // puts the effect before it.
                            .modifier(EffectDragSource(pair: selection.pair, slot: slot, name: model.slotName(slot)))
                            .modifier(EffectDropTarget(pair: selection.pair, before: slot.id))
                    }
                    VStack {
                        if !chain.isEmpty && chain.count < EffectChain.maxSlotsPerPair {
                            // One click on it opens the browser (a double-click anywhere around).
                            Button { addEffect() } label: {
                                Label("Add an effect (or double-click here)", systemImage: "plus.circle.fill")
                                    .font(.callout)
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 8)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 6)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    // A drop below the effects: at the end.
                    .modifier(EffectDropTarget(pair: selection.pair, before: nil))
                }
                .padding(.trailing, 4)
                // At least as high as the list, so all of its empty space – below, between and
                // beside the effects – takes a double-click (the effects' rows take their own
                // clicks, so this background only gets what falls next to them).
                .frame(minHeight: geo.size.height, alignment: .top)
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { addEffect() }
                        .contextMenu { addEffectMenu }
                )
            }
            }
            // A bypassed chain: the whole list tinted red (the effects keep their own settings).
            .padding(bypassed ? 4 : 0)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(bypassed ? 0.10 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(bypassed ? 0.7 : 0), lineWidth: 1.5))
            .help("Double-click the empty space to add an effect")

            Text("Signal flow: routing → effects (top to bottom) → volume")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 8) {
                // Like REAPER: one button, the browser lists every kind of effect.
                Button { addEffect() } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                .disabled(chain.count >= EffectChain.maxSlotsPerPair)
                .help("Add effect")

                Button { if let id = selection.slotID { model.removeSlot(id, from: selection.pair) } } label: {
                    Image(systemName: "minus")
                }
                .disabled(selectedSlot == nil)
                .help("Remove from chain")

                Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(selectedIndex.map { $0 == 0 } ?? true)
                    .help("Move up")
                Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(selectedIndex.map { $0 >= chain.count - 1 } ?? true)
                    .help("Move down")
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(.trailing, 12)
    }

    private var selectedIndex: Int? { chain.firstIndex { $0.id == selection.slotID } }

    private func move(by offset: Int) {
        if let id = selection.slotID { model.moveSlot(id, in: selection.pair, by: offset) }
    }

    private func slotRow(_ slot: EffectSlot, index: Int) -> some View {
        let pair = selection.pair
        let isSelected = slot.id == selection.slotID
        let failed = model.jsfxErrors[slot.id] != nil
        return HStack(spacing: 6) {
            PairColorBar(pair: pair)
            EffectPowerButton(pair: pair, slot: slot)

            Image(systemName: failed ? "exclamationmark.triangle.fill" : slot.eqProfileID != nil ? "slider.vertical.3" : "puzzlepiece.extension")
                .foregroundStyle(failed ? Color.orange : Color.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.slotName(slot))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.showGainStaging, !slot.bypassed {
                    EffectMeters(slotID: slot.id, compact: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5)
            .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear))
        .opacity(slot.bypassed ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { selection.slotID = slot.id }
        .contextMenu {
            Button("Move up") { model.moveSlot(slot.id, in: pair, by: -1) }
                .disabled(index == 0)
            Button("Move down") { model.moveSlot(slot.id, in: pair, by: 1) }
                .disabled(index == chain.count - 1)
            #if !MINIMAL
            EffectTransferMenus(slotID: slot.id, from: pair)
            #endif
            Divider()
            #if MINIMAL
            if slot.eqProfileID == nil {
                Button("Replace with 10-band EQ") { model.replaceWithEQ(slot.id, in: pair) }
                Divider()
            }
            #else
            #if CLAP && AUDIO_UNITS
            OtherFormatButton(slotID: slot.id)
            #endif
            Button("Replace…") {
                selection.slotID = slot.id
                selection.jsfxBrowser = .replace(slotID: slot.id)
            }
            Divider()
            #endif
            Button("Remove from chain") { model.removeSlot(slot.id, from: pair) }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        #if CLAP && AUDIO_UNITS
        // The same plugin in its other format: offered when this one couldn't be loaded (e.g. it
        // isn't installed here); what was taken over after a change.
        if let slot = selectedSlot {
            OtherFormatNotice(slotID: slot.id)
        }
        #endif
        if let slot = selectedSlot, model.showGainStaging {
            GainStagingStrip(slot: slot, pair: selection.pair)
            Divider()
        }
        if let slot = selectedSlot {
            switch slot.kind {
            case .eq(let profileID):
                HStack {
                    Text("10-band EQ").font(.headline)
                    Spacer()
                    if model.eqProfile(profileID) != nil {
                        EQPresetsMenu(profileID: profileID)
                    }
                    Button("Open in window") { model.openJSFXGraphics(slot.id) }
                        .help("Show the EQ curve in its own window, with gain staging and band controls on request")
                }
                if model.eqProfile(profileID) != nil {
                    EQProfileEditor(profileID: profileID)
                }
            case .jsfx(let path, let sliders):
                #if JSFX
                JSFXEditor(slotID: slot.id, pair: selection.pair, path: path, values: sliders) {
                    selection.jsfxBrowser = .replace(slotID: slot.id)
                }
                #else
                let _ = (path, sliders)
                Text("JSFX plugins aren't part of this version of MasterChain; audio passes through this effect unchanged.")
                    .foregroundStyle(.secondary)
                #endif
            case .audioUnit(let component, _):
                #if AUDIO_UNITS
                AUEditor(slotID: slot.id, component: component)
                #else
                Text("“\(component.name)” is an Audio Unit – they are part of the Full version of MasterChain; audio passes through this effect unchanged.")
                    .foregroundStyle(.secondary)
                #endif
            case .clap(let id, let name, _, _):
                #if CLAP
                CLAPEditor(slotID: slot.id, pluginID: id, name: name) {
                    selection.jsfxBrowser = .replace(slotID: slot.id)
                }
                #else
                let _ = id
                Text("“\(name)” is a CLAP effect – they are part of the Full version of MasterChain; audio passes through this effect unchanged.")
                    .foregroundStyle(.secondary)
                #endif
            }
        } else {
            Text("Select an effect to edit it.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }
}

/// Saved chains, like REAPER's FX chains: save, load (replace or append), delete.
struct ChainsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let pair: Int
    var compact = false

    var body: some View {
        let saved = model.savedChains()
        return Menu {
            Button("Save chain…") { model.saveChain(of: pair) }
                .disabled(model.chain(for: pair).isEmpty)
            Divider()
            if saved.isEmpty {
                Text("No saved chains")
            } else {
                Section("Load (replaces the chain)") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.loadChain(item.url, into: pair, append: false) }
                    }
                }
                Menu("Append to the chain") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.loadChain(item.url, into: pair, append: true) }
                    }
                }
                Menu("Delete") {
                    ForEach(saved, id: \.url) { item in
                        Button(item.name) { model.deleteChain(item.url) }
                    }
                }
            }
            Divider()
            // What this pair starts with when the app launches.
            Menu {
                Button {
                    model.setStartupChain(nil, for: pair)
                } label: {
                    if model.startupChain(for: pair) == nil {
                        Label("Restore last state", systemImage: "checkmark")
                    } else {
                        Text("Restore last state")
                    }
                }
                if !saved.isEmpty {
                    Section("Load a saved chain with all its settings") {
                        ForEach(saved, id: \.url) { item in
                            Button {
                                model.setStartupChain(item.url.lastPathComponent, for: pair)
                            } label: {
                                if model.startupChain(for: pair) == item.url.lastPathComponent {
                                    Label(item.name, systemImage: "checkmark")
                                } else {
                                    Text(item.name)
                                }
                            }
                        }
                    }
                }
            } label: {
                if let name = model.startupChainName(for: pair) {
                    Text("At launch: \(name)")
                } else {
                    Text("At launch: last state")
                }
            }
            Divider()
            Toggle("Save FX window positions with the chain", isOn: $model.saveWindowsWithChains)
            Toggle("Restore FX window positions when loading", isOn: $model.restoreWindowsWithChains)
            #if !MINIMAL
            Toggle("Save and restore the rack window and plugin sizes in the rack", isOn: $model.rackWindowsWithChains)
            #endif
            Divider()
            Button("Show chains folder") { model.revealChainsFolder() }
        } label: {
            if compact { Image(systemName: "square.stack.3d.up") } else { Text("Chains") }
        }
        .fixedSize()
        .help("Save or load effect chains")
    }
}


/// Presets of the 10-band EQ, like the JSFX plugins' menu (same RPL format): the built-in
/// curves as factory presets, your own, save and delete.
struct EQPresetsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    var compact = false

    var body: some View {
        let presets = model.eqPresets()
        return Menu {
            if !presets.user.isEmpty {
                Section("Your presets") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.applyEQPreset(preset, to: profileID) }
                    }
                }
            }
            Section("Factory presets") {
                ForEach(presets.factory) { preset in
                    Button(preset.name) { model.applyEQPreset(preset, to: profileID) }
                }
            }
            Divider()
            Button("Save preset…") { model.saveEQPreset(from: profileID) }
            if !presets.user.isEmpty {
                Menu("Delete preset") {
                    ForEach(presets.user) { preset in
                        Button(preset.name) { model.deleteEQPreset(preset) }
                    }
                }
            }
            Button("Reset all Q values") {
                model.updateEQProfile(profileID) { $0.qs = GraphicEQ.defaultQs }
            }
            Divider()
            Button("Show presets folder") { model.revealJSFXPresetsFolder() }
        } label: {
            if compact { Image(systemName: "list.bullet.rectangle") } else { Text("Presets") }
        }
        .fixedSize()
        .help("Presets")
    }
}

extension EQCurve {
    var localizedName: String {
        switch self {
        case .flat: String(localized: "Flat")
        case .bassBoost: String(localized: "Bass boost")
        case .trebleBoost: String(localized: "Treble boost")
        case .loudness: String(localized: "Loudness")
        case .vocal: String(localized: "Vocal")
        case .bassCut: String(localized: "Bass cut")
        }
    }
}

/// The bands of an EQ profile (gain fader and Q knob each) and the preamp.
/// Used in the effects editor and, `compact`, in the rack.
struct EQBandControls: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    var compact = false

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: compact ? 8 : 14) {
                bandSliders(profile)
                preamp(profile)
                    .controlSize(compact ? .small : .regular)
            }
        }
    }

    private func bandSliders(_ profile: EQProfile) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<GraphicEQ.bandCount, id: \.self) { band in
                VStack(spacing: compact ? 3 : 6) {
                    Text(dbText(profile.gains[band]))
                        .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                        .foregroundStyle(.secondary)
                        // Double-click the value to reset the band.
                        .onTapGesture(count: 2) {
                            model.updateEQProfile(profile.id) { $0.gains[band] = 0 }
                        }
                        .help("Double-click to reset")
                    VerticalSlider(value: Binding(
                        get: { profile.gains[band] },
                        set: { value in
                            // Snap to 0.5 dB, and to exactly 0 near the middle.
                            let snapped = abs(value) < 0.25 ? 0 : (value * 2).rounded() / 2
                            model.updateEQProfile(profile.id) { $0.gains[band] = snapped }
                        }
                    ), range: GraphicEQ.gainRange, tickMarks: 9)
                    .frame(width: compact ? 22 : 28, height: compact ? 90 : 160)
                    Text(frequencyText(GraphicEQ.frequencies[band]))
                        .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                    Knob(value: Binding(
                        get: { profile.qs[band] },
                        set: { q in
                            let rounded = (q * 100).rounded() / 100
                            model.updateEQProfile(profile.id) { $0.qs[band] = GraphicEQ.clampQ(rounded) }
                        }
                    ), range: GraphicEQ.qRange, defaultValue: GraphicEQ.q, logarithmic: true)
                    .help(qHelp(profile.qs[band]))
                    Text(String(format: "Q %.2f", profile.qs[band]))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func preamp(_ profile: EQProfile) -> some View {
        HStack {
            Text("Preamp").font(compact ? .caption : .body)
            Slider(value: Binding(
                get: { profile.preamp },
                set: { value in model.updateEQProfile(profile.id) { $0.preamp = (value * 2).rounded() / 2 } }
            ), in: GraphicEQ.gainRange)
            Text(dbText(profile.preamp))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: compact ? 52 : 60, alignment: .trailing)
                .font(compact ? .caption : .body)
            Button("Reset") {
                model.updateEQProfile(profile.id) {
                    $0.gains = EQCurve.flat.gains
                    $0.qs = GraphicEQ.defaultQs
                    $0.preamp = 0
                }
            }
        }
    }

    private func qHelp(_ q: Double) -> String {
        let octaves = String(format: "%.2f", GraphicEQ.bandwidthInOctaves(q: q))
        return String(localized: "Q (filter width): drag up for narrower, down for wider. Bandwidth \(octaves) octaves. Double-click to reset.")
    }

    private func dbText(_ db: Double) -> String {
        db == 0 ? "0 dB" : String(format: "%+.1f dB", db)
    }

    private func frequencyText(_ f: Double) -> String {
        f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
    }
}

/// Editor for one EQ's settings: curve, band sliders, preamp.
struct EQProfileEditor: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID
    /// Height of the EQ curve in the effects window.
    @AppStorage("effectsWindowCurveHeight") private var curveHeight: Double = 110

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 2) {
                    EQCurveView(profile: profile)
                        .frame(height: curveHeight)
                    HeightResizeBar(height: $curveHeight, range: 60...600, defaultHeight: 110)
                }
                EQBandControls(profileID: profile.id)
            }
        }
    }

}

/// Native vertical slider (`NSSlider` with `isVertical`). SwiftUI's `Slider` can't be
/// vertical, and a rotated one renders unreliably on macOS (e.g. without a knob).
struct VerticalSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Number of tick marks along the track (0 = none).
    var tickMarks = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.numberOfTickMarks = tickMarks
        slider.tickMarkPosition = .trailing
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if slider.doubleValue != value { slider.doubleValue = value }
    }

    final class Coordinator: NSObject {
        var parent: VerticalSlider
        init(_ parent: VerticalSlider) { self.parent = parent }

        @objc func changed(_ sender: NSSlider) {
            parent.value = sender.doubleValue
        }
    }
}

/// Small rotary knob: drag up/down to change the value, double-click to reset it.
/// With `logarithmic`, equal drag distances change the value by equal ratios (good for Q).
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var logarithmic = false

    @State private var dragStart: Double?

    var body: some View {
        let t = normalized(value)
        ZStack {
            Circle().fill(Color.secondary.opacity(0.15))
            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1)
            // Value arc over 270°, starting bottom left.
            Circle()
                .trim(from: 0, to: 0.75 * t)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(1.5)
            Capsule()
                .fill(Color.primary)
                .frame(width: 2, height: 7)
                .offset(y: -6)
                .rotationEffect(.degrees(-135 + 270 * t))
        }
        .frame(width: 26, height: 26)
        .contentShape(Circle())
        .onTapGesture(count: 2) { value = defaultValue }
        // The scroll wheel (or two fingers) turns it: up = more; ⌥ for fine steps.
        .overlay(ScrollWheelCatcher { delta in
            let step = NSEvent.modifierFlags.contains(.option) ? 1500.0 : 300.0
            value = denormalized(min(max(normalized(value) + Double(delta) / step, 0), 1))
        })
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = dragStart ?? t
                    dragStart = start
                    // 150 points of vertical drag cover the whole range.
                    value = denormalized(min(max(start - drag.translation.height / 150, 0), 1))
                }
                .onEnded { _ in dragStart = nil }
        )
    }

    private func normalized(_ v: Double) -> Double {
        let v = min(max(v, range.lowerBound), range.upperBound)
        if logarithmic {
            return log(v / range.lowerBound) / log(range.upperBound / range.lowerBound)
        }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func denormalized(_ t: Double) -> Double {
        if logarithmic {
            return range.lowerBound * pow(range.upperBound / range.lowerBound, t)
        }
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}

/// Frequency response of a profile, 20 Hz – 20 kHz on a log scale, ±12 dB.
struct EQCurveView: View {
    let profile: EQProfile
    private let sampleRate = 48_000.0
    /// On glass windows the curve keeps a solid backing, so it stays readable on any background.
    @AppStorage(WindowGlass.defaultsKey) private var glass = false

    var body: some View {
        Canvas { context, size in
            let range = GraphicEQ.gainRange.upperBound
            func y(_ db: Double) -> CGFloat { size.height * (0.5 - db / (2 * range)) }
            func x(_ f: Double) -> CGFloat { size.width * log10(f / 20) / log10(20_000 / 20) }

            // Grid: 0 dB and ±6 dB lines, band frequencies.
            for db in [-6.0, 0, 6] {
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y(db)))
                line.addLine(to: CGPoint(x: size.width, y: y(db)))
                context.stroke(line, with: .color(.secondary.opacity(db == 0 ? 0.5 : 0.2)), lineWidth: 1)
            }
            for f in GraphicEQ.frequencies {
                var line = Path()
                line.move(to: CGPoint(x: x(f), y: 0))
                line.addLine(to: CGPoint(x: x(f), y: size.height))
                context.stroke(line, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
            }

            // Response curve (including preamp).
            let sections = GraphicEQ.sections(gains: profile.gains, qs: profile.qs, sampleRate: sampleRate)
            var curve = Path()
            let steps = 200
            for i in 0...steps {
                let f = 20 * pow(1000, Double(i) / Double(steps))
                let db = GraphicEQ.magnitudeDB(sections, at: f, sampleRate: sampleRate) + profile.preamp
                let point = CGPoint(x: x(f), y: y(min(max(db, -range), range)))
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .background {
            if glass { RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor).opacity(0.92)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// A thin grip below a view: drag up or down to change the view's height, double-click to
/// reset it.
struct HeightResizeBar: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    let defaultHeight: Double
    @State private var startHeight: Double?

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.35))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 10)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { height = defaultHeight }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = startHeight ?? height
                        startHeight = start
                        height = min(max(start + drag.translation.height, range.lowerBound), range.upperBound).rounded()
                    }
                    .onEnded { _ in startHeight = nil }
            )
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .help(Text("Drag to change the height, double-click for the default height"))
    }
}

private struct EffectsDetailHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 400
}

extension EnvironmentValues {
    /// Height of the effects window's detail area (see `JSFXEditor`).
    var effectsDetailHeight: CGFloat {
        get { self[EffectsDetailHeightKey.self] }
        set { self[EffectsDetailHeightKey.self] = newValue }
    }
}

/// Dragging effects between places and chains (mixer strips, the effects window): the text
/// "masterchain-effect:<chain>:<slot ID>".
enum EffectDrag {
    static let prefix = "masterchain-effect:"

    static func text(pair: Int, slot: UUID) -> String { "\(prefix)\(pair):\(slot.uuidString)" }

    static func decode(_ text: String) -> (pair: Int, slot: UUID)? {
        guard text.hasPrefix(prefix) else { return nil }
        let parts = text.dropFirst(prefix.count).split(separator: ":")
        guard parts.count == 2, let pair = Int(parts[0]), let slot = UUID(uuidString: String(parts[1])) else { return nil }
        return (pair, slot)
    }

    /// Dropped onto chain `pair`, before `before` (nil: at the end): moved, or duplicated with
    /// ⌘ held. False if it was no effect.
    @MainActor
    static func drop(_ items: [String], on pair: Int, before: UUID?, model: RouterModel) -> Bool {
        guard let dragged = items.lazy.compactMap(decode).first else { return false }
        let copy = NSEvent.modifierFlags.contains(.command)
        model.transferSlot(dragged.slot, from: dragged.pair, to: pair, before: before, copy: copy)
        return true
    }
}

/// An effect's entry that can be dragged (when it belongs to a chain).
struct EffectDragSource: ViewModifier {
    let pair: Int?
    let slot: EffectSlot
    let name: String

    func body(content: Content) -> some View {
        if let pair {
            content.draggable(EffectDrag.text(pair: pair, slot: slot.id)) {
                Label(name, systemImage: "waveform")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.25)))
            }
        } else {
            content
        }
    }
}

/// Where a dragged effect can be dropped: before an effect, or at a chain's end; a line shows
/// where it goes.
struct EffectDropTarget: ViewModifier {
    @EnvironmentObject private var model: RouterModel
    let pair: Int?
    let before: UUID?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let pair {
            content
                .overlay(alignment: before == nil ? .bottom : .top) {
                    if targeted {
                        Capsule().fill(Color.accentColor).frame(height: 3).offset(y: before == nil ? 0 : -2)
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: String.self) { items, _ in
                    EffectDrag.drop(items, on: pair, before: before, model: model)
                } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

/// Takes scroll wheel and trackpad scrolling over a control (SwiftUI has no gesture for it): the
/// distance scrolled up (in points, positive = up, whatever the "natural scrolling" setting);
/// other events go through to the views below.
struct ScrollWheelCatcher: NSViewRepresentable {
    let action: (CGFloat) -> Void

    final class CatcherView: NSView {
        var action: (CGFloat) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only take the event while it is scrolling (clicks and drags reach the control).
            guard NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            var delta = event.scrollingDeltaY
            // A mouse wheel moves in lines: about as far as a short trackpad swipe.
            if !event.hasPreciseScrollingDeltas { delta *= 8 }
            // "Natural scrolling" inverts the sign: up stays up.
            if event.isDirectionInvertedFromDevice { delta = -delta }
            if delta != 0 { action(delta) }
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.action = action
    }
}

/// "Move to ▸" and "Duplicate to ▸" for an effect: every chain there is – the outputs', the
/// sources', the mixes', the stereo mix's (at its end).
struct EffectTransferMenus: View {
    @EnvironmentObject private var model: RouterModel
    let slotID: UUID
    /// The chain it is in.
    let from: Int

    var body: some View {
        Menu("Move to") { targets(copy: false) }
        Menu("Duplicate to") { targets(copy: true) }
    }

    @ViewBuilder
    private func targets(copy: Bool) -> some View {
        let chains = allChains
        ForEach(Array(chains.enumerated()), id: \.offset) { _, entry in
            if entry.index < 0 {
                Divider()
            } else {
                Button(entry.name) { model.transferSlot(slotID, from: from, to: entry.index, before: nil, copy: copy) }
                    .disabled(!copy && entry.index == from)
            }
        }
    }

    /// The chains, grouped (a negative index: a divider between the groups).
    private var allChains: [(index: Int, name: String)] {
        var list: [(Int, String)] = model.chainPairs.map { ($0, String(localized: "Outputs \(model.pairLabel($0))")) }
        let sources = model.mixSources.compactMap { source in
            model.chainIndex(ofSourceChain: source.chainKey).map { ($0, model.sourceName(source.kind)) }
        }
        if !sources.isEmpty { list.append((-1, "")); list += sources }
        let mixes = model.inputMixes.enumerated().compactMap { index, mix in
            model.mixChain(of: mix.id).map { ($0, model.mixName(index)) }
        }
        list.append((-2, ""))
        list += mixes
        list.append((RouterModel.stereoMixChain, String(localized: "Stereo mix")))
        return list
    }
}
