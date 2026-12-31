import AppKit
import Combine
import MasterChainCore
import MasterChainFoundation
import MasterChainModel
import SwiftUI

/// Presets of the 10-band EQ, like the JSFX plugins' menu (same RPL format): the built-in
/// curves as factory presets, your own, save and delete.
struct EQPresetsMenu: View {
    @Environment(RouterModel.self) private var model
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
            Button("Import preset library…") { model.importPresetLibrary(forPlugin: JSFXPresets.eqPluginPath) }
            Button("Export preset library…") { model.exportPresetLibrary(forPlugin: JSFXPresets.eqPluginPath) }
                .disabled(presets.user.isEmpty)
            Button("Show presets folder") { model.revealPresetsFolder() }
        } label: {
            if compact {
                Image(systemName: "list.bullet.rectangle")
            } else {
                Text("Presets")
            }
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
    @Environment(RouterModel.self) private var model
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
            ForEach(0 ..< GraphicEQ.bandCount, id: \.self) { band in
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
                        },
                    ), range: GraphicEQ.gainRange, tickMarks: 9,
                    name: String(localized: "Gain \(frequencyText(GraphicEQ.frequencies[band]))"))
                        .frame(width: compact ? 22 : 28, height: compact ? 90 : 160)
                    Text(frequencyText(GraphicEQ.frequencies[band]))
                        .font((compact ? Font.caption2 : Font.caption).monospacedDigit())
                    Knob(value: Binding(
                        get: { profile.qs[band] },
                        set: { q in
                            let rounded = (q * 100).rounded() / 100
                            model.updateEQProfile(profile.id) { $0.qs[band] = GraphicEQ.clampQ(rounded) }
                        },
                    ), range: GraphicEQ.qRange, defaultValue: GraphicEQ.q, logarithmic: true,
                    name: Text("Q \(frequencyText(GraphicEQ.frequencies[band]))"))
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
                set: { value in model.updateEQProfile(profile.id) { $0.preamp = (value * 2).rounded() / 2 } },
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
    @Environment(RouterModel.self) private var model
    let profileID: UUID
    /// The curve (its interface), the band controls, or both.
    var mode: RackInterfaceMode = .both
    /// Height of the EQ curve in the effects window.
    @AppStorage(Keys.effectsWindowCurveHeight) private var curveHeight: Double = 110

    var body: some View {
        if let profile = model.eqProfile(profileID) {
            VStack(alignment: .leading, spacing: 14) {
                if mode.showsInterface {
                    VStack(spacing: 2) {
                        EQCurveView(profile: profile)
                            .frame(height: curveHeight)
                        HeightResizeBar(height: $curveHeight, range: 60 ... 600, defaultHeight: 110)
                    }
                }
                if mode == .controls {
                    EQBandControls(profileID: profile.id)
                } else if mode == .both {
                    CollapsibleControls { EQBandControls(profileID: profile.id) }
                }
            }
        }
    }
}

/// Frequency response of a profile, 20 Hz – 20 kHz on a log scale, ±12 dB.
struct EQCurveView: View {
    let profile: EQProfile
    private let sampleRate = 48000.0
    /// On glass windows the curve keeps a solid backing, so it stays readable on any background.
    @AppStorage(Keys.glassWindows) private var glass = false

    var body: some View {
        Canvas { context, size in
            let range = GraphicEQ.gainRange.upperBound
            func y(_ db: Double) -> CGFloat {
                size.height * (0.5 - db / (2 * range))
            }
            func x(_ f: Double) -> CGFloat {
                size.width * log10(f / 20) / log10(20000 / 20)
            }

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
            let steps = 200
            let frequencies = (0 ... steps).map { 20 * pow(1000, Double($0) / Double(steps)) }
            let response = GraphicEQ.curve(profile, at: frequencies, sampleRate: sampleRate)
            var curve = Path()
            for (i, f) in frequencies.enumerated() {
                let db = response[i]
                let point = CGPoint(x: x(f), y: y(min(max(db, -range), range)))
                if i == 0 {
                    curve.move(to: point)
                } else {
                    curve.addLine(to: point)
                }
            }
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        .background {
            if glass {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
