import AppKit
import Combine
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// Chain editor for one output pair, plus the settings of the selected effect.
struct EffectsEditorView: View {
    @Environment(RouterModel.self) private var model
    @ObservedObject var selection: EffectsSelection
    /// In the mixer window's tab: “+” opens the effects window (of its own) with the browser.
    var addsInWindow = false

    private var chain: [EffectSlot] {
        model.chain(for: selection.pair)
    }

    /// Interface, controls or both – the same for every plugin shown here.
    @AppStorage(Keys.effectsDetailMode) private var detailMode: RackInterfaceMode = .interface
    private var selectedSlot: EffectSlot? {
        chain.first { $0.id == selection.slotID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.pairCount == 0 {
                Text("Select an output device first.")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                pairPicker
                // Like REAPER's FX window: the chain on the left, the selected effect on the right.
                HStack(alignment: .top, spacing: 0) {
                    ChainEntityFader(chain: selection.pair)
                        .frame(maxHeight: .infinity)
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
                .environment(model)
            }
        #endif
    }

    #if !MINIMAL
        private func pick(_ choice: PluginChoice, mode: JSFXBrowserMode) {
            selection.jsfxBrowser = nil
            let pair = selection.pair
            switch (mode, choice) {
            case (.add, .eq):
                if let id = model.addEQ(to: pair) {
                    selection.slotID = id
                }
            case let (.add, .jsfx(path)):
                if let id = model.addJSFX(path: path, to: pair) {
                    selection.slotID = id
                }
            case let (.add, .audioUnit(component)):
                #if AUDIO_UNITS
                    if let id = model.addAudioUnit(component, to: pair) {
                        selection.slotID = id
                    }
                #else
                    _ = component
                #endif
            case let (.replace(slotID), .eq):
                model.replaceWithEQ(slotID, in: pair)
            case let (.replace(slotID), .jsfx(path)):
                model.replaceJSFX(slotID, in: pair, path: path)
            case let (.replace(slotID), .audioUnit(component)):
                #if AUDIO_UNITS
                    model.replaceWithAudioUnit(slotID, in: pair, component: component)
                #else
                    _ = (slotID, component)
                #endif
            case let (.add, .clap(id, name)):
                #if CLAP
                    if let slotID = model.addCLAP(id: id, name: name, to: pair) {
                        selection.slotID = slotID
                    }
                #else
                    _ = (id, name)
                #endif
            case let (.replace(slotID), .clap(id, name)):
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
                if let id = model.addEQ(to: selection.pair) {
                    selection.slotID = id
                }
            }
            .disabled(chain.count >= EffectChain.maxSlotsPerPair)
        #endif
    }

    /// Add an effect: the plugin browser, or – in the Minimal version, which has only the EQ –
    /// a 10-band EQ right away.
    private func addEffect() {
        guard chain.count < EffectChain.maxSlotsPerPair else { return }
        #if MINIMAL
            if let id = model.addEQ(to: selection.pair) {
                selection.slotID = id
            }
        #else
            if addsInWindow {
                model.addEffectWithBrowser(to: selection.pair)
            } else {
                selection.jsfxBrowser = .add
            }
        #endif
    }

    /// The browser to replace an effect: here, or in the effects window (from the mixer's tab).
    private func replace(_ slotID: UUID) {
        if addsInWindow {
            model.replaceEffectWithBrowser(slotID, in: selection.pair)
        } else {
            selection.jsfxBrowser = .replace(slotID: slotID)
        }
    }

    private func fixSelection() {
        let active = model.editorPairs
        if !active.contains(selection.pair), let first = active.first {
            selection.pair = first
        }
        if selectedSlot == nil {
            selection.slotID = chain.first?.id
        }
    }

    // MARK: Pair and chain

    /// Whose chain is shown – big, so it is always clear – and one menu to show another one:
    /// the outputs, the mixes, the input mixer's sources.
    private var pairPicker: some View {
        HStack(alignment: .center, spacing: 12) {
            chainIcon
                .frame(width: 26, height: 26)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(chainKind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    PairColorDot(pair: selection.pair)
                    Text(chainTitle)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ChainInputsMenu(chain: selection.pair)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            ChainLatencyBadge(chainIndex: selection.pair)
            AutoGainToggle(pair: selection.pair)
            // The outputs at one click (marked while one of them is shown) …
            Picker("Outputs", selection: $selection.pair) {
                ForEach(model.chainPairs, id: \.self) { pair in
                    // The numbers only; the name in the tooltip.
                    Text(model.pairLabel(pair)).tag(pair)
                        .help(Text(model.outputPairTitle(pair)))
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: CGFloat(max(model.chainPairs.count, 1)) * 64)
            .help("The output pairs' chains")
            // … the mixes' and sources' in a menu.
            chainMenu
        }
    }

    /// One menu for every chain there is, by kind.
    private var chainMenu: some View {
        Menu {
            if !model.mixChainIndices.isEmpty {
                Section("Mixes (on the sum of their sources)") {
                    ForEach(model.mixChainIndices, id: \.self) { index in
                        chainButton(index, title: model.entityLabel(index))
                    }
                }
            }
            let sources = model.mixSources.indices.filter { model.mixSources[$0].kind != .others }
            if !sources.isEmpty {
                Section("Mixer sources") {
                    ForEach(sources, id: \.self) { index in
                        let chain = model.sourceChain(index)
                        chainButton(chain, title: model.entityLabel(chain))
                    }
                }
            }
            Section("Post-fader (after the outputs' volume)") {
                ForEach(model.chainPairs, id: \.self) { pair in
                    let chain = model.postChain(pair)
                    chainButton(chain, title: model.entityLabel(chain))
                }
            }
            // Everything else (what plays in no mix of its own): not one source – apart, last.
            if let others = model.mixSources.firstIndex(where: { $0.kind == .others }) {
                Divider()
                let chain = model.sourceChain(others)
                chainButton(chain, title: model.entityLabel(chain))
                    .help(Text(RouterModel.everythingElseHelp))
            }
        } label: {
            Label("Mixes, sources & post-fader", systemImage: "square.stack.3d.up")
        }
        .fixedSize()
        .help("Show a mix's effect chain, a mixer source's or an output's post-fader chain")
    }

    private func chainButton(_ chain: Int, title: String) -> some View {
        Button {
            selection.pair = chain
        } label: {
            if selection.pair == chain {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    /// What the shown chain belongs to.
    private var chainKind: String {
        if let index = model.sourceIndex(ofChain: selection.pair) {
            if model.mixSources[index].kind == .others {
                return String(localized: "Effect chain of everything else (what plays in no mix of its own)")
            }
            let mixes = model.mixNames(using: model.mixSources[index].chainKey)
            return mixes.isEmpty ? String(localized: "Effect chain of a mixer source")
                : String(localized: "Effect chain of a mixer source · in \(mixes)")
        }
        if model.mix(ofChain: selection.pair) != nil {
            return String(localized: "Effect chain of a mix (on the sum of its sources, before its pan and fader)")
        }
        return String(localized: "Effect chain of an output pair · Outputs \(model.numberedPairLabel(selection.pair))")
    }

    private var chainTitle: String {
        if model.sourceIndex(ofChain: selection.pair) != nil || model.mix(ofChain: selection.pair) != nil {
            return model.entityLabel(selection.pair)
        }
        return model.outputPairTitle(selection.pair)
    }

    @ViewBuilder
    private var chainIcon: some View {
        if let index = model.sourceIndex(ofChain: selection.pair) {
            SourceIcon(kind: model.mixSources[index].kind)
        } else if model.mix(ofChain: selection.pair) != nil {
            Image(systemName: "square.stack.3d.up").resizable().scaledToFit()
        } else {
            Image(systemName: "hifispeaker.2").resizable().scaledToFit()
        }
    }

    /// The sidebar's top line: bypass, "Chain", gain staging, Pre/Post, the chains menu.
    /// (Parts of `sidebar` of their own: in one piece it was the second slowest to compile.)
    /// (Its own property: inline, `Bindable(…).showGainStaging` was slow to type-check.)
    private var gainStagingBinding: Binding<Bool> {
        let effects: Bindable<EffectState> = Bindable(model.effectState)
        return effects.showGainStaging
    }

    private func sidebarHeader(bypassed: Bool) -> some View {
        HStack(spacing: 6) {
            ChainBypassToggle(pair: selection.pair)
            // One line (the Pre/Post switch beside it leaves less room): "Bypassed" alone,
            // shortened with "…" if still too narrow.
            Group {
                if bypassed {
                    Text("Bypassed").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                        .help("The whole chain is bypassed")
                } else {
                    Text("Chain").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(1)
            Spacer()
            // The same toggle as in the title bar, next to the chain's menu.
            Toggle(isOn: gainStagingBinding) {
                Image(systemName: "gauge.with.needle")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show input/output gain and level meters for each effect")
            PrePostToggle(chain: $selection.pair)
            ChainsMenu(pair: selection.pair)
        }
    }

    /// The chain's effects in the sidebar, with the source's input gain and the add button.
    private var chainList: some View {
        VStack(spacing: 3) {
            // A source's input gain: the chain's first entry, always there (not
            // moved, removed or bypassed).
            if let source = model.sourceIndex(ofChain: selection.pair) {
                SourceInputGain(chainKey: model.mixSources[source].chainKey)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
            }
            if chain.isEmpty {
                VStack(spacing: 4) {
                    Text("No effects in this chain yet.")
                    Text("Add one with ＋ (the plugin browser), or drag one here from another chain.")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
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
                if !chain.isEmpty, chain.count < EffectChain.maxSlotsPerPair {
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
    }

    /// The chain, top to bottom, with buttons to add, remove and reorder effects.
    private var sidebar: some View {
        let bypassed = model.isChainBypassed(selection.pair) && !chain.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            sidebarHeader(bypassed: bypassed)

            GeometryReader { geo in
                ScrollView {
                    chainList
                    .padding(.trailing, 4)
                    // At least as high as the list, so all of its empty space – below, between and
                    // beside the effects – takes a double-click (the effects' rows take their own
                    // clicks, so this background only gets what falls next to them).
                    .frame(minHeight: geo.size.height, alignment: .top)
                    .background(
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { addEffect() }
                            .contextMenu { addEffectMenu },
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

                Button {
                    if let id = selection.slotID {
                        model.removeSlot(id, from: selection.pair)
                    }
                } label: {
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

    private var selectedIndex: Int? {
        chain.firstIndex { $0.id == selection.slotID }
    }

    private func move(by offset: Int) {
        if let id = selection.slotID {
            model.moveSlot(id, in: selection.pair, by: offset)
        }
    }

    private func slotRow(_ slot: EffectSlot, index: Int) -> some View {
        let pair = selection.pair
        let isSelected = slot.id == selection.slotID
        let failed = model.effectState.jsfxErrors[slot.id] != nil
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
                if model.effectState.showGainStaging, !slot.bypassed {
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
            // From an output's chain into its post-fader chain, and back.
            if let post = model.postFaderChain(of: pair) {
                Button("Move to Post-Fader Chain") {
                    model.transferSlot(slot.id, from: pair, to: post, before: nil, copy: false)
                }
                Button("Duplicate to Post-Fader Chain") {
                    model.transferSlot(slot.id, from: pair, to: post, before: nil, copy: true)
                }
            } else if let output = model.preFaderChain(of: pair) {
                Button("Move to Pre-Fader Chain") {
                    model.transferSlot(slot.id, from: pair, to: output, before: nil, copy: false)
                }
                Button("Duplicate to Pre-Fader Chain") {
                    model.transferSlot(slot.id, from: pair, to: output, before: nil, copy: true)
                }
            }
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
                    replace(slot.id)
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
        if let slot = selectedSlot, model.effectState.showGainStaging {
            GainStagingStrip(slot: slot, pair: selection.pair)
            Divider()
        }
        if let slot = selectedSlot {
            switch slot.kind {
            case let .eq(profileID):
                HStack {
                    Text("10-band EQ").font(.headline)
                    Spacer()
                    if model.eqProfile(profileID) != nil {
                        ABButton(slotID: slot.id)
                        EQPresetsMenu(profileID: profileID)
                        PluginDetailModePicker(mode: $detailMode)
                    }
                    Button("Open in window") { model.openJSFXGraphics(slot.id) }
                        .help("Show the EQ curve in its own window, with gain staging and band controls on request")
                    PluginRevealButton(slotID: slot.id)
                }
                if model.eqProfile(profileID) != nil {
                    EQProfileEditor(profileID: profileID, mode: detailMode)
                }
            case let .jsfx(path, sliders):
                #if JSFX
                    JSFXEditor(slotID: slot.id, pair: selection.pair, path: path, values: sliders)
                #else
                    let _ = (path, sliders)
                    Text("JSFX plugins aren't part of this version of MasterChain; audio passes through this effect unchanged.")
                        .foregroundStyle(.secondary)
                #endif
            case let .audioUnit(component, _):
                #if AUDIO_UNITS
                    AUEditor(slotID: slot.id, component: component)
                #else
                    Text("“\(component.name)” is an Audio Unit – they are part of the Full version of MasterChain; audio passes through this effect unchanged.")
                        .foregroundStyle(.secondary)
                #endif
            case let .clap(id, name, _, _):
                #if CLAP
                    CLAPEditor(slotID: slot.id, pluginID: id, name: name) {
                        replace(slot.id)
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
    @Environment(RouterModel.self) private var model
    let pair: Int
    var compact = false

    var body: some View {
        let saved = model.savedChains()
        return Menu {
            Button("Save chain…") { model.saveChain(of: pair) }
                .disabled(model.chain(for: pair).isEmpty)
            Button("Load from file…") { model.loadChainFromFile(into: pair, append: false) }
            Button("Append from file…") { model.loadChainFromFile(into: pair, append: true) }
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
            Toggle("Save FX window positions with the chain", isOn: Bindable(model.effectState).saveWindowsWithChains)
            Toggle("Restore FX window positions when loading", isOn: Bindable(model.effectState).restoreWindowsWithChains)
            #if !MINIMAL
                Toggle("Save and restore the chain's single view (window, layout)", isOn: Bindable(model.effectState).rackWindowsWithChains)
            #endif
            Divider()
            Button("Show chains folder") { model.revealChainsFolder() }
        } label: {
            if compact {
                Image(systemName: "square.stack.3d.up")
            } else {
                Text("Chains")
            }
        }
        .fixedSize()
        .help("Save or load effect chains")
    }
}

extension EnvironmentValues {
    // Height of the effects window's detail area (see `JSFXEditor`).
    @Entry var effectsDetailHeight: CGFloat = 400
}
