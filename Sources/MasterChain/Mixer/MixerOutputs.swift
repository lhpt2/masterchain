import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// The outputs as strips (when shown): each pair with its effect chain, mute, volume and meters
/// (after the volume) – what the outputs play, as at a desk's master section.
struct OutputsGroup: View {
    @Environment(RouterModel.self) private var model
    /// The strips' places across the group (pair → its middle's x), for a drop.
    @State private var middles: [Int: CGFloat] = [:]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .top, spacing: 4) {
            // In the order they were dragged to (dropped on another: to its place).
            let _ = model.outputOrderChanged
            ForEach(model.orderedOutputPairs, id: \.self) { pair in
                OutputStrip(pair: pair)
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: OutputMiddles.self, value: [pair: geo.frame(in: .named("outputs")).midX])
                    })
            }
        }
        .coordinateSpace(name: "outputs")
        .onPreferenceChange(OutputMiddles.self) { middles = $0 }
        // A strip dropped anywhere on the group: onto the one nearest to where it was let go.
        .dropDestination(for: String.self) { items, location in
            guard let item = items.first(where: { $0.hasPrefix(RouterModel.outputDragPrefix) }),
                  let moved = Int(item.dropFirst(RouterModel.outputDragPrefix.count)),
                  let target = middles.min(by: { abs($0.value - location.x) < abs($1.value - location.x) })?.key,
                  target != moved
            else { return false }
            model.moveOutputStrip(moved, before: target)
            return true
        }
        .padding(6)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(shape.fill(model.viewState.glassWindows ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color.secondary.opacity(0.12))))
        .overlay(shape.strokeBorder(
            LinearGradient(colors: [Color.primary.opacity(0.35), Color.primary.opacity(0.12)], startPoint: .top, endPoint: .bottom),
            lineWidth: 1.5,
        ))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        // Its label in the frame's top edge, like a section of a desk (the strips keep the
        // mixes' height, so the faders line up).
        .overlay(alignment: .top) {
            Label("Outputs", systemImage: "hifispeaker.2.fill")
                .font(.system(size: 9, weight: .bold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .offset(y: -7)
        }
        .padding(.top, 4)
    }
}

/// An output pair's strip: its chain, mute, volume (as the volume keys and the menu set it) and
/// its meters.
struct OutputStrip: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    /// A stable ID for the strip's plugin views.
    private var stripID: UUID {
        RouterModel.outputStripID(pair)
    }

    var body: some View {
        let volume = model.volume(for: pair)
        let volumeDB = Volume.decibels(forLevel: volume.level)
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: "hifispeaker.2").resizable().scaledToFit()
                    // Dragged onto another output strip: put before it.
                    .draggable(RouterModel.outputDragPrefix + String(pair))
                    .help("Drag onto another output to put it there")
            } title: {
                HStack(spacing: 2) {
                    PairColorDot(pair: pair)
                    RecallSafeBadge(key: RouterModel.recallSafeKey(pair: pair))
                    Text(model.outputPairTitle(pair))
                        .help(Text("Outputs \(model.entityLabel(pair))"))
                }
            }
            // What it plays, right below its name (like the stereo mix's capture menu).
            PairSourcesMenu(pair: pair)

            StripFXList(chainIndex: pair, effects: model.chain(for: pair), stripID: stripID, place: "mixer-out-\(pair)",
                        rackHelp: Text("The outputs' effect chain in a window of its own (a column or a row)"),
                        editorHelp: Text("The outputs' effect chain, in the Effects tab"),
                        onRack: { model.showRack(pair: pair) },
                        onEditor: { model.showEffectsTab(chain: pair) })
            {
                EmptyView()
            }

            FaderHeightHandleIfLists()

            if pair < 64, model.audioState.safetyMuted & (1 << UInt64(pair)) != 0 {
                Button {
                    model.releaseSafetyMute(pair: pair)
                } label: {
                    Label("Safety mute", systemImage: "exclamationmark.octagon.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.red))
                }
                .buttonStyle(.plain)
                .help("Muted for safety: the level went far too high. Click to let these outputs play again.")
            }
            OutputControls(pair: pair)

            FaderArea { OutputFader(pair: pair) }

            LevelAndLoudness(db: volume.level <= 0 ? -.infinity : volumeDB, meterKey: "out-\(pair)") { model.router.pairLoudness(pair) }

            // Below the fader (as high as the other strips' footers): the volume keys and the
            // latency to these outputs.
            HStack(spacing: 4) {
                Toggle(isOn: Binding(get: { volume.followsVolumeKeys },
                                     set: { on in model.updateVolume(for: pair) { $0.followsVolumeKeys = on } }))
                {
                    Text("Volume keys").font(.caption).lineLimit(1)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help("The keyboard's volume keys change these outputs")
                Spacer(minLength: 0)
                PostFaderButton(chain: model.postChain(pair), hardwareVolume: model.pairUsesHardwareVolume(pair))
                OutputLatencyText(pair: pair)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, minHeight: stripFooterHeight, maxHeight: stripFooterHeight, alignment: .topLeading)
        }
        .modifier(StripBackground(highlighted: true, tint: model.pairColor(pair), key: "out-\(pair)"))
        .modifier(SelectableStrip(ref: .output(pair)))
        .contextMenu {
            SelectionMenu(ref: .output(pair))
            Button("Effects…") { model.showEffectsEditor(pair: pair) }
            #if !MINIMAL
                Button("Single view…") { model.showRack(pair: pair) }
            #endif
            Button("Post-fader effects…") { model.showEffectsEditor(pair: model.postChain(pair)) }
            Divider()
            let order = model.orderedOutputPairs
            let position = order.firstIndex(of: pair) ?? 0
            Button("Move left") { model.moveOutputStrip(pair, before: order[position - 1]) }
                .disabled(position == 0)
            Button("Move right") { model.moveOutputStrip(pair, before: order[position + 1]) }
                .disabled(position >= order.count - 1)
            Divider()
            MixGroupsMenu(mix: stripID)
            RecallSafeToggle(key: RouterModel.recallSafeKey(pair: pair))
        }
    }
}

/// The output strips' middles (pair → x in the group), for dropping one.
private struct OutputMiddles: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The outputs' brickwall limiter: off, or a ceiling no sample goes over (after the volume).
struct LimiterMenu: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    static let ceilings: [Double] = [0, -0.1, -0.3, -1, -3, -6, -12]

    var body: some View {
        let limit = model.volume(for: pair).limitDB
        Menu {
            Button {
                model.updateVolume(for: pair) { $0.limitDB = nil }
            } label: {
                if limit == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            Divider()
            ForEach(Self.ceilings, id: \.self) { db in
                let title = String(format: "%.1f dBFS", db)
                Button {
                    model.updateVolume(for: pair) { $0.limitDB = db }
                } label: {
                    if limit == db { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Text(limit.map { String(format: "Lim %.1f", $0) } ?? "Lim")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(limit == nil ? Color.secondary : Color.orange)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(limit.map { Text("Brickwall limiter: no sample goes over \(String(format: "%.1f", $0)) dBFS (after the volume)") }
            ?? Text("Brickwall limiter after the volume: off"))
    }
}

/// An output's or a mix's post-fader chain (after the fader: a meter, say), in the effects window.
struct PostFaderButton: View {
    @Environment(RouterModel.self) private var model
    let chain: Int
    var hardwareVolume = false

    var body: some View {
        let count = model.chain(for: chain).count
        Button {
            model.showEffectsEditor(pair: chain)
        } label: {
            Text(count > 0 ? "Post \(count)" : "Post")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(count > 0 && !model.isChainBypassed(chain) ? Color.accentColor : .secondary)
                .fixedSize()
        }
        .buttonStyle(.borderless)
        .help(hardwareVolume
            ? Text("Post-fader effects: after the volume, on what goes out (a meter, say) – they hear the level the interface plays at")
            : Text("Post-fader effects: after the volume, on what goes out (a meter, say)"))
    }
}

/// What an output pair plays: the stereo mix and the input mixes, each switched on or off here
/// (the same as the mixes' outputs menus).
struct PairSourcesMenu: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        Menu {
            ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.toggleMix(mix.id, onPair: pair)
                } label: {
                    if on {
                        Label(model.mixName(index), systemImage: "checkmark")
                    } else {
                        Text(model.mixName(index))
                    }
                }
            }
        } label: {
            Text(title).font(.caption).lineLimit(2)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .help("What these outputs play: the mixes (through the outputs' effect chain)")
    }

    private var title: String {
        var names: [String] = []
        for (index, mix) in model.inputMixes.enumerated() where mix.outputPairs.contains(pair) {
            names.append(model.mixName(index))
        }
        return names.isEmpty ? String(localized: "Nothing") : names.joined(separator: ", ")
    }
}
