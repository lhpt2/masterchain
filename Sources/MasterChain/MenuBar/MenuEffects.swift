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
    @AppStorage(Keys.menuHiddenEffectPairs) private var hiddenPairs = ""
    @Environment(RouterModel.self) private var model

    /// Left out: "<pair>" an output's chain (pre-fader), "p<pair>" its post-fader chain.
    private var hidden: Set<String> {
        Set(hiddenPairs.split(separator: ",").map(String.init))
    }

    private static func token(_ pair: Int, post: Bool) -> String {
        post ? "p\(pair)" : String(pair)
    }

    private func isHidden(_ pair: Int, post: Bool) -> Bool {
        hidden.contains(Self.token(pair, post: post))
    }

    private func setHidden(_ pair: Int, post: Bool, _ hide: Bool) {
        var set = hidden
        let token = Self.token(pair, post: post)
        if hide { set.insert(token) } else { set.remove(token) }
        hiddenPairs = set.sorted().joined(separator: ",")
    }

    /// The outputs the menu shows effects of (all, or the first few), less the ones left out.
    private var shownPairs: [Int] {
        let pairs = showsAll ? model.chainPairs : Array(model.chainPairs.prefix(RoutingView.collapsedPairs))
        return pairs.filter { !isHidden($0, post: false) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(shownPairs, id: \.self) { pair in
                pairHeader(pair)
                chainContent(pair)
            }
            // The post-fader chains (meters, say), at the bottom: the outputs that have one.
            let post = model.chainPairs.filter { !isHidden($0, post: true) }.map { model.postChain($0) }.filter { !model.chain(for: $0).isEmpty }
            if !post.isEmpty {
                Text("Post-fader")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                ForEach(post, id: \.self) { chain in
                    pairHeader(chain)
                    chainContent(chain)
                }
            }
        }
    }

    /// "Effects", with centered view tabs.
    private var header: some View {
        ZStack {
            // Centered tabs
            Picker("View", selection: Binding(
                get: { model.viewState.menuEffectsMode },
                set: { mode in
                    model.viewState.menuEffectsMode = mode
                    model.viewState.menuEffectsModes = [:] // for all outputs
                },
            )) {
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

            // Left title, right the choice of outputs.
            HStack {
                Text("Effects")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Spacer()
                allToggle(post: false)
                allToggle(post: true)
                outputsMenu
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func chainContent(_ pair: Int) -> some View {
        if !model.isChainBypassed(pair), !model.chain(for: pair).isEmpty {
            switch model.viewState.menuEffectsMode(for: pair) {
            case .compact:
                EmptyView()
            case .list:
                MenuEffectList(pair: pair)
            case .single:
                MenuSinglePlugin(pair: pair)
            }
        }
    }

    /// Shows or hides all outputs' pre-fader (or post-fader) chains at once.
    private func allToggle(post: Bool) -> some View {
        let pairs = model.chainPairs
        let allHidden = !pairs.isEmpty && pairs.allSatisfy { isHidden($0, post: post) }
        return Button {
            var set = hidden
            for pair in pairs {
                let token = Self.token(pair, post: post)
                if allHidden { set.remove(token) } else { set.insert(token) }
            }
            hiddenPairs = set.sorted().joined(separator: ",")
        } label: {
            Text(post ? "Post" : "Pre")
                .font(.caption)
                .foregroundStyle(allHidden ? Color.secondary : Color.primary)
                .strikethrough(allHidden)
        }
        .buttonStyle(.borderless)
        .disabled(pairs.isEmpty)
        .help(post
            ? (allHidden ? Text("Show post-fader effects") : Text("Hide post-fader effects"))
            : (allHidden ? Text("Show pre-fader effects") : Text("Hide pre-fader effects")))
    }

    /// Which outputs' effects the menu shows.
    private var outputsMenu: some View {
        Menu {
            Section("Pre-fader") {
                ForEach(model.chainPairs, id: \.self) { pair in
                    Toggle(model.outputPairTitle(pair), isOn: Binding(
                        get: { !isHidden(pair, post: false) },
                        set: { setHidden(pair, post: false, !$0) },
                    ))
                }
            }
            Section("Post-fader") {
                ForEach(model.chainPairs, id: \.self) { pair in
                    Toggle(model.outputPairTitle(pair), isOn: Binding(
                        get: { !isHidden(pair, post: true) },
                        set: { setHidden(pair, post: true, !$0) },
                    ))
                }
            }
            if !hidden.isEmpty {
                Divider()
                Button("Show All") { hiddenPairs = "" }
            }
        } label: {
            Image(systemName: hidden.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Which outputs' effects the menu shows")
    }

    private func pairHeader(_ pair: Int) -> some View {
        HStack(spacing: 6) {
            ChainBypassToggle(pair: pair)
            PairColorDot(pair: pair)
            Button {
                #if MINIMAL
                    // No effects window: its EQ.
                    model.showEQ(of: pair)
                #else
                    model.showEffectsEditor(pair: pair)
                #endif
            } label: {
                HStack {
                    Text(model.entityLabel(pair))
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 140, alignment: .leading)
                        .help(model.entityLabel(pair))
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
            // This output's own view (compact, list, one plugin).
            Picker("View", selection: Binding(
                get: { model.viewState.menuEffectsMode(for: pair) },
                set: { model.viewState.menuEffectsModes[String(pair)] = $0.rawValue },
            )) {
                ForEach(MenuEffectsMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .help(Text(mode.label))
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.mini)
            .fixedSize()
            .help("How the menu shows these effects: compact, as a list, or one plugin at a time")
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
            #if !MINIMAL
                Button { model.showEffectsEditor(pair: pair, slot: slot.id) } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Show this effect in the effects window")
            #endif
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
