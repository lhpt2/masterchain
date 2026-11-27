import AppKit
import MasterChainCore
import SwiftUI

/// Switches a pair's whole effect chain on or off (bypass), keeping each effect's own setting.
struct ChainBypassToggle: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        let bypassed = model.isChainBypassed(pair)
        Button {
            model.setChainBypassed(!bypassed, for: pair)
        } label: {
            Image(systemName: "power")
                // Red while bypassed: the pair plays without its effects.
                .foregroundStyle(model.chain(for: pair).isEmpty ? Color.secondary : (bypassed ? Color.red : Color.green))
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .disabled(model.chain(for: pair).isEmpty)
        .help(bypassed ? Text("Effects of this pair are bypassed. Click to turn them on.")
                       : Text("Click to bypass all effects of this pair."))
    }
}

/// Effect chain summary per output pair, with a button to open the effects editor.
struct EffectsSummaryView: View {
    @AppStorage(Keys.routingShowsAllOutputs) private var showsAll = false
    @Environment(RouterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(showsAll ? model.chainPairs : Array(model.chainPairs.prefix(RoutingView.collapsedPairs)), id: \.self) { pair in
                pairHeader(pair)
                if !model.isChainBypassed(pair), !model.chain(for: pair).isEmpty {
                    switch model.viewState.menuEffectsMode {
                    case .compact:
                        EmptyView()
                    case .list:
                        MenuEffectList(pair: pair)
                    case .single:
                        MenuSinglePlugin(pair: pair)
                    }
                }
            }
        }
    }

    /// "Effects", then icons: view (compact / list / one plugin), rack, effects window, more.
    private var header: some View {
        HStack(spacing: 10) {
            Text("Effects").font(.subheadline).foregroundStyle(.secondary)
            Spacer()

            Picker("View", selection: Bindable(model.viewState).menuEffectsMode) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .help(Text(mode.label))
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Compact summary, list of all effects, or one plugin at a time")

            #if !MINIMAL
            // A single view per chain: the outputs', the mixes'.
            Menu {
                Section("Outputs") {
                    ForEach(model.chainPairs, id: \.self) { pair in
                        Button("Chain \(model.pairLabel(pair))") { model.showRack(pair: pair) }
                    }
                }
                Section("Mixes") {
                    ForEach(model.inputMixes) { mix in
                        Button(model.mixChain(of: mix.id).map { model.pairLabel($0) } ?? mix.name) { model.showMixRack(mix.id) }
                    }
                }
            } label: {
                Image(systemName: "rectangle.split.3x1")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Rack: the plugins of one chain in a window of their own – also usable as a desktop widget")
            #endif

            Button { model.showEffectsEditor() } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Effects window")

            Button { model.showMixer() } label: {
                Image(systemName: "slider.vertical.3")
            }
            .buttonStyle(.borderless)
            .help("Input mixer: mixes of applications and inputs, each with its own effect chain")

            Button { model.showGraph() } label: {
                Image(systemName: "point.3.connected.trianglepath.dotted")
            }
            .buttonStyle(.borderless)
            .help("Audio graph: sources → mixes → outputs; drag to reroute")

            Button { model.showOverview() } label: {
                Image(systemName: "rectangle.split.3x1")
            }
            .buttonStyle(.borderless)
            .help("Overview: columns of plugins with their graphics, the mixer below")

            Menu {
                Button("Settings…") { model.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                Button("Rules for applications…") { model.showRules() }
                Divider()
                Button("Undo") { model.undoHistory?.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("Redo") { model.undoHistory?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                Divider()
                Toggle("Color by output pair", isOn: Bindable(model.audioState).colorCodePairs)
                Toggle("Distinct colors automatically", isOn: Bindable(model.audioState).distinctColors)
                    .disabled(!model.audioState.colorCodePairs)
                    .help("Colors you didn't choose are spread evenly over all output pairs and mixes, so each looks different")
                Button("Reset colors") { model.resetPairColors() }
                    .disabled(!model.audioState.colorCodePairs)
                Divider()
                Toggle("Glass windows", isOn: Bindable(model.viewState).glassWindows)
                    .help("Translucent backgrounds for the rack, effects and plugin windows")
                Toggle("Reduce graphics load", isOn: Bindable(model.viewState).reduceGraphics)
                    .help("Plugin graphics, meters and previews refresh less often – for many plugins on screen. Audio is not affected.")
                Toggle("Minimal title bars", isOn: Bindable(model).minimalTitleBars)
                    .help("Plugin, EQ and rack windows without a title, with a see-through title bar – more like widgets")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More: color coding by output pair, glass windows")
        }
    }

    private func pairHeader(_ pair: Int) -> some View {
        HStack(spacing: 6) {
            ChainBypassToggle(pair: pair)
            PairColorDot(pair: pair)
            Button {
                model.showEffectsEditor(pair: pair)
            } label: {
                HStack {
                    Text(model.pairLabel(pair))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)
                    Text(model.chainTitle(for: pair))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .strikethrough(model.isChainBypassed(pair))
                        .help(model.chainSummary(for: pair))
                        .foregroundStyle(model.chain(for: pair).isEmpty || model.isChainBypassed(pair) ? .secondary : .primary)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Switches one effect on or off (bypass), styled like the chain's power button.
struct EffectPowerButton: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    let slot: EffectSlot

    var body: some View {
        Button {
            model.updateSlot(slot.id, in: pair) { $0.bypassed.toggle() }
        } label: {
            Image(systemName: "power")
                .foregroundStyle(slot.bypassed ? Color.secondary : Color.green)
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .help(slot.bypassed ? Text("This effect is bypassed. Click to turn it on.")
                            : Text("Click to bypass this effect."))
    }
}

/// Buttons to open an effect: its own window (plugins with graphics) and the effects editor.
struct EffectOpenButtons: View {
    @Environment(RouterModel.self) private var model
    let pair: Int
    let slot: EffectSlot

    var body: some View {
        HStack(spacing: 6) {
            Button { model.openJSFXGraphics(slot.id) } label: { Image(systemName: "macwindow") }
                .buttonStyle(.borderless)
                .disabled(!model.canOpenWindow(slot.id))
                .help("Open the effect's own window")
            Button { model.showEffectsEditor(pair: pair, slot: slot.id) } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless)
                .help("Show this effect in the effects window")
        }
    }
}

/// All effects of a pair's chain: bypass each one, open its window or show it in the editor.
struct MenuEffectList: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.chain(for: pair).enumerated()), id: \.element.id) { index, slot in
                HStack(spacing: 6) {
                    PairColorBar(pair: pair)
                    EffectPowerButton(pair: pair, slot: slot)
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(model.slotName(slot))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(slot.bypassed ? .secondary : .primary)
                    Spacer(minLength: 4)
                    EffectOpenButtons(pair: pair, slot: slot)
                }
                .font(.callout)
            }
        }
        .padding(.leading, 28)
    }
}

/// One effect of a pair's chain at a time – with its graphics or EQ curve – switchable with ‹ ›.
struct MenuSinglePlugin: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        let chain = model.chain(for: pair)
        if let slot = model.menuSlot(for: pair) {
            let index = chain.firstIndex { $0.id == slot.id } ?? 0
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button { model.stepMenuSlot(for: pair, by: -1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.borderless)
                        .disabled(chain.count < 2)
                        .help("Previous effect")
                    Text("\(index + 1)/\(chain.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button { model.stepMenuSlot(for: pair, by: 1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                        .disabled(chain.count < 2)
                        .help("Next effect")
                    EffectPowerButton(pair: pair, slot: slot)
                    Text(model.slotName(slot))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    EffectOpenButtons(pair: pair, slot: slot)
                }
                .font(.callout)

                // Its interface (not with "Reduce graphics load"; then use its window).
                EffectGraphics(slot: slot, place: "menu", maxHeight: 180, eqHeight: 60)
                    .opacity(slot.bypassed ? 0.5 : 1)
            }
            .padding(.leading, 8)
            .overlay(alignment: .leading) { PairColorBar(pair: pair) }
            .padding(.leading, 20)
        }
    }
}
