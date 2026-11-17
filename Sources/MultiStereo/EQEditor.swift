import AppKit
import MultiStereoCore
import SwiftUI

/// Opens the EQ editor in a regular window (the menu bar popover is too small for it).
@MainActor
final class EQWindowController {
    private unowned let model: RouterModel
    private var window: NSWindow?
    private let selection = EQSelection()

    init(model: RouterModel) {
        self.model = model
    }

    func show(selecting id: UUID?) {
        if let id { selection.profileID = id }
        if window == nil {
            let view = EQEditorView(selection: selection).environmentObject(model)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = String(localized: "Equalizer")
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Which profile the editor shows.
@MainActor
final class EQSelection: ObservableObject {
    @Published var profileID: UUID?
}

struct EQEditorView: View {
    @EnvironmentObject private var model: RouterModel
    @ObservedObject var selection: EQSelection

    private var profile: EQProfile? { model.eqProfile(selection.profileID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let profile {
                EQCurveView(profile: profile)
                    .frame(height: 110)
                bandSliders(profile)
                preamp(profile)
                Text(usage(profile))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    Text("No EQ profile yet.")
                    Button("New profile") { selection.profileID = model.addEQProfile() }
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear(perform: fixSelection)
        .onChange(of: model.eqProfiles) { _ in fixSelection() }
    }

    private func fixSelection() {
        if profile == nil { selection.profileID = model.eqProfiles.first?.id }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Picker("Profile", selection: $selection.profileID) {
                ForEach(model.eqProfiles) { p in
                    Text(p.name).tag(Optional(p.id))
                }
            }
            .frame(maxWidth: 220)
            .disabled(model.eqProfiles.isEmpty)

            if let profile {
                TextField("Name", text: Binding(
                    get: { profile.name },
                    set: { name in model.updateEQProfile(profile.id) { $0.name = name } }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
            }

            Spacer()

            Button {
                selection.profileID = model.addEQProfile()
            } label: {
                Image(systemName: "plus")
            }
            .help("New profile")

            if let profile {
                Menu("Curves") {
                    ForEach(EQCurve.allCases, id: \.self) { curve in
                        Button(curveName(curve)) {
                            model.updateEQProfile(profile.id) { $0.gains = curve.gains }
                        }
                    }
                }
                .fixedSize()

                Button(role: .destructive) {
                    model.deleteEQProfile(profile.id)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Delete profile")
            }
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
                    ), range: GraphicEQ.gainRange)
                    .frame(height: 160)
                    Text(frequencyText(GraphicEQ.frequencies[band]))
                        .font(.caption.monospacedDigit())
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
                    $0.preamp = 0
                }
            }
        }
    }

    // MARK: Text

    private func usage(_ profile: EQProfile) -> String {
        let pairs = model.pairsUsing(profile.id)
        return pairs.isEmpty
            ? String(localized: "Not used by any output pair. Assign it in the menu under Equalizer.")
            : String(localized: "Used by: \(pairs)")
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

/// Vertical slider built from a rotated horizontal one.
struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geo in
            Slider(value: $value, in: range)
                .frame(width: geo.size.height)
                .rotationEffect(.degrees(-90))
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(width: 28)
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
            let sections = GraphicEQ.sections(gains: profile.gains, sampleRate: sampleRate)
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
