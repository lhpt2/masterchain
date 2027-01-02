import AppKit
import Combine
import MasterChainAudio
import MasterChainCore
import MasterChainModel
import SwiftUI

/// What a dragged source looks like.
struct SourceDragPreview: View {
    @Environment(RouterModel.self) private var model
    let kind: MixSource.Kind

    var body: some View {
        HStack(spacing: 6) {
            SourceIcon(kind: kind).frame(width: 24, height: 24)
            Text(model.sourceName(kind)).font(.callout.weight(.semibold))
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.regularMaterial))
    }
}

/// A source: its effect chain (shared by all its mixes), pan, mute, level fader with meter,
/// name.
struct SourceStrip: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource

    var body: some View {
        VStack(spacing: 4) {
            StripHeader {
                SourceIcon(kind: source.kind)
            } title: {
                Text(model.sourceName(source.kind))
                    .modifier(RenameOnDoubleClick(rename: deviceRename))
            }
            .contentShape(Rectangle())
            // Drag it by its head onto another mix (⌘: a strip there as well). "Everything else"
            // stays where it is.
            .draggable(source.kind == .others ? "" : RouterModel.MixerDrag.source(mix: mix.id, source: source.id).text) {
                SourceDragPreview(kind: source.kind)
            }
            .help(subtitle)

            // Its input gain, at the start of its chain.
            SourceInputGain(chainKey: source.chainKey)
            SourceFXList(mix: mix, source: source)

            FaderHeightHandleIfLists()
            SourcePan(mixID: mix.id, source: source)

            SourceButtons(mixID: mix.id, source: source)

            FaderArea { SourceFader(mixID: mix.id, source: source) }

            OutgoingLevelText(meterKey: "source-\(mix.id)-\(source.chainKey)", fader: source.gainDB, gains: source.channelGains)
                .help(Text(verbatim: model.gainStages(of: source, in: mix)))

            // As high as the mixes' outputs below their faders: all faders at one height.
            Color.clear.frame(height: stripFooterHeight)
        }
        // In the stereo mix (on the right) its left edge resizes it.
        .modifier(StripBackground(tint: model.mixChain(of: mix.id).flatMap { model.pairColor($0) },
                                  key: "source-\(source.id.uuidString)"))
        // Clicked anywhere: marked (⌘/⇧ with others).
        .modifier(SelectableStrip(ref: .source(mix: mix.id, source: source.id, strip: nil)))
        // Touched: the effects tab shows its chain.
        .simultaneousGesture(TapGesture().onEnded { model.touchSource(source) })
        .contextMenu {
            SelectionMenu(ref: .source(mix: mix.id, source: source.id, strip: nil))
            if case let .device(uid, name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil {
                Button(String(localized: "Rename “\(name)”…")) { askToRenameMasterChainDevice(uid, name: name, model: model) }
                Divider()
            }
            Button("Effects…") { openChain() }
            #if !MINIMAL
                Button("Single view…") { model.showSourceRack(source, in: mix.id) }
            #endif
            ChainChoiceMenu(mix: mix, source: source)
            // A multichannel source in a stereo mix: how it becomes two channels.
            if mix.playsStereo || source.intoStereo, source.strips > 1, !source.upmix {
                Picker("Into stereo", selection: Binding(get: { source.stereoPairStart }, set: { first in
                    model.updateSource(source.id, in: mix.id) { $0.stereoPair = first }
                })) {
                    Text("Mix all \(source.strips) channels down").tag(Int?.none)
                    // channel pairs 1 + 2, 3 + 4, … (an odd last channel: with the one before)
                    ForEach(Array(stride(from: 0, to: source.strips - 1, by: 2)) + (source.strips % 2 == 1 ? [source.strips - 2] : []), id: \.self) { first in
                        Text("Channels \(first + 1) + \(first + 2)").tag(Int?.some(first))
                    }
                }
            }
            MixGroupsMenu(mix: source.id)
            // A strip of its own in another mix as well (the same chain).
            if source.kind != .others {
                let others = model.mixerOrder.filter { !model.mixes(containing: source.kind.key).contains($0) }
                if !others.isEmpty {
                    Menu("Also in mix") {
                        ForEach(others, id: \.self) { other in
                            Button(model.displayName(ofMix: other)) {
                                model.copySource(source, to: other)
                            }
                        }
                    }
                }
                Divider()
                Button("Remove from the mix", role: .destructive) { model.removeSource(source.id, from: mix.id) }
            }
        }
    }

    private func openChain() {
        model.openSourceChain(source, in: mix.id)
    }

    /// A MasterChain device: renamed with a double-click on its name.
    private var deviceRename: (() -> Void)? {
        guard case let .device(uid, name) = source.kind, MasterChainDevices.number(ofUID: uid) != nil else { return nil }
        return { [model] in askToRenameMasterChainDevice(uid, name: name, model: model) }
    }

    private var subtitle: String {
        switch source.kind {
        case let .app(bundleID, _):
            model.isAppRunning(bundleID) ? bundleID : String(localized: "\(bundleID) – not running")
        case .input: String(localized: "Input of the interface (mono)")
        case .inputPair: String(localized: "Inputs of the interface (stereo)")
        case let .device(uid, _):
            CA.deviceID(forUID: uid) == nil ? String(localized: "Audio device – not there")
                : String(localized: "Whatever plays to this audio device")
        case .others:
            String(localized: "Everything that plays in no mix of its own (applications that are no source anywhere, system sounds)")
        }
    }
}

#if MULTICHANNEL
/// A source of more than two channels: one strip, its icon and name over a column per
/// channel – each with its own chain, mute, fader (after the source's), meter and the mix
/// channel it plays on.
struct MultichannelSourceStrip: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource

    var body: some View {
        VStack(spacing: 4) {
            StripHeader {
                SourceIcon(kind: source.kind)
            } title: {
                Text(model.sourceName(source.kind))
            }
            .contentShape(Rectangle())
            // Dragged by its head: the whole source.
            .draggable(RouterModel.MixerDrag.source(mix: mix.id, source: source.id).text) {
                SourceDragPreview(kind: source.kind)
            }
            // Its head clicked: all its columns marked.
            .onTapGesture { model.clickStrips((0 ..< source.strips).map { .source(mix: mix.id, source: source.id, strip: $0) }) }
            // Where a stereo strip has its input gain: as high, so the fader height bar is at the
            // same height in all strips.
            Color.clear.frame(height: 22)
            HStack(alignment: .top, spacing: 2) {
                ForEach(0 ..< source.strips, id: \.self) { strip in
                    // Equal shares of the strip's width; each column draws inside its own.
                    ChannelColumn(mix: mix, source: source, strip: strip)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .clipped()
                }
            }
        }
        .modifier(StripBackground(tint: model.mixChain(of: mix.id).flatMap { model.pairColor($0) },
                                  key: "source-\(source.id.uuidString)-columns", columns: source.strips))
        .contextMenu {
            ChannelsPicker(mix: mix, source: source)
            Divider()
            Toggle("Link all faders", isOn: Binding(get: { source.linksStripFaders }, set: { on in
                model.updateSource(source.id, in: mix.id) { source in
                    source.linksStripFaders = on
                    // Linked: all at the first one's level.
                    if on { source.setStripGainDB(0, source.stripGainDB(0)) }
                }
            }))
            Toggle("Link all mutes", isOn: Binding(get: { source.linksStripMutes }, set: { on in
                model.updateSource(source.id, in: mix.id) { $0.linksStripMutes = on }
            }))
            Divider()
            Button("Remove from the mix", role: .destructive) { model.removeSource(source.id, from: mix.id) }
        }
    }
}
#endif

/// One channel's column in a multichannel source's strip.
private struct ChannelColumn: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource
    let strip: Int

    /// Which outputs a mix channel plays on, by name.
    private func outputsHelp(_ channel: Int) -> Text {
        let outputs = model.outputNames(of: mix, channel: channel)
        return outputs.isEmpty ? Text("On no output") : Text("Plays on \(outputs)")
    }

    var body: some View {
        let key = source.stripKey(strip)
        let name = "\(strip + 1)"
        let muted = source.mutedStrips.contains(strip)
        let target = source.stripTarget(strip)
        let channels = max(mix.channels, source.strips)
        let ref = StripRef.source(mix: mix.id, source: source.id, strip: strip)
        VStack(spacing: 4) {
            StripFXList(chainIndex: model.sourceChain(ofKey: key), effects: model.sourceChainEntry(key).effects,
                        stripID: source.id, place: "mixer-\(mix.id.uuidString)-\(strip)",
                        rackHelp: Text("Channel \(name)'s effect chain in a window of its own"),
                        editorHelp: Text("Channel \(name)'s effect chain, in the Effects tab"),
                        onRack: { if let chain = model.sourceChain(ofKey: key) { model.showEffectsTab(chain: chain) } },
                        onEditor: { if let chain = model.sourceChain(ofKey: key) { model.showEffectsTab(chain: chain) } }) {
                // Its channel's name (L, R, C, LFE, …) in the FX bar.
                Text(InputMix.channelName(strip, of: source.strips)).font(.caption2.weight(.bold))
                    .lineLimit(1).fixedSize()
            }
            // Its channels ("6 ch") above the bar, as in a stereo strip: under the first column
            // (the others as high, empty).
            Menu {
                ChannelsPicker(mix: mix, source: source)
            } label: {
                Text("\(source.strips) ch").font(.caption2)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(strip == 0 ? 1 : 0)
            .allowsHitTesting(strip == 0)
            .help(Text("Its channels: as it plays or chosen; more than two get a chain each"))
            FaderHeightHandleIfLists()
            // As high below the bar as a stereo strip (its pan, its level under the fader): the
            // effects lists grow into the rest, so only then are the bars at one height.
            SourcePan(mixID: mix.id, source: source).hidden()
            // Like every other strip's: red while muted.
            MuteButton(muted: muted) {
                model.updateSource(source.id, in: mix.id) { $0.toggleStripMute(strip) }
            }
            FaderArea {
                Group {
                    VerticalFader(db: source.stripGainDB(strip), range: MixSource.gainRange,
                                  help: Text("Channel \(name)'s level (double-click: 0 dB)"),
                                  name: "\(model.sourceName(source.kind)) \(name)")
                    { db in
                        model.updateSource(source.id, in: mix.id) { $0.setStripGainDB(strip, db) }
                    }
                    SourceMeters(mixID: mix.id, source: source.strip(strip), single: true)
                }
                .meterScale(MixSource.gainRange, retro: false)
            }
            Text(verbatim: "-∞ dB").font(.caption.monospacedDigit()).hidden()
            // The mix channel it plays on, below its fader (like a mix's outputs).
            Menu {
                ForEach(0 ..< channels, id: \.self) { channel in
                    Button {
                        model.updateSource(source.id, in: mix.id) { $0.setStripTarget(strip, channel) }
                    } label: {
                        let title = InputMix.channelName(channel, of: channels)
                        let outputs = model.outputNames(of: mix, channel: channel)
                        let shown = outputs.isEmpty ? title : "\(title) → \(outputs)"
                        if channel == target { Label(shown, systemImage: "checkmark") } else { Text(shown) }
                    }
                    .help(outputsHelp(channel))
                }
            } label: {
                Text(InputMix.channelName(target, of: channels)).font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(height: stripFooterHeight, alignment: .top)
            .help(Text("The mix channel channel \(name) plays on") + Text(verbatim: "\n") + outputsHelp(target))
        }
        .padding(2)
        .contentShape(Rectangle())
        .modifier(SelectableStrip(ref: ref))
        .contextMenu { SelectionMenu(ref: ref) }
    }
}

/// A source's effect chain as in REAPER's mixer: the effects' names (click opens one), a
/// button for the effects window, the chain's power button.
struct SourceFXList: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource

    var body: some View {
        StripFXList(chainIndex: model.sourceChain(of: source), effects: model.sourceChainEntry(source.chainKey).effects,
                    stripID: source.id, place: "mixer-\(mix.id.uuidString)",
                    rackHelp: Text("The source's effect chain in a window of its own (a column or a row)"),
                    editorHelp: Text("The source's effect chain, in the Effects tab"),
                    onRack: { model.showSourceRack(source, in: mix.id) },
                    onEditor: { if let chain = model.sourceChain(of: source) { model.showEffectsTab(chain: chain) } })
        {
            // Which chain: shared, or one of its own.
            Menu {
                ChainChoiceMenu(mix: mix, source: source)
            } label: {
                Image(systemName: source.chain == nil ? "link" : "link.badge.plus")
                    .font(.caption2)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(source.chain == nil
                ? Text("Shared chain: the same effects in every mix this source is in (they run once)")
                : Text("A chain of its own (\(model.mixNames(using: source.chainKey)))"))
        }
        // More than two channels: a strip per channel, each with a chain of its own (the
        // first is the one above).
        if source.bundleID != nil || { if case .device = source.kind { true } else { false } }() {
            Menu {
                ChannelsPicker(mix: mix, source: source)
                if source.strips > 1 {
                    Divider()
                    ForEach(0 ..< source.strips, id: \.self) { strip in
                        let key = source.stripKey(strip)
                        let count = model.sourceChainEntry(key).effects.count
                        Button("Effects of channel \(strip + 1)" + (count > 0 ? " (\(count))" : "")) {
                            if let chain = model.sourceChain(ofKey: key) { model.showEffectsTab(chain: chain) }
                        }
                    }
                }
            } label: {
                Text("\(source.strips > 1 ? source.strips : 2) ch").font(.caption2)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Its channels: as it plays or chosen; more than two get a chain each"))
        }
    }
}

/// A source's channels: as it plays (as many as play on its tap), or chosen.
struct ChannelsPicker: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource

    var body: some View {
        Picker("Channels", selection: Binding(get: { source.chosenChannels ?? 0 }, set: { count in
            model.updateSource(source.id, in: mix.id) { $0.chosenChannels = count == 0 ? nil : count }
        })) {
            Text("As it plays (\(source.playedChannels > 2 ? source.playedChannels : 2))").tag(0)
            ForEach([2, 4, 6, 8, 10, 12, 16], id: \.self) { Text("\($0)").tag($0) }
        }
        #if MULTICHANNEL
            // In a multichannel mix: one stereo strip, its channels mixed down (or a pair of
            // them: "Into stereo" in its menu).
            if !mix.stereo, !source.upmix, source.strips > 1 || source.intoStereo {
                Toggle("Mix down to stereo", isOn: Binding(get: { source.intoStereo }, set: { on in
                    model.updateSource(source.id, in: mix.id) { $0.intoStereo = on }
                }))
            }
            // A stereo source as L, R, C and LFE (a strip each; the crossover in Settings → Mixer).
            if !mix.stereo, source.strips <= 1 || source.upmix {
                Toggle("Upmix to L, R, C, LFE", isOn: Binding(get: { source.upmix }, set: { on in
                    model.updateSource(source.id, in: mix.id) { source in
                        source.upmix = on
                        if on { source.intoStereo = false }
                    }
                }))
            }
        #endif
    }
}

/// An effect chain in a strip as in REAPER's mixer: the effects' names (click opens one) with
/// their power buttons and small views, buttons for the rack and the effects window, the
/// chain's power button.
struct StripFXList<Link: View>: View {
    @Environment(RouterModel.self) private var model
    let chainIndex: Int?
    let effects: [EffectSlot]
    /// The strip (the plugin views are on or off per strip).
    let stripID: UUID
    /// Where the views are shown (Audio Units' interfaces are handed between places).
    let place: String
    let rackHelp: Text
    let editorHelp: Text
    let onRack: () -> Void
    let onEditor: () -> Void
    /// Next to "FX" (a source's choice of chain).
    @ViewBuilder let link: () -> Link
    @Environment(\.stripPanelHeight) private var panelHeight

    /// The FX bar: the chain's power, "FX", the chain choice, then the latency and the buttons
    /// (rack, effects window, add) – or, too narrow for them, one menu with all of them.
    private func header(latency: Bool, buttons: Bool) -> some View {
        HStack(spacing: 2) {
            if let chainIndex {
                ChainBypassToggle(pair: chainIndex)
            }
            Text("FX").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .fixedSize()
            link()
            Spacer(minLength: 0)
            if latency, let chainIndex {
                ChainLatencyBadge(chainIndex: chainIndex)
            }
            if buttons {
                #if !MINIMAL
                    Button(action: onRack) {
                        Image(systemName: "rectangle.portrait.on.rectangle.portrait").font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help(rackHelp)
                    .accessibilityLabel(Text("Single view"))
                #endif
                // The chain in the effects window (all its effects, their settings).
                Button(action: onEditor) {
                    Image(systemName: "slider.horizontal.3").font(.caption2)
                }
                .buttonStyle(.borderless)
                .help(editorHelp)
                .accessibilityLabel(Text("Effects window"))
                // An effect added: the effects window with the plugin browser.
                Button(action: addEffect) {
                    Image(systemName: "plus").font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("Add an effect (plugin browser)")
                .accessibilityLabel(Text("Add an effect"))
            } else {
                Menu {
                    Button("Add an effect…", action: addEffect)
                    Button("Effects window…", action: onEditor)
                    #if !MINIMAL
                        Button("Single view…", action: onRack)
                    #endif
                    let withViews = effects.filter { model.hasMixerView($0) }
                    if !withViews.isEmpty {
                        let anyShown = withViews.contains { model.showsMixerView($0.id, in: stripID) }
                        Divider()
                        Button(anyShown ? "Hide plugin views" : "Show plugin views") {
                            for effect in withViews {
                                model.setShowsMixerView(!anyShown, effect.id, in: stripID)
                            }
                        }
                    }
                    if let chainIndex, model.chainLatencyMS(chainIndex) >= 0.5 {
                        Divider()
                        Text(String(format: String(localized: "Latency: %.1f ms"), model.chainLatencyMS(chainIndex)))
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.caption2)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add an effect, the effects window, the single view")
            }
        }
    }

    private func addEffect() {
        if let chainIndex {
            model.addEffectWithBrowser(to: chainIndex)
        } else {
            onEditor()
        }
    }

    var body: some View {
        // The whole chain bypassed: all its effects grayed out, like bypassed ones.
        let chainOff = chainIndex.map { model.isChainBypassed($0) } ?? false
        VStack(alignment: .leading, spacing: 2) {
            // As much as the strip's width allows: all buttons and the latency; then without
            // the latency; then the buttons in one menu. Texts never break into letters.
            ViewThatFits(in: .horizontal) {
                header(latency: true, buttons: true)
                header(latency: false, buttons: true)
                header(latency: false, buttons: false)
            }
            if panelHeight >= stripListsHiddenBelow {
                GeometryReader { geo in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(effects) { slot in
                                StripFXEntry(slot: slot, chainIndex: chainIndex, effects: effects, stripID: stripID, place: place, chainOff: chainOff)
                            }
                            if effects.isEmpty {
                                Text("No effects – double-click or ＋").font(.caption2).foregroundStyle(.tertiary)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        // As high as the space, so all of it – below and beside the effects, also when
                        // there are some – takes a double-click (opens the plugin browser) and a drop
                        // (the effect goes at the end). The effects take their own clicks.
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                        .background(
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    if let chainIndex {
                                        model.addEffectWithBrowser(to: chainIndex)
                                    }
                                },
                        )
                        .modifier(EffectDropTarget(pair: chainIndex, before: nil))
                    }
                    // The scroll bar inside the strip.
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
        }
        .modifier(StripTop())
    }
}

/// A source's input gain, before its effect chain (for all mixes it is in): a knob,
/// double-click for 0 dB.
struct SourceInputGain: View {
    @Environment(RouterModel.self) private var model
    let chainKey: String

    var body: some View {
        let db = model.sourceInputGain(chainKey)
        // As the strip's width allows: label, value, knob, Ø – then without the label, then
        // without the value (it is in the knob's tooltip). Never broken into letters.
        ViewThatFits(in: .horizontal) {
            row(db, label: true, value: true)
            row(db, label: false, value: true)
            row(db, label: false, value: false)
        }
        .help("Input gain before the effect chain (double-click the knob: 0 dB)")
    }
}

private extension SourceInputGain {
    func row(_ db: Double, label: Bool, value: Bool) -> some View {
        HStack(spacing: 4) {
            if label {
                Text("Gain").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            if value {
                Text(String(format: "%+.1f dB", db))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(db == 0 ? .secondary : .primary)
                    .fixedSize()
            }
            Knob(value: Binding(get: { db }, set: { model.setSourceInputGain($0, for: chainKey) }),
                 range: RouterModel.sourceInputGainRange, defaultValue: 0, name: Text("Input gain"), unit: "dB")
                .scaleEffect(0.8)
                .frame(width: 22, height: 22)
                .help(Text(String(format: "%+.1f dB", db)))
            Toggle(isOn: Binding(get: { model.invertedSources.contains(chainKey) },
                                 set: {
                                     on in if on {
                                         model.invertedSources.insert(chainKey)
                                     } else {
                                         model.invertedSources.remove(chainKey)
                                     }
                                 })) {
                Text(verbatim: "Ø").font(.caption2.weight(.bold))
            }
            .toggleStyle(.button)
            .controlSize(.mini)
            .fixedSize()
            .help("Invert the polarity (phase) of this source")
            .accessibilityLabel(Text("Invert polarity"))
        }
    }
}

/// A small view of an effect in a strip, like the menu's one-plugin view: the EQ's curve, a
/// JSFX plugin's graphics, an Audio Unit's interface (a preview where another place shows it).
/// Nothing for effects without one (they are shown as their entry only).
struct StripMiniView: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    /// Where it is shown (one place per mix: a shared chain is in several strips).
    let place: String
    /// While the handle is dragged: the height it would get.
    @State private var dragHeight: CGFloat?

    var body: some View {
        if case .jsfx = slot.kind {
            // A JSFX plugin's embedded view: its height changed with the handle below it (the
            // same in every strip), for plugins drawn as a whole channel strip.
            let height = dragHeight ?? model.mixerJSFXHeight(slot.id)
            // As wide as the plugin asks for (e.g. a REAPER mixer strip), centered, never
            // wider than the strip; "Free scaling": the strip's width.
            let width = model.jsfxEmbeddedWidth(slot.id)
            VStack(spacing: 0) {
                EffectGraphics(slot: slot, place: place, maxHeight: 90, eqHeight: 36, embeddedJSFXHeight: height)
                    .frame(maxWidth: width ?? .infinity)
                    .frame(maxWidth: .infinity)
                JSFXHeightHandle(slotID: slot.id, dragHeight: $dragHeight)
            }
        } else {
            EffectGraphics(slot: slot, place: place, maxHeight: 90, eqHeight: 36)
        }
    }
}

/// "Free scaling" for a JSFX plugin's embedded view in the strips (its handle's menu and the
/// effect's entry): a plugin drawn as a mixer strip takes the strip's whole width instead of its
/// own; a flat one may be as high as any other instead of at most
/// `RouterModel.mixerJSFXFlatHeightRange`.
struct JSFXFreeScalingToggle: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID

    var body: some View {
        Toggle("Free scaling", isOn: Binding(
            get: { model.scalesJSFXFreely(slotID) },
            set: { model.setScalesJSFXFreely($0, for: slotID) }
        ))
    }
}

/// Below a JSFX plugin's embedded view in a strip: drag to change its height, double-click (or
/// its menu) for the height the plugin asks for.
private struct JSFXHeightHandle: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID
    @Binding var dragHeight: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(hovering || dragHeight != nil ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: 28, height: hovering || dragHeight != nil ? 4 : 3)
        }
        .frame(height: 8)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                NSCursor.resizeUpDown.set()
            case .ended:
                hovering = false
                if dragHeight == nil {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                NSCursor.resizeUpDown.set()
                let start = model.mixerJSFXHeight(slotID)
                let range = model.mixerJSFXHeightRange(slotID)
                dragHeight = min(max(start + drag.translation.height, range.lowerBound), range.upperBound)
            }
            .onEnded { _ in
                if let dragHeight {
                    model.setMixerJSFXHeight(Double(dragHeight), for: slotID)
                }
                dragHeight = nil
                if !hovering {
                    NSCursor.arrow.set()
                }
            })
        .onTapGesture(count: 2) { model.setMixerJSFXHeight(nil, for: slotID) }
        .contextMenu {
            JSFXFreeScalingToggle(slotID: slotID)
            Button("Reset height") { model.setMixerJSFXHeight(nil, for: slotID) }
        }
        .help("Drag to change the plugin view's height; double-click for the height the plugin asks for")
    }
}

/// The chain a source runs through in this mix: the shared one, another one of the same source
/// (used by other mixes – it then runs once for all of them), or a new one of its own.
struct ChainChoiceMenu: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    let source: MixSource

    var body: some View {
        Section("Effect chain") {
            ForEach(model.chainChoices(for: source), id: \.key) { choice in
                Button {
                    model.setChain(choice.key, for: source.id, in: mix.id)
                } label: {
                    if choice.key == source.chain {
                        Label(choice.title, systemImage: "checkmark")
                    } else {
                        Text(choice.title)
                    }
                }
            }
            Button("New chain for this mix") { model.setChain(nil, newOwn: true, for: source.id, in: mix.id) }
        }
    }
}

/// An empty strip with the menu to add running applications or the interface's inputs.
struct AddSourceStrip: View {
    @Environment(RouterModel.self) private var model
    let mix: InputMix
    /// While the mix has no sources: how they get here – an (i) below "Add source" (the strip
    /// stays narrow).
    var hint: Text?

    var body: some View {
        Button {
            showMenu()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus.circle").font(.title2)
                Text("Add source").font(.caption)
            }
            .foregroundStyle(.secondary)
            // The whole strip opens the menu, not only its text.
            .frame(width: 64)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 64)
        .frame(maxHeight: .infinity)
        // Above the button (it takes the mouse itself): the text on hover.
        .overlay {
            if let hint {
                InfoBadge(text: hint)
                    .font(.caption)
                    .offset(y: 34)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4])))
        .disabled(mix.sources.count >= InputMix.maxSources)
        .help("Add a running application or inputs of the interface")
    }

    /// The menu right where the mouse is (a SwiftUI menu would open at the strip's edge).
    private func showMenu() {
        let menu = NSMenu()
        model.refreshFeedbackInputs(force: true)
        func add(_ kind: MixSource.Kind, _ title: String) {
            // An input that would feed MasterChain back into itself: offered, but not to choose.
            let feedback = RouterModel.source(kind, uses: model.feedbackInputs)
            let item = ClosureMenuItem(title: feedback ? String(localized: "\(title) – would feed back") : title) { model.addSource(kind, to: mix.id) }
            item.isEnabled = !feedback && !model.mixes(containing: kind.key).contains(mix.id)
            if feedback {
                item.toolTip = String(localized: "A loopback device's input (BlackHole, a MasterChain device …) that MasterChain also plays on: it would feed MasterChain back into itself.")
            }
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: String(localized: "Running applications")))
        let apps = model.runningApps()
        if apps.isEmpty {
            let none = NSMenuItem(title: String(localized: "None"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for app in apps {
            add(.app(bundleID: app.bundleID, name: app.name), app.name)
            if let icon = model.appIcon(app.bundleID)?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                menu.items.last?.image = icon
            }
        }
        let names = model.inputNames
        if !names.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Inputs of the interface (mono)")))
            for (channel, name) in names.enumerated() {
                add(.input(channel: channel), name)
            }
        }
        if names.count >= 2 {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Input pairs (stereo)")))
            for first in stride(from: 0, to: names.count - 1, by: 2) {
                let kind = MixSource.Kind.inputPair(firstChannel: first)
                add(kind, model.sourceName(kind))
            }
        }
        // MasterChain's own devices: whatever other applications (or browser tabs) play to one.
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "MasterChain devices (for browser tabs, apps' output settings)")))
        let devices = MasterChainDevices.usable()
        for device in devices {
            add(.device(uid: device.uid, name: device.name), device.name)
        }
        if devices.count < MasterChainDevices.count {
            menu.addItem(ClosureMenuItem(title: String(localized: "Create MasterChain devices (\(MasterChainDevices.count))")) {
                model.createMasterChainDevices()
            })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// A mix source's icon: the application's (faded while it isn't running, with `dimsStopped`) or
/// a symbol for an input or a device. Mixer and audio graph.
struct SourceIcon: View {
    @Environment(RouterModel.self) private var model
    let kind: MixSource.Kind
    var dimsStopped = true

    var body: some View {
        switch kind {
        case let .app(bundleID, _):
            if let image = model.appIcon(bundleID) {
                Image(nsImage: image).resizable().opacity(!dimsStopped || model.isAppRunning(bundleID) ? 1 : 0.4)
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit()
            }
        case .input:
            Image(systemName: "mic").resizable().scaledToFit()
        case .inputPair:
            Image(systemName: "mic.and.signal.meter").resizable().scaledToFit()
        case .device:
            Image(systemName: "hifispeaker.and.appletv").resizable().scaledToFit()
        case .others:
            Image(systemName: "ellipsis.circle").resizable().scaledToFit()
        }
    }
}

/// One effect in a strip's FX list: its entry (bypass, name, view toggle, menu) and, when shown,
/// its small view. Own view: keeps `StripFXList`'s body small for the type checker.
private struct StripFXEntry: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    let chainIndex: Int?
    /// All of the strip's effects (for "show/hide all plugin views").
    let effects: [EffectSlot]
    let stripID: UUID
    let place: String
    /// The whole chain bypassed.
    let chainOff: Bool

    var body: some View {
        let hasView = model.hasMixerView(slot)
        let showsView = hasView && model.showsMixerView(slot.id, in: stripID)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                // Bypass, like in the effects window.
                if let chainIndex {
                    EffectPowerButton(pair: chainIndex, slot: slot)
                }
                // A label, not a button: a click opens the effect, a drag moves
                // it (a button would take the drag as a click).
                Text(model.slotName(slot))
                    .font(.callout)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .foregroundStyle(slot.bypassed || chainOff ? Color.secondary : Color.primary)
                    .strikethrough(slot.bypassed)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let chainIndex {
                            model.openEffect(slot.id, in: chainIndex)
                        }
                    }
                    .help("Click to open, drag to move (⌘: duplicate)")
                // Its small view in this strip, on or off (each effect, each strip).
                if hasView {
                    Button {
                        model.setShowsMixerView(!showsView, slot.id, in: stripID)
                    } label: {
                        Image(systemName: showsView ? "eye" : "eye.slash")
                            .font(.caption2)
                            .foregroundStyle(showsView ? Color.secondary : Color.secondary.opacity(0.6))
                    }
                    .buttonStyle(.borderless)
                    .help(showsView ? "Hide the plugin view in this strip" : "Show the plugin view in this strip")
                }
            }
            .padding(.horizontal, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
            // Dragged by its entry: to another place, or onto another strip
            // (moved; with ⌘ held: duplicated).
            .modifier(EffectDragSource(pair: chainIndex, slot: slot, name: model.slotName(slot)))
            .contextMenu {
                if let chainIndex {
                    Button("Open") { model.openEffect(slot.id, in: chainIndex) }
                    Button(slot.bypassed ? "Turn on" : "Bypass") {
                        model.updateSlot(slot.id, in: chainIndex) { $0.bypassed.toggle() }
                    }
                    #if !MINIMAL
                        Button("Replace…") { model.replaceEffectWithBrowser(slot.id, in: chainIndex) }
                    #endif
                    #if CLAP && AUDIO_UNITS
                        OtherFormatButton(slotID: slot.id)
                    #endif
                    if model.canReloadPlugin(slot.id) {
                        Button("Reload plugin") { model.reloadPlugin(slot.id) }
                    }
                    #if !MINIMAL
                        EffectTransferMenus(slotID: slot.id, from: chainIndex)
                    #endif
                    Button("Remove", role: .destructive) { model.removeSlot(slot.id, from: chainIndex) }
                    Divider()
                }
                if hasView {
                    Button(showsView ? "Hide plugin view" : "Show plugin view") {
                        model.setShowsMixerView(!showsView, slot.id, in: stripID)
                    }
                    if case .jsfx = slot.kind {
                        JSFXFreeScalingToggle(slotID: slot.id)
                    }
                    Button("Show all plugin views in this strip") {
                        for effect in effects {
                            model.setShowsMixerView(true, effect.id, in: stripID)
                        }
                    }
                    Button("Hide all plugin views in this strip") {
                        for effect in effects {
                            model.setShowsMixerView(false, effect.id, in: stripID)
                        }
                    }
                }
            }
            // Like the menu's one-plugin view, small: its curve, graphics or
            // interface – the others just as an entry.
            if showsView {
                // Never wider than the strip: a wider interface is cut at its
                // right edge (its own window shows all of it).
                StripMiniView(slot: slot, place: place)
                    .opacity(slot.bypassed || chainOff ? 0.5 : 1)
                    .saturation(slot.bypassed || chainOff ? 0 : 1)
                    // minWidth 0: the strip's width, not the view's own.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
            }
        }
        // Dropped on it: placed before it.
        .modifier(EffectDropTarget(pair: chainIndex, before: slot.id))
    }
}
