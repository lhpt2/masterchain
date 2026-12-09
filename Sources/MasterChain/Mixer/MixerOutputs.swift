import AppKit
import Combine
import MasterChainCore
import SwiftUI

/// The outputs as strips (when shown): each pair with its effect chain, mute, volume and meters
/// (after the volume) – what the outputs play, as at a desk's master section.
struct OutputsGroup: View {
    @Environment(RouterModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .top, spacing: 4) {
            ForEach(model.chainPairs, id: \.self) { pair in
                OutputStrip(pair: pair)
            }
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

    /// The fader's scale in dB: up to +3 for room on the meters above 0 dB (the level stops at 0 dB, a gain of 1).
    private static let range: ClosedRange<Double> = -60 ... 1

    /// A stable ID for the strip's plugin views.
    private var stripID: UUID {
        UUID(uuidString: String(format: "0000FFFF-0000-0000-0000-%012d", pair)) ?? UUID()
    }

    private func db(_ level: Double) -> Double {
        level <= 0 ? Self.range.lowerBound : max(40 * log10(level), Self.range.lowerBound)
    }

    private func level(_ db: Double) -> Double {
        db <= Self.range.lowerBound + 0.01 ? 0 : min(pow(10, db / 40), 1)
    }

    var body: some View {
        let volume = model.volume(for: pair)
        let volumeDB = db(volume.level)
        VStack(spacing: 4) {
            StripHeader {
                Image(systemName: "hifispeaker.2").resizable().scaledToFit()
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
            HStack(spacing: 4) {
                MuteButton(muted: volume.muted) {
                    model.updateVolume(for: pair) { $0.muted.toggle() }
                }
                .midiLearnable(.output(pair), .mute)
                Toggle(isOn: Binding(get: { volume.mono }, set: { on in model.updateVolume(for: pair) { $0.mono = on } })) {
                    Text("Mono").font(.caption2.weight(.semibold))
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .tint(.orange)
                .help("Hear these outputs in mono ((L + R) / 2 on both), to check the mix – the routing stays as it is")
                LimiterMenu(pair: pair)
            }

            FaderArea {
                VerticalFader(db: volumeDB, range: Self.range,
                              help: model.pairUsesHardwareVolume(pair) ? Text("Volume of the outputs – the interface's own level, in its driver (as the volume keys set it; double-click: 0 dB)") : Text("Volume of the outputs (as the volume keys set it; double-click: 0 dB)"),
                              name: model.outputPairTitle(pair),
                              retroAccent: model.pairColor(pair) ?? .red)
                { db in
                    let new = level(db)
                    model.updateVolume(for: pair) { $0.level = new }
                }
                .midiLearnable(.output(pair), .volume)
                TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
                    let levels = model.outputMeters(pair)
                    let rms = model.outputRMS(pair)
                    VStack(spacing: 2) {
                        PeakReadout(level: max(levels.left, levels.right), key: "out-\(pair)")
                        HStack(spacing: 2) {
                            VerticalLevelMeter(level: levels.left, width: 6, rms: rms.left)
                            VerticalLevelMeter(level: levels.right, width: 6, rms: rms.right)
                            if model.mixerState.mixerShowsLoudness {
                                let loudness = model.router.pairLoudness(pair)
                                LoudnessMeter(momentary: loudness.momentary, shortTerm: loudness.shortTerm)
                            }
                        }
                        .meterTopExtra(14)
                    }
                }
                .frame(minHeight: 120)
            }
            .meterScale(Self.range, retro: true)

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
        .contextMenu {
            Button("Effects…") { model.showEffectsEditor(pair: pair) }
            #if !MINIMAL
                Button("Single view…") { model.showRack(pair: pair) }
            #endif
            Button("Post-fader effects…") { model.showEffectsEditor(pair: model.postChain(pair)) }
            Divider()
            RecallSafeToggle(key: RouterModel.recallSafeKey(pair: pair))
        }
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
                    model.updateMix(mix.id) { mix in
                        if on {
                            mix.outputPairs.removeAll { $0 == pair }
                            mix.pairRoutes[String(pair)] = nil
                        } else {
                            mix.outputPairs = (mix.outputPairs + [pair]).sorted()
                        }
                    }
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
