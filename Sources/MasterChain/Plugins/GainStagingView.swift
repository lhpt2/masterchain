import MasterChainCore
import SwiftUI

/// Horizontal peak meter from -60 to +6 dBFS; red from 0 dB (clipping).
struct LevelMeterBar: View {
    let level: Float
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let position = LevelMeter.meterPosition(level)
            let zero = LevelMeter.meterPosition(1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(LinearGradient(stops: [
                        .init(color: .green, location: 0),
                        .init(color: .green, location: 0.7),
                        .init(color: .yellow, location: zero - 0.03),
                        .init(color: .red, location: zero),
                    ], startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: geo.size.width * position)
                    }
                // 0 dB mark.
                Rectangle()
                    .fill(Color.primary.opacity(0.5))
                    .frame(width: 1)
                    .offset(x: geo.size.width * zero)
            }
        }
        .frame(height: height)
        .accessibilityLabel(Text("Level"))
        .accessibilityValue(Text(String(format: "%.1f dB", LevelMeter.decibels(level))))
    }
}

/// Input and output meters of an effect, updated 30 times a second.
struct EffectMeters: View {
    @Environment(RouterModel.self) private var model
    let slotID: UUID
    var compact = false

    var body: some View {
        TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
            let levels: (input: Float, output: Float) = model.meterLevels(slotID) ?? (input: Float(0), output: Float(0))
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                meter("In", levels.input)
                meter("Out", levels.output)
            }
        }
    }

    private func meter(_ label: LocalizedStringKey, _ level: Float) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
            LevelMeterBar(level: level, height: compact ? 4 : 6)
            if !compact {
                Text(level > 0 ? String(format: "%.1f", LevelMeter.decibels(level)) : "–∞")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(level >= 1 ? Color.red : Color.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }
}

/// "Out = In": sets an effect's output gain once so it is as loud as its input (unlike the
/// chain's auto gain, which keeps correcting). Below it, what a click would change: the gain
/// difference, or a check mark when the effect is already matched.
struct LevelMatchButton: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    let pair: Int

    var body: some View {
        VStack(spacing: 1) {
            Button {
                model.matchOutputLevel(slot: slot.id, in: pair)
            } label: {
                Text("Out = In")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(slot.bypassed)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                hint
            }
        }
        .help("Level match: sets Out once so the effect is as loud as its input (measured over the last few seconds). Auto gain, in contrast, corrects the whole chain all the time.")
    }

    @ViewBuilder
    private var hint: some View {
        if slot.bypassed {
            Text(" ").font(.caption2)
        } else if let target = model.matchingOutputGain(slot.id) {
            let change = target - slot.outputGain
            if abs(change) < 0.3 {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.green)
            } else {
                Text(String(format: "%+.1f dB", change))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("no signal")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

/// Input and output gain knobs with meters for one effect slot.
struct GainStagingStrip: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    let pair: Int
    var compact = false

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 8 : 12) {
            // Input: its gain, and "Out = In" (it sets the output gain from what comes in).
            gainKnob("In", name: "Input gain", value: slot.inputGain) { model.setGain(input: $0, slot: slot.id, in: pair) }
            LevelMatchButton(slot: slot, pair: pair)
            EffectMeters(slotID: slot.id, compact: compact)
                .frame(minWidth: 80)
            // Output: dry/wet, then its gain (as plugins usually have it: the mix at the output).
            WetKnob(slot: slot, pair: pair)
            gainKnob("Out", name: "Output gain", value: slot.outputGain) { model.setGain(output: $0, slot: slot.id, in: pair) }
        }
        .opacity(slot.bypassed ? 0.5 : 1)
    }

    private func gainKnob(_ label: LocalizedStringKey, name: LocalizedStringKey, value: Double, set: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            Knob(value: Binding(get: { value }, set: { set(($0 * 2).rounded() / 2) }),
                 range: EffectSlot.gainRange, defaultValue: 0, name: Text(name), unit: "dB")
                .help(Text("Gain in dB. Drag up or down or scroll (⌥: fine), double-click for 0 dB."))
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value == 0 ? "0 dB" : String(format: "%+.1f dB", value))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(value == 0 ? Color.secondary : Color.primary)
        }
        .frame(width: 52)
    }
}

/// Dry/wet of an effect: a knob 0–100 % (double-click: 100 %, fully wet).
struct WetKnob: View {
    @Environment(RouterModel.self) private var model
    let slot: EffectSlot
    let pair: Int

    var body: some View {
        VStack(spacing: 2) {
            Knob(value: Binding(get: { slot.wet * 100 }, set: { model.setWet($0.rounded() / 100, slot: slot.id, in: pair) }),
                 range: 0 ... 100, defaultValue: 100, name: Text("Dry/Wet"), unit: "%")
                .help(Text("Dry/wet: how much of the effect is heard (0 %: only the input, 100 %: only the effect). Drag up or down or scroll (⌥: fine), double-click for 100 %."))
            Text("Dry/Wet").font(.caption2).foregroundStyle(.secondary)
            Text("\(Int((slot.wet * 100).rounded())) %")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(slot.wet >= 1 ? Color.secondary : Color.primary)
        }
        .frame(width: 52)
    }
}

/// Automatic gain compensation for a pair's whole chain, with the current correction.
struct AutoGainToggle: View {
    @Environment(RouterModel.self) private var model
    let pair: Int

    var body: some View {
        HStack(spacing: 4) {
            Toggle("Auto gain", isOn: Binding(
                get: { model.isAutoGainOn(pair) },
                set: { model.setAutoGain($0, for: pair) },
            ))
            .toggleStyle(.checkbox)
            .help("Keeps the chain's output as loud as its input, so effects don't change the overall level")
            if model.isAutoGainOn(pair) {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let db = model.autoGainDB(pair)
                    Text(abs(db) < 0.05 ? "±0.0 dB" : String(format: "%+.1f dB", db))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 58, alignment: .leading)
                }
            }
        }
        .fixedSize()
        .disabled(model.chain(for: pair).isEmpty || model.isChainBypassed(pair))
    }
}

/// The scale of the fader beside a meter: the meter shows levels where the fader's scale has
/// them (same curve, range and height). `inset`: from the fader's ends to its -∞ and top marks;
/// `topExtra`: how far the meter's top is below the fader's (a peak readout above it).
struct MeterScale {
    var range: ClosedRange<Double>
    var inset: CGFloat
    var topExtra: CGFloat = 0

    /// Height of a level (linear) in a meter this high; 0 at the bottom of the range.
    func height(_ level: Float, in meterHeight: CGFloat) -> CGFloat {
        guard level > 0 else { return 0 }
        let db = 20 * log10(Double(level))
        guard db > range.lowerBound else { return 0 }
        let travel = max(meterHeight + topExtra - 2 * inset, 1)
        // Over the fader's top: on along the same curve, up to the meter's own top.
        let top = pow(10, range.upperBound / 20)
        let bottom = pow(pow(10, range.lowerBound / 20) / top, 0.25)
        let position = max(0, (pow(pow(10, db / 20) / top, 0.25) - bottom) / (1 - bottom))
        return min(meterHeight, inset + travel * position)
    }
}

private struct MeterScaleKey: EnvironmentKey {
    static let defaultValue: MeterScale? = nil
}

extension EnvironmentValues {
    /// Set around a fader and its meters: the meters follow the fader's scale.
    var meterScale: MeterScale? {
        get { self[MeterScaleKey.self] }
        set { self[MeterScaleKey.self] = newValue }
    }
}

extension View {
    /// The meters in here follow this fader's scale.
    func meterScale(_ range: ClosedRange<Double>, retro: Bool) -> some View {
        environment(\.meterScale, MeterScale(range: range, inset: VerticalFader.thumbHeight(retro: retro) / 2))
    }

    /// The meters in here start this far below the fader's top (a readout above them).
    func meterTopExtra(_ extra: CGFloat) -> some View {
        transformEnvironment(\.meterScale) { $0?.topExtra = extra }
    }
}

/// Vertical meter from -60 to +6 dBFS (bottom to top), or on the fader's scale beside it
/// (`meterScale`); red from 0 dB. The peak, with a peak
/// hold (the highest peak held for a moment, then falling; red when it reached 0 dB) and, where
/// given, the RMS level as the solid bar (the peak lighter above it).
struct VerticalLevelMeter: View {
    @Environment(\.meterScale) private var scale
    let level: Float
    var width: CGFloat = 8
    /// The RMS level (linear); nil: the peak alone.
    var rms: Float?
    @State private var hold: Float = 0
    @State private var holdTime = Date.distantPast
    /// How long the peak hold stays before it falls (20 dB a second).
    static let holdSeconds: TimeInterval = 1.5

    private func held(at now: Date) -> Float {
        let falling = now.timeIntervalSince(holdTime) - Self.holdSeconds
        guard falling > 0 else { return hold }
        return hold * Float(pow(10, -min(falling, 5)))
    }

    /// A level's height in a meter this high.
    private func y(_ level: Float, _ height: CGFloat) -> CGFloat {
        scale?.height(level, in: height) ?? height * LevelMeter.meterPosition(level)
    }

    private func gradient(_ height: CGFloat) -> some View {
        let zero = height > 0 ? y(1, height) / height : 0
        return Capsule().fill(LinearGradient(stops: [
            .init(color: .green, location: 0),
            .init(color: .green, location: 0.7),
            .init(color: .yellow, location: zero - 0.03),
            .init(color: .red, location: zero),
        ], startPoint: .bottom, endPoint: .top))
    }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let zero = height > 0 ? y(1, height) / height : 0
            let peakHold = held(at: Date())
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.secondary.opacity(0.2))
                gradient(height)
                    .opacity(rms == nil ? 1 : 0.4)
                    .mask(alignment: .bottom) {
                        Rectangle().frame(height: y(level, height))
                    }
                if let rms {
                    gradient(height).mask(alignment: .bottom) {
                        Rectangle().frame(height: y(rms, height))
                    }
                }
                // 0 dB mark.
                Rectangle()
                    .fill(Color.primary.opacity(0.5))
                    .frame(height: 1)
                    .offset(y: -height * zero)
                // The peak hold.
                if y(peakHold, height) > 0 {
                    Rectangle()
                        .fill(peakHold >= 1 ? Color.red : Color.primary.opacity(0.85))
                        .frame(height: 2)
                        .offset(y: 1 - y(peakHold, height))
                }
            }
        }
        .frame(width: width)
        .onChange(of: level, initial: true) { _, new in
            let now = Date()
            if new >= held(at: now) {
                hold = new
                holdTime = now
            }
        }
        .accessibilityLabel(Text("Level"))
        .accessibilityValue(Text(String(format: "%.1f dB", LevelMeter.decibels(level))))
    }
}

/// The loudness (EBU R 128) on the meters' scale: the momentary loudness (400 ms) as the bar, the
/// short-term one (3 s) as the line.
struct LoudnessMeter: View {
    @Environment(\.meterScale) private var scale
    let momentary: Float?
    let shortTerm: Float?
    var width: CGFloat = 5

    static func position(_ lufs: Float) -> Double {
        LevelMeter.meterPosition(pow(10, lufs / 20))
    }

    private func y(_ lufs: Float, _ height: CGFloat) -> CGFloat {
        scale?.height(pow(10, lufs / 20), in: height) ?? height * Self.position(lufs)
    }

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.secondary.opacity(0.2))
                if let momentary {
                    Capsule()
                        .fill(Color.cyan.opacity(0.85))
                        .frame(height: y(momentary, height))
                }
                if let shortTerm {
                    Rectangle()
                        .fill(Color.primary.opacity(0.9))
                        .frame(height: 2)
                        .offset(y: 1 - y(shortTerm, height))
                }
            }
        }
        .frame(width: width)
        .help(Text("Loudness (EBU R 128): short-term (3 s) \(LevelAndLoudness.text(shortTerm)) LUFS, momentary (400 ms) \(LevelAndLoudness.text(momentary)) LUFS"))
        .accessibilityElement()
        .accessibilityLabel(Text("Loudness"))
        .accessibilityValue(Text(LevelAndLoudness.text(shortTerm) + " LUFS"))
    }
}

/// One side of a plugin window's gain staging: input (left) or output (right).
/// Gain knob, value, a vertical meter; "Out = In" on the input side, dry/wet on the output side.
struct GainStagingSideStrip: View {
    enum Side { case input, output }

    @Environment(RouterModel.self) private var model
    let slotID: UUID
    let side: Side

    static let width: CGFloat = 64
    /// Below this height (for the meter area), the strip shows a ring meter instead of a bar.
    static let minimumBarMeterHeight: CGFloat = 110

    var body: some View {
        if let found = model.locateSlot(slotID) {
            let pair = found.pair
            let slot = found.slot
            let value = side == .input ? slot.inputGain : slot.outputGain
            VStack(spacing: 6) {
                Text(side == .input ? "In" : "Out")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Knob(value: Binding(
                    get: { value },
                    set: { db in
                        let rounded = (db * 2).rounded() / 2
                        if side == .input {
                            model.setGain(input: rounded, slot: slotID, in: pair)
                        } else {
                            model.setGain(output: rounded, slot: slotID, in: pair)
                        }
                    },
                ), range: EffectSlot.gainRange, defaultValue: 0,
                name: side == .input ? Text("Input gain") : Text("Output gain"), unit: "dB")
                    .help(Text("Gain in dB. Drag up or down or scroll (⌥: fine), double-click for 0 dB."))
                Text(value == 0 ? "0 dB" : String(format: "%+.1f", value))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(value == 0 ? Color.secondary : Color.primary)

                // A vertical meter when there is room for it; a ring meter in low windows.
                GeometryReader { geo in
                    TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
                        let levels: (input: Float, output: Float) = model.meterLevels(slotID) ?? (0, 0)
                        let level = side == .input ? levels.input : levels.output
                        if geo.size.height >= Self.minimumBarMeterHeight {
                            VStack(spacing: 4) {
                                VerticalLevelMeter(level: level)
                                    .frame(maxHeight: .infinity)
                                Text(level > 0 ? String(format: "%.1f", LevelMeter.decibels(level)) : "–∞")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(level >= 1 ? Color.red : Color.secondary)
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        } else {
                            let side = min(44, geo.size.width, geo.size.height)
                            CircularLevelMeter(level: level)
                                .frame(width: side, height: side)
                                .frame(width: geo.size.width, height: geo.size.height)
                        }
                    }
                }
                // Room at least for the ring meter (in a rack the strip is only as high as its
                // contents: the meter overlapped the dry/wet knob then).
                .frame(minHeight: 48)
                .layoutPriority(1)

                // "Out = In" with the input (it sets the output from what comes in), dry/wet
                // with the output.
                if side == .input {
                    LevelMatchButton(slot: slot, pair: pair)
                } else {
                    WetKnob(slot: slot, pair: pair)
                }
            }
            .padding(.vertical, 10)
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .background(model.viewState.glassWindows ? Color.clear : Color(nsColor: .windowBackgroundColor))
            .opacity(slot.bypassed ? 0.5 : 1)
        }
    }
}

/// Ring meter for low windows: fills clockwise over 270° from bottom left (-60 dB) to bottom
/// right (+6 dB), green → yellow → red, with the level in dB in the middle.
struct CircularLevelMeter: View {
    let level: Float

    var body: some View {
        let position = LevelMeter.meterPosition(level)
        let zero = LevelMeter.meterPosition(1)
        let color: Color = position >= zero ? .red : position >= zero - 0.08 ? .yellow : .green
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: 0.75 * position)
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
            // 0 dB mark.
            Capsule()
                .fill(Color.primary.opacity(0.5))
                .frame(width: 1.5, height: 7)
                .offset(y: -18)
                .rotationEffect(.degrees(-135 + 270 * zero))
            Text(level > 0 ? String(format: "%.0f", LevelMeter.decibels(level)) : "–∞")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(level >= 1 ? Color.red : Color.secondary)
        }
        .padding(3)
        .accessibilityLabel(Text("Level"))
        .accessibilityValue(Text(String(format: "%.1f dB", LevelMeter.decibels(level))))
    }
}
