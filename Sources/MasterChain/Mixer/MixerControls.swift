import AppKit
import Combine
import MasterChainCore
import MasterChainModel
import SwiftUI

/// A strip's fader and meters: the same height in all strips (about 60 % of the panel with the
/// controls around it).
struct FaderArea<Content: View>: View {
    @Environment(\.stripTopHeight) private var height
    @Environment(\.stripPanelHeight) private var panelHeight
    @ViewBuilder let content: Content

    var body: some View {
        // Its height when there is room; in a low mixer (effects lists hidden) all the room up
        // to the FX bar, so nothing runs out at the bottom.
        HStack(alignment: .bottom, spacing: 4) { content }
            .frame(minHeight: 30, maxHeight: panelHeight < stripListsHiddenBelow ? .infinity : height)
            .layoutPriority(1)
    }
}

/// Above a strip's pan control: drag to change the height of all faders together (like the
/// strips' width at their edge), double-click (or its menu) for the usual height.
struct FaderHeightHandle: View {
    @Environment(RouterModel.self) private var model
    @Environment(\.stripTopHeight) private var height
    @Environment(\.stripPanelHeight) private var panelHeight
    /// The fader's height when the handle was grabbed.
    @State private var dragStart: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(active ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: 36, height: active ? 4 : 3)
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
                if dragStart == nil {
                    NSCursor.arrow.set()
                }
            }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                NSCursor.resizeUpDown.set()
                let start = dragStart ?? height
                dragStart = start
                // Up: longer faders (they keep their bottom).
                model.mixerState.mixerFaderDragShare = RouterModel.mixerFaderShare(height: start - drag.translation.height, panel: panelHeight)
            }
            .onEnded { _ in
                if let share = model.mixerState.mixerFaderDragShare {
                    model.mixerState.mixerFaderShare = share
                }
                model.mixerState.mixerFaderDragShare = nil
                dragStart = nil
                if !hovering {
                    NSCursor.arrow.set()
                }
            })
        .onTapGesture(count: 2) { model.mixerState.mixerFaderShare = RouterModel.defaultMixerFaderShare }
        .contextMenu {
            Button("Reset fader height") { model.mixerState.mixerFaderShare = RouterModel.defaultMixerFaderShare }
        }
        .help("Drag to change the height of all faders; double-click for their usual height")
    }

    private var active: Bool {
        hovering || dragStart != nil
    }
}

/// The fader height handle only when the effects lists are shown (else the faders take all the
/// room anyway).
struct FaderHeightHandleIfLists: View {
    @Environment(\.stripPanelHeight) private var panelHeight

    var body: some View {
        if panelHeight >= stripListsHiddenBelow {
            FaderHeightHandle()
        }
    }
}

// MARK: Strip parts

/// A vertical fader in dB, like a mixing desk's: finer around 0 dB, coarser down low.
/// Moved only by dragging its knob (it follows the mouse from where it was grabbed, without
/// jumping); a click elsewhere does nothing. Double-click anywhere on it for 0 dB. A dB scale
/// at its left; its tooltip shows the value.
struct VerticalFader: View {
    @Environment(RouterModel.self) private var model
    let db: Double
    let range: ClosedRange<Double>
    /// What it sets (the tooltip, after the value).
    var help: Text = .init(verbatim: "")
    /// Whose level it is, for VoiceOver ("Music"); empty: "Level".
    var name: String = ""
    /// A desk's fader cap (mixes, stereo mix) with its line in this color; nil: a plain one.
    var retroAccent: Color?
    /// While dragged: takes the value straight to the engine (true), the model gets it when the
    /// fader is let go (`onChange`) – the mixer isn't drawn anew on every step. Nil or false:
    /// every step through `onChange`.
    var live: ((Double) -> Bool)?
    let onChange: (Double) -> Void

    /// The value while dragged live (`live`), shown instead of `db`.
    @State private var liveDB: Double?

    /// What it shows: the live value while dragged, else the model's.
    private var shown: Double {
        liveDB ?? db
    }

    /// The scale's marks (those in the range; the bottom one is -∞).
    private static let marks: [Double] = [12, 6, 0, -6, -12, -24, -40]
    private let scaleWidth: CGFloat = 18
    private let trackWidth: CGFloat = 26

    private var thumbHeight: CGFloat {
        Self.thumbHeight(retro: retroAccent != nil)
    }

    static func thumbHeight(retro: Bool) -> CGFloat {
        retro ? 42 : 14
    }

    /// How far around the knob a grab still counts.
    private let grabSlop: CGFloat = 3

    /// ⌥ or ⇧ held while dragging: this much finer.
    private static let fineFactor = 0.1
    /// How close to 0 dB (part of the travel) the knob stays at 0 dB, when not fine.
    private static let detent = 0.012

    private enum Drag: Equatable {
        /// Grabbed at the knob: the value when it was grabbed (for the change shown while
        /// dragging); where the mouse and the knob were when the drag (or its fine part) began.
        case knob(startDB: Double, anchorY: CGFloat, anchorPosition: Double, fine: Bool)
        /// Started elsewhere: ignored.
        case elsewhere
    }

    @State private var drag: Drag?

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.height - thumbHeight, 1)
            let position = FaderCurve.position(shown, range: range)
            HStack(spacing: 0) {
                scale(height: geo.size.height, travel: travel)
                    .frame(width: scaleWidth)
                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.3))
                        .frame(width: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // 0 dB mark.
                    Rectangle()
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 16, height: 1)
                        .offset(y: -(thumbHeight / 2 + travel * CGFloat(FaderCurve.position(0, range: range))))
                    thumb
                        .offset(y: -travel * position)
                    // While dragged: the value right above the knob, and how much it changed.
                    if case let .knob(startDB, _, _, _) = drag {
                        Text(Self.dragReadout(shown, from: startDB, range: range))
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .fixedSize()
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                            .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
                            .offset(y: -travel * position - thumbHeight - 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(knobDrag(height: geo.size.height, travel: travel, position: position))
                .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
                .frame(width: trackWidth)
            }
        }
        .frame(width: scaleWidth + trackWidth)
        // Above the meters beside it: the value shown while dragging reaches over them.
        .zIndex(1)
        .help(helpText)
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityLabel(name.isEmpty ? Text("Level") : Text(verbatim: name))
        .accessibilityValue(Text(shown <= range.lowerBound ? String(localized: "Off") : String(format: "%+.1f dB", shown)))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(shown + (direction == .increment ? 1 : -1), range.lowerBound), range.upperBound))
        }
    }

    /// The knob: a retro cap or a plain one.
    private var thumb: some View {
        Group {
            if let retroAccent {
                RetroFaderCap(accent: retroAccent, glass: model.viewState.glassWindows)
                    .frame(width: 28, height: thumbHeight)
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(nsColor: .controlColor))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.6)))
                    .overlay(Rectangle().fill(Color.primary.opacity(0.6)).frame(height: 1))
                    .frame(width: 24, height: thumbHeight)
                    .shadow(radius: 1, y: 1)
            }
        }
    }

    private var helpText: Text {
        let value = Text(Self.valueText(shown, range: range) + " dB")
        let fine = Text("⌥ or ⇧ while dragging: fine.")
        return value + Text(verbatim: " – ") + help + Text(verbatim: " ") + fine
    }

    /// Dragging the knob (grabbed elsewhere: ignored), with ⌥/⇧ fine and a detent at 0 dB.
    private func knobDrag(height: CGFloat, travel: CGFloat, position: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let fine = !NSEvent.modifierFlags.intersection([.option, .shift]).isEmpty
                if drag == nil {
                    // The knob's center, from the top.
                    let center = height - thumbHeight / 2 - travel * position
                    let offset = value.startLocation.y - center
                    drag = abs(offset) <= thumbHeight / 2 + grabSlop
                        ? .knob(startDB: shown, anchorY: value.startLocation.y, anchorPosition: position, fine: fine) : .elsewhere
                }
                guard case .knob(let startDB, var anchorY, var anchorPosition, let wasFine) = drag else { return }
                // Fine on or off: it goes on from where it is.
                if fine != wasFine {
                    anchorY = value.location.y
                    anchorPosition = position
                    drag = .knob(startDB: startDB, anchorY: anchorY, anchorPosition: anchorPosition, fine: fine)
                }
                model.faderDragging = true
                let moved = Double((anchorY - value.location.y) / travel) * (fine ? Self.fineFactor : 1)
                let new = min(max(anchorPosition + moved, 0), 1)
                // A detent at 0 dB.
                let unity = FaderCurve.position(0, range: range)
                let newDB = !fine && range.contains(0) && abs(new - unity) < Self.detent ? 0 : FaderCurve.decibels(at: new, range: range)
                if let live, live(newDB) {
                    liveDB = newDB
                } else {
                    // Not live (any more): the model from here on.
                    liveDB = nil
                    onChange(newDB)
                }
            }
            .onEnded { _ in
                // Only a value really dragged to goes to the model: a click (of a double-click,
                // which sets 0 dB) leaves it as it is.
                if case .knob(let startDB, _, _, _) = drag, let held = liveDB, held != startDB {
                    onChange(held)
                }
                liveDB = nil
                drag = nil
                model.endFaderMovement()
            }
    }

    /// The scale: a tick and the value at each mark, at the knob's center for that value.
    private func scale(height: CGFloat, travel: CGFloat) -> some View {
        let values = Self.marks.filter { range.contains($0) && $0 > range.lowerBound } + [range.lowerBound]
        return ZStack(alignment: .topTrailing) {
            ForEach(values, id: \.self) { value in
                let y = height - thumbHeight / 2 - travel * FaderCurve.position(value, range: range)
                HStack(spacing: 1) {
                    Text(Self.scaleText(value, range: range))
                        .font(.system(size: 8).monospacedDigit())
                        .foregroundStyle(value == 0 ? Color.primary.opacity(0.7) : Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    Rectangle()
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 3, height: 1)
                }
                .frame(height: 10)
                .offset(y: y - 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func scaleText(_ value: Double, range: ClosedRange<Double>) -> String {
        if value <= range.lowerBound {
            return "-∞"
        }
        return value > 0 ? "+\(Int(value))" : "\(Int(value))"
    }

    /// The change during a drag in dB, with its sign ("±∞" to or from the bottom).
    static func changeText(from start: Double, to db: Double, range: ClosedRange<Double>) -> String {
        if start <= range.lowerBound, db <= range.lowerBound {
            return "0.0"
        }
        if start <= range.lowerBound {
            return "+∞"
        }
        if db <= range.lowerBound {
            return "-∞"
        }
        return String(format: "%+.1f", db - start)
    }

    /// While dragged: the value and how much it changed (in steps: one expression of plain
    /// strings took the compiler too long).
    static func dragReadout(_ db: Double, from startDB: Double, range: ClosedRange<Double>) -> String {
        let value: String = valueText(db, range: range)
        let change: String = changeText(from: startDB, to: db, range: range)
        return "\(value) dB  Δ \(change) dB"
    }

    /// The value as in the tooltip: "-∞" at the bottom, else with one decimal and its sign.
    static func valueText(_ db: Double, range: ClosedRange<Double>) -> String {
        db <= range.lowerBound ? "-∞" : String(format: "%+.1f", db)
    }

}

/// A strip's value row: its level in dB and, when shown (Settings → Mixer), its loudness –
/// short-term (3 s) in LUFS, the momentary one (400 ms) in the tooltip. Read four times a second
/// (enough for a number; little work for the interface).
struct LevelAndLoudness: View {
    @Environment(RouterModel.self) private var model
    /// The fader's position (in the tooltip).
    let db: Double
    /// The strip's meter (its key in `meters`): the level shown is what goes out.
    let meterKey: String
    /// The loudness now (momentary, short-term; nil: silent).
    let loudness: () -> (momentary: Float?, shortTerm: Float?)

    var body: some View {
        HStack(spacing: 4) {
            OutgoingLevelText(meterKey: meterKey, fader: db)
            if model.mixerState.mixerShowsLoudness {
                Spacer(minLength: 2)
                Ticking(.quarter) {
                    let value = loudness()
                    Text(Self.text(value.shortTerm) + " LUFS")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(Text("Loudness"))
                        .accessibilityValue(Text(Self.text(value.shortTerm) + " LUFS"))
                }
                .help(Text("Loudness (EBU R 128), short-term (3 s)"))
            }
        }
    }

    static func text(_ lufs: Float?) -> String {
        lufs.map { String(format: "%.1f", $0) } ?? "–"
    }
}

/// Under a fader: the level that goes out of the strip now (its meter's peak, falling as the
/// meter does), in dBFS – not the fader's position (that is in the tooltip). Read ten times a
/// second from what the meters read (they take the engine's peaks; reading them here too would
/// take them away from the meters).
struct OutgoingLevelText: View {
    @Environment(RouterModel.self) private var model
    let meterKey: String
    /// The fader's position in dB.
    let fader: Double
    /// Gains after the meter's value (a source's level and pan in the mix).
    var gains: (left: Float, right: Float) = (1, 1)

    var body: some View {
        Ticking(.tenth) {
            let level = model.meters.level(meterKey).map { max($0.left * gains.left, $0.right * gains.right) } ?? 0
            Text((level > 0.000_01 ? String(format: "%.1f", LevelMeter.decibels(level)) : "-∞") + " dB")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Level"))
                .accessibilityValue(Text((level > 0.000_01 ? String(format: "%.1f", LevelMeter.decibels(level)) : "-∞") + " dB"))
        }
        // Outside the ten-times-a-second refresh: a tooltip set anew each time costs AppKit.
        .help(Text("Level going out now (peak, dBFS) – fader at \(fader <= MixSource.gainRange.lowerBound ? "-∞" : String(format: "%+.1f", fader)) dB"))
    }
}

struct DecibelText: View {
    let db: Double

    var body: some View {
        Text((db <= MixSource.gainRange.lowerBound ? "-∞" : String(format: "%+.1f", db)) + " dB")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

struct SoloButton: View {
    let solo: Bool
    let help: Text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("S")
                .font(.caption.weight(.bold))
                .frame(width: 30, height: 18)
                .foregroundStyle(solo ? Color.black : Color.primary)
                .background(RoundedRectangle(cornerRadius: 3).fill(solo ? Color.yellow : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct MuteButton: View {
    let muted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("M")
                .font(.caption.weight(.bold))
                .frame(width: 30, height: 18)
                .foregroundStyle(muted ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 3).fill(muted ? Color.red : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help(muted ? Text("Muted – click to hear it") : Text("Mute"))
    }
}

/// Pan (mono) or balance (stereo): a small horizontal slider. Drag to change; a double-click
/// or a click with the middle mouse button (wheel) sets it to the middle.
struct PanControl: View {
    let pan: Double
    let stereo: Bool
    /// Whose it is, for VoiceOver.
    var name = ""
    let onChange: (Double) -> Void

    var body: some View {
        VStack(spacing: 1) {
            GeometryReader { geo in
                let width = max(geo.size.width - 10, 1)
                let x = 5 + width * (min(max(pan, -1), 1) + 1) / 2
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 3)
                    // From the middle to the value.
                    Capsule().fill(Color.accentColor)
                        .frame(width: abs(x - geo.size.width / 2), height: 3)
                        .offset(x: min(x, geo.size.width / 2))
                    Rectangle().fill(Color.secondary.opacity(0.7)).frame(width: 1, height: 7)
                        .offset(x: geo.size.width / 2)
                    Circle().fill(Color(nsColor: .controlColor))
                        .overlay(Circle().stroke(Color.secondary.opacity(0.7)))
                        .frame(width: 10, height: 10)
                        .offset(x: x - 5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let value = (drag.location.x - 5) / width * 2 - 1
                    let clamped = Double(min(max(value, -1), 1))
                    onChange(abs(clamped) < 0.04 ? 0 : clamped)
                })
                .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
                .overlay(MiddleClick { onChange(0) })
            }
            .frame(height: 12)
            Text(text)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .onTapGesture(count: 2) { onChange(0) }
        }
        .frame(height: 24)
        .help(stereo ? Text("Balance (double-click or middle-click: middle)") : Text("Pan (double-click or middle-click: middle)"))
        .accessibilityElement()
        .accessibilityLabel((stereo ? Text("Balance") : Text("Pan")) + Text(verbatim: name.isEmpty ? "" : ", " + name))
        .accessibilityValue(Text(text))
        .accessibilityAdjustableAction { direction in
            onChange(min(max(pan + (direction == .increment ? 0.1 : -0.1), -1), 1))
        }
    }

    private var text: String {
        let percent = Int((pan * 100).rounded())
        if percent == 0 {
            return "C"
        }
        return percent < 0 ? "\(-percent)L" : "\(percent)R"
    }
}

/// Catches clicks with the middle mouse button (SwiftUI has no gesture for them); other clicks
/// go through to the views below.
struct MiddleClick: NSViewRepresentable {
    let action: () -> Void

    final class CatcherView: NSView {
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Only take the event while it is a middle click.
            guard let event = NSApp.currentEvent,
                  [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains(event.type) else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 {
                action()
            } else {
                super.otherMouseDown(with: event)
            }
        }
    }

    func makeNSView(context _: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context _: Context) {
        view.action = action
    }
}

/// A source's level in the mix: after its chain, times its level and pan here. One channel (a
/// multichannel source's strip): one meter.
struct SourceMeters: View {
    @Environment(RouterModel.self) private var model
    let mixID: UUID
    let source: MixSource
    var single = false

    var body: some View {
        Ticking(.meter) {
            let levels = model.sourceMeters(source, in: mixID)
            let gains = source.channelGains
            if model.mixerState.sourceMeterDetail, let index = model.sourceIndex(source.chainKey) {
                // With RMS and loudness (after its chain, before its level in the mix).
                let rms = model.router.sourceRMS(index)
                HStack(spacing: 2) {
                    if single {
                        VerticalLevelMeter(level: max(levels.left * gains.left, levels.right * gains.right), width: 7,
                                           rms: max(rms.left * gains.left, rms.right * gains.right))
                    } else {
                        VerticalLevelMeter(level: levels.left * gains.left, width: 5, rms: rms.left * gains.left)
                        VerticalLevelMeter(level: levels.right * gains.right, width: 5, rms: rms.right * gains.right)
                    }
                    let loudness = model.router.sourceLoudness(index)
                    LoudnessMeter(momentary: loudness.momentary, shortTerm: loudness.shortTerm)
                }
            } else {
                HStack(spacing: 2) {
                    if single {
                        VerticalLevelMeter(level: max(levels.left * gains.left, levels.right * gains.right), width: 7)
                    } else {
                        VerticalLevelMeter(level: levels.left * gains.left, width: 5)
                        VerticalLevelMeter(level: levels.right * gains.right, width: 5)
                    }
                }
            }
        }
        .frame(minHeight: 120)
    }
}

/// Above a strip's meters: the highest peak since the last click (in dBFS), red once it reached
/// over 0 dBFS (a limiter at 0 dB reaches it, not over) – a clip lamp that stays lit until clicked, whatever the meters did since.
struct PeakReadout: View {
    @Environment(RouterModel.self) private var model
    let level: Float
    /// Its key in `ViewState.clips`.
    let key: String
    @State private var highest: Float = 0

    private var clipped: Bool {
        model.viewState.clips.contains(key)
    }

    var body: some View {
        Text(highest > 0.000_01 ? String(format: "%.1f", LevelMeter.decibels(highest)) : "–")
            .font(.system(size: 9, weight: .semibold).monospacedDigit())
            .foregroundStyle(clipped ? Color.white : Color.secondary)
            .padding(.horizontal, 3)
            .frame(minWidth: 26, minHeight: 12, maxHeight: 12)
            .background(Capsule().fill(clipped ? Color.red : Color.secondary.opacity(0.15)))
            .contentShape(Capsule())
            .onTapGesture {
                highest = 0
                model.viewState.clips.remove(key)
            }
            .onChange(of: level, initial: true) { _, new in
                if new > highest {
                    highest = new
                }
                if new > 1, !clipped {
                    model.viewState.clips.insert(key)
                }
            }
            // reset elsewhere too (the menu): the readout starts anew
            .onChange(of: clipped) {
                _, now in if !now {
                    highest = 0
                }
            }
            .help(Text("Highest peak since the last click (dBFS); red: it reached 0 dBFS. Click to reset."))
            .accessibilityLabel(Text("Peak"))
            .accessibilityValue(Text(clipped ? String(localized: "Clipped") : String(format: "%.1f dB", LevelMeter.decibels(highest))))
    }
}

/// The mix's level, left and right.
struct MixMeters: View {
    @Environment(RouterModel.self) private var model
    let index: Int

    var body: some View {
        Ticking(.meter) {
            // A multichannel mix: a meter per channel (its fader sets them all).
            let channels = model.mixChannelMeters(index)
            let levels = channels.map { c in (left: c.map(\.peak).max() ?? 0, right: Float(0)) } ?? model.mixMeters(index)
            let rms = model.router.mixRMS(index)
            VStack(spacing: 2) {
                PeakReadout(level: max(levels.left, levels.right), key: "mix-\(index)")
                HStack(spacing: channels == nil ? 2 : 1) {
                    if let channels {
                        ForEach(channels.indices, id: \.self) { channel in
                            VerticalLevelMeter(level: channels[channel].peak, width: channels.count > 6 ? 3 : 4,
                                               rms: channels[channel].rms)
                        }
                    } else {
                        VerticalLevelMeter(level: levels.left, width: 6, rms: rms.left)
                        VerticalLevelMeter(level: levels.right, width: 6, rms: rms.right)
                    }
                    if model.mixerState.mixerShowsLoudness {
                        let loudness = model.router.mixLoudness(index)
                        LoudnessMeter(momentary: loudness.momentary, shortTerm: loudness.shortTerm)
                    }
                }
                .meterTopExtra(14)
            }
        }
        .frame(minHeight: 120)
    }
}

/// A mixing desk's fader cap, as on older consoles: long, light, shaped for the fingertip (two
/// hollows, falling towards a line across its middle – red, or the strip's color with color
/// coding). With glass windows a glass one (the window shows through, white-tinted).
struct RetroFaderCap: View {
    let accent: Color
    let glass: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            if glass {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.white.opacity(0.35))
            } else {
                shape.fill(Color(white: 0.93))
            }
            // The two hollows: light at the cap's ends, darker towards the middle (where the
            // finger rests), lit again right at the line.
            VStack(spacing: 0) {
                LinearGradient(colors: [.white.opacity(glass ? 0.75 : 0.9), Color(white: 0.55).opacity(glass ? 0.35 : 0.55)],
                               startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [Color(white: 0.5).opacity(glass ? 0.35 : 0.55), .white.opacity(glass ? 0.6 : 0.85)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipShape(shape)
            // Ribs across each hollow.
            VStack(spacing: 0) {
                ribs
                Spacer(minLength: 6)
                ribs
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 3)
            // The line: where the value is read.
            Rectangle()
                .fill(accent)
                .frame(height: 2.5)
                .shadow(color: accent.opacity(0.6), radius: glass ? 2 : 0.5)
        }
        // Rounded sides, like a cap seen from the front.
        .overlay(
            LinearGradient(colors: [.black.opacity(0.18), .clear, .clear, .black.opacity(0.22)],
                           startPoint: .leading, endPoint: .trailing)
                .clipShape(shape),
        )
        .overlay(shape.strokeBorder(glass ? Color.white.opacity(0.7) : Color.black.opacity(0.35), lineWidth: 0.8))
        .overlay(alignment: .top) {
            Capsule().fill(Color.white.opacity(0.9)).frame(height: 1).padding(.horizontal, 3).padding(.top, 1)
        }
        .shadow(color: .black.opacity(glass ? 0.25 : 0.4), radius: 2, y: 2)
    }

    private var ribs: some View {
        VStack(spacing: 3) {
            ForEach(0 ..< 3, id: \.self) { _ in
                Rectangle()
                    .fill(Color.black.opacity(glass ? 0.12 : 0.15))
                    .frame(height: 0.8)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(Color.white.opacity(0.6)).frame(height: 0.5).offset(y: 0.8)
                    }
            }
        }
    }
}
