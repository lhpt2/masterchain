import AppKit
import MultiStereoCore
import SwiftUI

/// Opens the effects editor in a regular window (the menu bar popover is too small for it).
@MainActor
final class EffectsWindowController {
    private unowned let model: RouterModel
    private var window: NSWindow?
    private let selection = EffectsSelection()

    init(model: RouterModel) {
        self.model = model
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
            window.setFrameAutosaveName("MultiStereoEffects")
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Which pair and which slot the editor shows.
@MainActor
final class EffectsSelection: ObservableObject {
    @Published var pair = 0
    @Published var slotID: UUID?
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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) { detail }
                            .padding(.leading, 16)
                            .padding(.trailing, 4)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 860, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .topLeading)
        
        .onAppear(perform: fixSelection)
        .onChange(of: selection.pair) { fixSelection() }
        .onChange(of: model.pairEffects) { fixSelection() }
    }

    private func fixSelection() {
        if selection.pair >= model.pairCount { selection.pair = 0 }
        if selectedSlot == nil { selection.slotID = chain.first?.id }
    }

    // MARK: Pair and chain

    private var pairPicker: some View {
        HStack {
            Picker("Output pair", selection: $selection.pair) {
                ForEach(0..<model.pairCount, id: \.self) { pair in
                    Text(model.pairLabel(pair)).tag(pair)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Bypass chain", isOn: Binding(
                get: { model.isChainBypassed(selection.pair) },
                set: { model.setChainBypassed($0, for: selection.pair) }
            ))
            .toggleStyle(.checkbox)
            .fixedSize()
            AutoGainToggle(pair: selection.pair)
        }
    }

    /// The chain, top to bottom, with buttons to add, remove and reorder effects.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chain").font(.subheadline).foregroundStyle(.secondary)

            ScrollView {
                VStack(spacing: 3) {
                    if chain.isEmpty {
                        Text("No effects on this pair.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    ForEach(Array(chain.enumerated()), id: \.element.id) { index, slot in
                        slotRow(slot, index: index)
                    }
                }
                .padding(.trailing, 4)
            }

            Text("Signal flow: routing → effects (top to bottom) → volume")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 8) {
                Menu {
                    Button("10-band EQ") {
                        if let id = model.addEQ(to: selection.pair) { selection.slotID = id }
                    }
                } label: {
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

            Toggle("Gain staging", isOn: $model.showGainStaging)
                .toggleStyle(.checkbox)
                .help("Show input/output gain and level meters for each effect")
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
        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(
                get: { !slot.bypassed },
                set: { on in model.updateSlot(slot.id, in: pair) { $0.bypassed = !on } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help("Bypass")

            Image(systemName: "slider.vertical.3")
                .foregroundStyle(.secondary)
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
            Divider()
            Button("Remove from chain") { model.removeSlot(slot.id, from: pair) }
        }
    }

    /// Chooses which EQ profile the slot uses (profiles can be shared between slots and pairs).
    private func profileMenu(slot: EffectSlot, pair: Int, current: UUID) -> some View {
        Menu(model.eqProfile(current)?.name ?? "?") {
            ForEach(model.eqProfiles) { profile in
                Button(profile.name) {
                    model.updateSlot(slot.id, in: pair) { $0.kind = .eq(profileID: profile.id) }
                }
            }
            Divider()
            Button("New profile") {
                let id = model.addEQProfile()
                model.updateSlot(slot.id, in: pair) { $0.kind = .eq(profileID: id) }
            }
        }
        .fixedSize()
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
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
                    Text("Uses profile")
                        .foregroundStyle(.secondary)
                    profileMenu(slot: slot, pair: selection.pair, current: profileID)
                }
                if model.eqProfile(profileID) != nil {
                    EQProfileEditor(profileID: profileID)
                }
            }
        } else {
            Text("Select an effect to edit it.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }
}

/// Editor for one EQ profile: name, curve, band sliders, preamp.
struct EQProfileEditor: View {
    @EnvironmentObject private var model: RouterModel
    let profileID: UUID

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: 14) {
                header(profile)
                EQCurveView(profile: profile)
                    .frame(height: 110)
                bandSliders(profile)
                preamp(profile)
                Text(usage(profile))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func header(_ profile: EQProfile) -> some View {
        HStack(spacing: 8) {
            Text("Profile")
            TextField("Name", text: Binding(
                get: { profile.name },
                set: { name in model.updateEQProfile(profile.id) { $0.name = name } }
            ))
            .textFieldStyle(.roundedBorder)
            .frame(width: 160)

            Spacer()

            Menu("Curves") {
                ForEach(EQCurve.allCases, id: \.self) { curve in
                    Button(curveName(curve)) {
                        model.updateEQProfile(profile.id) { $0.gains = curve.gains }
                    }
                }
                Divider()
                Button("Reset all Q values") {
                    model.updateEQProfile(profile.id) { $0.qs = GraphicEQ.defaultQs }
                }
            }
            .fixedSize()

            Button(role: .destructive) {
                model.deleteEQProfile(profile.id)
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete profile (also removes it from all chains)")
        }
    }

    // MARK: Bands

    private func bandSliders(_ profile: EQProfile) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<GraphicEQ.bandCount, id: \.self) { band in
                VStack(spacing: 6) {
                    Text(dbText(profile.gains[band]))
                        .font(.caption.monospacedDigit())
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
                    .frame(width: 28, height: 160)
                    Text(frequencyText(GraphicEQ.frequencies[band]))
                        .font(.caption.monospacedDigit())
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
            Text("Preamp")
            Slider(value: Binding(
                get: { profile.preamp },
                set: { value in model.updateEQProfile(profile.id) { $0.preamp = (value * 2).rounded() / 2 } }
            ), in: GraphicEQ.gainRange)
            Text(dbText(profile.preamp))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
            Button("Reset") {
                model.updateEQProfile(profile.id) {
                    $0.gains = EQCurve.flat.gains
                    $0.qs = GraphicEQ.defaultQs
                    $0.preamp = 0
                }
            }
        }
    }

    // MARK: Text

    private func usage(_ profile: EQProfile) -> String {
        let pairs = model.pairsUsing(profile.id)
        return pairs.isEmpty
            ? String(localized: "Not used by any output pair.")
            : String(localized: "Used by: \(pairs)")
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

    private func curveName(_ curve: EQCurve) -> LocalizedStringKey {
        switch curve {
        case .flat: "Flat"
        case .bassBoost: "Bass boost"
        case .trebleBoost: "Treble boost"
        case .loudness: "Loudness"
        case .vocal: "Vocal"
        case .bassCut: "Bass cut"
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
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
