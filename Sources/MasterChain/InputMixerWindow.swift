import AppKit
import MasterChainCore
import SwiftUI

/// Whether MasterChain shows its icon in the Dock: while one of its main windows (effects,
/// mixer) is open. Each window says when it opens and closes.
@MainActor
enum DockIcon {
    private static var windows = Set<String>()

    static func set(_ shown: Bool, for window: String) {
        if shown { windows.insert(window) } else { windows.remove(window) }
        NSApp.setActivationPolicy(windows.isEmpty ? .accessory : .regular)
    }
}

/// The input mixer: mixes of running applications and the interface's inputs, each with its
/// own levels, effect chain and volume, played on output pairs or as a routing source.
@MainActor
final class InputMixerWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(model: RouterModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: InputMixerView().environmentObject(model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = String(localized: "Input Mixer")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 760, height: 560))
            window.setFrameAutosaveName("MasterChainInputMixer")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        DockIcon.set(true, for: "mixer")
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func hide() {
        window?.orderOut(nil)
        DockIcon.set(false, for: "mixer")
    }

    func windowWillClose(_ notification: Notification) {
        DockIcon.set(false, for: "mixer")
    }
}

struct InputMixerView: View {
    @EnvironmentObject private var model: RouterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Input mixes").font(.title3.weight(.semibold))
                Spacer()
                Button {
                    model.addMix()
                } label: {
                    Label("New mix", systemImage: "plus")
                }
                .disabled(model.inputMixes.count >= InputMix.maxMixes)
            }
            Text("Applications in a mix play only through it (taken out of the Mac's mix). A mix plays on the output pairs you choose, or as a source in the outputs' routing (the input menu next to each output).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !model.isRunning {
                Label("MasterChain is stopped: the mixes play once it runs.", systemImage: "pause.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if model.inputMixes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "slider.vertical.3").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No input mixes yet.").foregroundStyle(.secondary)
                    Button("Create a mix") { model.addMix() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(Array(model.inputMixes.enumerated()), id: \.element.id) { index, mix in
                            InputMixCard(index: index, mix: mix)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One mix: name, effect chain, outputs, volume and meters, and its sources.
private struct InputMixCard: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int
    let mix: InputMix

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if mix.sources.isEmpty {
                Text("No sources yet: add running applications or inputs of the interface.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(mix.sources) { source in
                        MixSourceRow(mixID: mix.id, source: source)
                    }
                }
            }
            HStack {
                AddSourceMenu(mix: mix)
                Spacer()
                Text("Routing source: \(model.pairLabel(model.mixChain(index))) L / R")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2)))
    }

    private var header: some View {
        HStack(spacing: 10) {
            TextField("Name", text: Binding(get: { mix.name }, set: { name in model.updateMix(mix.id) { $0.name = name } }))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)

            // The mix's effect chain, in the effects window.
            HStack(spacing: 4) {
                ChainBypassToggle(pair: model.mixChain(index))
                Button {
                    model.showEffectsEditor(pair: model.mixChain(index))
                } label: {
                    Label(mix.effects.isEmpty ? String(localized: "Effects…")
                                              : String(localized: "Effects (\(mix.effects.count))…"),
                          systemImage: "slider.horizontal.3")
                }
                .help("The mix's effect chain, in the effects window")
            }

            OutputPairsMenu(mix: mix)

            Spacer()

            Button {
                model.updateMix(mix.id) { $0.muted.toggle() }
            } label: {
                Image(systemName: mix.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(mix.muted ? Color.red : Color.primary)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help(mix.muted ? Text("Muted – click to play the mix") : Text("Mute the mix"))

            Slider(value: Binding(get: { mix.volumeDB }, set: { db in model.updateMix(mix.id) { $0.volumeDB = (db * 2).rounded() / 2 } }),
                   in: InputMix.volumeRange)
                .frame(width: 140)
                .help("Volume of the mix, after its effects")
            Text(String(format: "%+.1f dB", mix.volumeDB))
                .font(.caption.monospacedDigit())
                .frame(width: 58, alignment: .trailing)
                .onTapGesture(count: 2) { model.updateMix(mix.id) { $0.volumeDB = 0 } }

            MixMeters(index: index)

            Button(role: .destructive) {
                model.removeMix(mix.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete the mix")
        }
    }
}

/// The output pairs a mix plays on (it can also play as a routing source only).
private struct OutputPairsMenu: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        Menu {
            ForEach(0..<model.pairCount, id: \.self) { pair in
                let on = mix.outputPairs.contains(pair)
                Button {
                    model.updateMix(mix.id) { mix in
                        if on { mix.outputPairs.removeAll { $0 == pair } } else { mix.outputPairs = (mix.outputPairs + [pair]).sorted() }
                    }
                } label: {
                    let title = String(localized: "Outputs \(model.pairLabel(pair))")
                    if on { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Label(outputsTitle, systemImage: "hifispeaker.2")
        }
        .fixedSize()
        .help("Output pairs of the interface the mix is added to (after their effects, before their volume)")
    }

    private var outputsTitle: String {
        let pairs = mix.outputPairs.filter { $0 < model.pairCount }
        if pairs.isEmpty { return String(localized: "No outputs") }
        return pairs.map { model.pairLabel($0) }.joined(separator: ", ")
    }
}

/// The mix's level, left and right.
private struct MixMeters: View {
    @EnvironmentObject private var model: RouterModel
    let index: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: GraphicsLoad.meterInterval)) { _ in
            let levels = model.mixMeters(index)
            HStack(spacing: 2) {
                VerticalLevelMeter(level: levels.left, width: 5)
                VerticalLevelMeter(level: levels.right, width: 5)
            }
            .frame(height: 26)
        }
    }
}

/// A source: what it is, level, pan, mute, remove.
private struct MixSourceRow: View {
    @EnvironmentObject private var model: RouterModel
    let mixID: UUID
    let source: MixSource

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 20, height: 20)
            Text(title)
                .lineLimit(1)
                .frame(width: 180, alignment: .leading)
                .help(subtitle)

            Button {
                model.updateSource(source.id, in: mixID) { $0.muted.toggle() }
            } label: {
                Image(systemName: source.muted ? "speaker.slash.fill" : "speaker.wave.2")
                    .foregroundStyle(source.muted ? Color.red : Color.secondary)
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help(source.muted ? Text("Muted – click to hear it in the mix") : Text("Mute in this mix"))

            Slider(value: Binding(get: { source.gainDB },
                                  set: { db in model.updateSource(source.id, in: mixID) { $0.gainDB = (db * 2).rounded() / 2 } }),
                   in: MixSource.gainRange)
                .frame(minWidth: 120)
                .help("Level in the mix")
            Text(String(format: "%+.1f dB", source.gainDB))
                .font(.caption.monospacedDigit())
                .frame(width: 58, alignment: .trailing)
                .onTapGesture(count: 2) { model.updateSource(source.id, in: mixID) { $0.gainDB = 0 } }

            Text("Pan").font(.caption).foregroundStyle(.secondary)
            Slider(value: Binding(get: { source.pan },
                                  set: { pan in model.updateSource(source.id, in: mixID) { $0.pan = abs(pan) < 0.04 ? 0 : pan } }),
                   in: -1...1)
                .frame(width: 90)
                .help(isStereo ? Text("Balance (double-click the value for the middle)") : Text("Pan (double-click the value for the middle)"))
            Text(panText)
                .font(.caption.monospacedDigit())
                .frame(width: 34, alignment: .trailing)
                .onTapGesture(count: 2) { model.updateSource(source.id, in: mixID) { $0.pan = 0 } }

            Button {
                model.removeSource(source.id, from: mixID)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove from the mix")
        }
    }

    private var isStereo: Bool {
        if case .input = source.kind { return false }
        return true
    }

    private var panText: String {
        let percent = Int((source.pan * 100).rounded())
        if percent == 0 { return "C" }
        return percent < 0 ? "L\(-percent)" : "R\(percent)"
    }

    private var title: String {
        switch source.kind {
        case .app(_, let name): return name
        case .input(let channel): return inputName(channel)
        case .inputPair(let first): return "\(inputName(first)) + \(inputName(first + 1))"
        }
    }

    private var subtitle: String {
        switch source.kind {
        case .app(let bundleID, _):
            return model.isAppRunning(bundleID) ? bundleID : String(localized: "\(bundleID) – not running")
        case .input: return String(localized: "Input of the interface (mono)")
        case .inputPair: return String(localized: "Inputs of the interface (stereo)")
        }
    }

    private func inputName(_ channel: Int) -> String {
        let names = model.inputNames
        return channel < names.count ? names[channel] : String(localized: "Input \(channel + 1)")
    }

    @ViewBuilder
    private var icon: some View {
        switch source.kind {
        case .app(let bundleID, _):
            if let image = model.appIcon(bundleID) {
                Image(nsImage: image).resizable().opacity(model.isAppRunning(bundleID) ? 1 : 0.4)
            } else {
                Image(systemName: "app.dashed")
            }
        case .input:
            Image(systemName: "mic")
        case .inputPair:
            Image(systemName: "mic.and.signal.meter")
        }
    }
}

/// Adds running applications or the interface's inputs to a mix.
private struct AddSourceMenu: View {
    @EnvironmentObject private var model: RouterModel
    let mix: InputMix

    var body: some View {
        Menu {
            Section("Running applications") {
                let apps = model.runningApps()
                if apps.isEmpty { Text("None") }
                ForEach(apps, id: \.bundleID) { app in
                    let kind = MixSource.Kind.app(bundleID: app.bundleID, name: app.name)
                    Button(app.name) { model.addSource(kind, to: mix.id) }
                        .disabled(mix.sources.contains { $0.kind == kind })
                }
            }
            let names = model.inputNames
            if !names.isEmpty {
                Section("Inputs of the interface (mono)") {
                    ForEach(Array(names.enumerated()), id: \.offset) { channel, name in
                        let kind = MixSource.Kind.input(channel: channel)
                        Button(name) { model.addSource(kind, to: mix.id) }
                            .disabled(mix.sources.contains { $0.kind == kind })
                    }
                }
            }
            if names.count >= 2 {
                Section("Input pairs (stereo)") {
                    ForEach(Array(stride(from: 0, to: names.count - 1, by: 2)), id: \.self) { first in
                        let kind = MixSource.Kind.inputPair(firstChannel: first)
                        Button("\(names[first]) + \(names[first + 1])") { model.addSource(kind, to: mix.id) }
                            .disabled(mix.sources.contains { $0.kind == kind })
                    }
                }
            }
        } label: {
            Label("Add source", systemImage: "plus.circle")
        }
        .fixedSize()
        .disabled(mix.sources.count >= InputMix.maxSources)
    }
}
