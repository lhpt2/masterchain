import AppKit
import CoreMIDI
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import MasterChainRust
import SwiftUI

/// Remote control: OSC with REAPER's addresses and MIDI controls learned onto them – one command
/// set from the Rust foundation (`masterchain_core::control`), the same as on Linux. Tracks are
/// numbered as the mixer lists them (each mix, then its sources); the
/// master is outputs 1/2. Feedback (names, faders, mutes, bypass, output meters) goes back to the
/// OSC device and to learned MIDI controls (motor faders, LEDs) ten times a second.
///
/// OSC: a pattern config in REAPER's format (`.ReaperOSC`; Settings → Remote control), so layouts
/// made for REAPER (TouchOSC, Open Stage Control …) work as they are.
@MainActor
package final class RemoteControl {
    private weak var model: RouterModel?
    private var control: OpaquePointer?
    private var timer: Timer?
    /// The tracks as OSC/MIDI number them (1-based on the wire).
    private var tracks: [(mix: UUID, source: UUID?)] = []
    /// The mixes `tracks` were taken from (taken anew only when they change).
    private var tracksOf: [InputMix]?
    /// The MIDI output (found by its name when MIDI starts, or once it is there).
    private var midiDestination = MIDIEndpointRef()
    /// The last preset chosen per effect by stepping (next/previous).
    private var presetSteps: [UUID: Int] = [:]
    private var sendAll = true

    // MIDI
    private var midiClient = MIDIClientRef()
    private var midiIn = MIDIPortRef()
    private var midiOut = MIDIPortRef()

    /// The OSC address the next MIDI control is learned onto, while learning.
    package private(set) var learning: String?
    /// Whether OSC listens (false: the port couldn't be opened).
    package private(set) var oscRunning = false

    package static var bindingsURL: URL {
        AppFolders.base.appendingPathComponent("MIDI controls.cson")
    }

    package init(model: RouterModel) {
        self.model = model
        configure()
    }

    // MARK: Setup

    /// (Re)starts OSC and MIDI as the settings say.
    package func configure() {
        stop()
        let defaults = Stored.defaults
        let oscOn = defaults.bool(forKey: Keys.oscEnabled)
        let midiOn = defaults.bool(forKey: Keys.midiEnabled)
        guard oscOn || midiOn else { return }
        let path = defaults.string(forKey: Keys.oscPatternFile) ?? ""
        let config = path.isEmpty ? nil : try? String(contentsOfFile: path, encoding: .utf8)
        control = config.map { mc_control_new($0) } ?? mc_control_new(nil)
        if let text = try? String(contentsOf: Self.bindingsURL, encoding: .utf8) {
            mc_control_set_bindings(control, text)
        }
        if oscOn {
            let port = UInt16(clamping: defaults.object(forKey: Keys.oscPort) as? Int ?? 8000)
            let sendPort = UInt16(clamping: defaults.object(forKey: Keys.oscSendPort) as? Int ?? 9000)
            let host = defaults.string(forKey: Keys.oscHost) ?? ""
            let context = Unmanaged.passUnretained(self).toOpaque()
            oscRunning = mc_control_osc_start(control, port, host, sendPort, { context, command in
                guard let context, let command else { return }
                let text = String(cString: command)
                let address = UInt(bitPattern: context)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
                        Unmanaged<RemoteControl>.fromOpaque(pointer).takeUnretainedValue().run(text)
                    }
                }
            }, context)
            if !oscRunning {
                model?.audioState.errorMessage = String(localized: "OSC couldn't listen on port \(Int(port)) – another program may use it.")
            }
        }
        if midiOn {
            startMIDI()
        }
        sendAll = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendFeedback() }
        }
    }

    package func stop() {
        timer?.invalidate()
        timer = nil
        stopMIDI()
        if let control {
            mc_control_free(control)
        }
        control = nil
        oscRunning = false
        learning = nil
    }

    // MARK: Commands

    /// What the Rust foundation sends (`masterchain_core::control::Command`).
    private struct Command: Decodable {
        package enum Target: Decodable {
            case track(Int), master, output(Int), volumeKeys
            /// A mix (1-based in the mixer's order), a source (1-based in its mix), or either by name.
            case mix(Int), source(mix: Int, source: Int), mixNamed(String), sourceNamed(mix: String, source: String)

            private enum Keys: String, CodingKey { case track, output, mix, source, mixNamed, sourceNamed }
            private struct Numbered: Decodable { var mix: Int; var source: Int }
            private struct Named: Decodable { var mix: String; var source: String }

            package init(from decoder: Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    switch text {
                    case "master": self = .master; return
                    case "volumeKeys": self = .volumeKeys; return
                    default: break
                    }
                }
                let c = try decoder.container(keyedBy: Keys.self)
                if let n = try c.decodeIfPresent(Int.self, forKey: .track) {
                    self = .track(n); return
                }
                if let n = try c.decodeIfPresent(Int.self, forKey: .mix) {
                    self = .mix(n); return
                }
                if let s = try c.decodeIfPresent(Numbered.self, forKey: .source) {
                    self = .source(mix: s.mix, source: s.source); return
                }
                if let name = try c.decodeIfPresent(String.self, forKey: .mixNamed) {
                    self = .mixNamed(name); return
                }
                if let s = try c.decodeIfPresent(Named.self, forKey: .sourceNamed) {
                    self = .sourceNamed(mix: s.mix, source: s.source); return
                }
                self = try .output(c.decode(Int.self, forKey: .output))
            }
        }

        package var command: String
        package var target: Target?
        package var position: Double?
        package var db: Double?
        package var pan: Double?
        package var on: Bool?
        package var name: String?
        package var fx: Int?
        package var bypassed: Bool?
        package var wet: Double?
        package var param: Int?
        package var step: Int?
        package var open: Bool?
        package var output: Int?
        package var group: Int?
    }

    /// A strip a command is about.
    private enum Strip {
        case mix(UUID)
        case source(UUID, mix: UUID)
        case output(Int)
    }

    private func strip(_ target: Command.Target) -> Strip? {
        switch target {
        case .master: return .output(0)
        case .volumeKeys: return nil
        case let .output(n): return n >= 1 && n <= (model?.pairCount ?? 0) ? .output(n - 1) : nil
        case let .track(n):
            refreshTracks()
            guard n >= 1, n <= tracks.count else { return nil }
            let t = tracks[n - 1]
            return t.source.map { .source($0, mix: t.mix) } ?? .mix(t.mix)
        case let .mix(n):
            return mix(number: n).map { .mix($0.id) }
        case let .source(m, s):
            guard let mix = mix(number: m), s >= 1, s <= mix.sources.count else { return nil }
            return .source(mix.sources[s - 1].id, mix: mix.id)
        case let .mixNamed(name):
            return mix(named: name).map { .mix($0.id) }
        case let .sourceNamed(m, name):
            guard let model, let mix = mix(named: m),
                  let source = mix.sources.first(where: { Self.sameName(model.sourceName($0.kind), name) }) else { return nil }
            return .source(source.id, mix: mix.id)
        }
    }

    /// The mixes in the mixer's order (their numbers in OSC, from 1).
    private var orderedMixes: [InputMix] {
        guard let model else { return [] }
        return model.mixerOrder.compactMap { id in model.inputMixes.first { $0.id == id } }
    }

    private func mix(number n: Int) -> InputMix? {
        let mixes = orderedMixes
        return n >= 1 && n <= mixes.count ? mixes[n - 1] : nil
    }

    private func mix(named name: String) -> InputMix? {
        guard let model else { return nil }
        return orderedMixes.first { Self.sameName(model.displayName(ofMix: $0.id), name) }
    }

    /// A name as an OSC address part has it (spaces as `_`, slashes as `-`), any case.
    private static func sameName(_ name: String, _ address: String) -> Bool {
        func key(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_")
                .replacingOccurrences(of: "/", with: "-").lowercased()
        }
        return key(name) == key(address)
    }

    private func refreshTracks() {
        guard let model, model.inputMixes != tracksOf else { return }
        tracksOf = model.inputMixes
        let mixer = MasterChainScene.Mixer(mixes: model.inputMixes, chains: [])
        guard let json = try? JSONEncoder().encode(mixer),
              let result = rustString(mc_control_tracks(String(decoding: json, as: UTF8.self))) else { return }
        struct Ref: Decodable { var mix: UUID; var source: UUID? }
        let refs = (try? JSONDecoder().decode([Ref].self, from: Data(result.utf8))) ?? []
        tracks = refs.map { ($0.mix, $0.source) }
    }

    /// The chain index of a strip.
    private func chainIndex(_ strip: Strip) -> Int? {
        guard let model else { return nil }
        switch strip {
        case let .mix(id): return model.mixChain(of: id)
        case let .source(id, mix):
            guard let source = model.inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == id }) else { return nil }
            return model.sourceChain(of: source)
        case let .output(pair): return pair
        }
    }

    /// The volume overlay for a level set from a controller (Settings → Remote control).
    private func showOverlay(level: Double, muted: Bool, label: String, strip: UUID? = nil, color: Color? = nil,
                             toggleMute: (() -> Void)? = nil) {
        guard UserDefaults.standard.object(forKey: Keys.remoteVolumeOverlay) as? Bool ?? true else { return }
        model?.hud.show(level: min(max(level, 0), 1), muted: muted, label: label,
                        linked: strip.flatMap { model?.linkedOverlayNames(of: [$0]) },
                        color: color ?? strip.flatMap { model?.overlayColor(of: $0) }, toggleMute: toggleMute)
    }

    /// Runs a command (JSON from the Rust foundation).
    package func run(_ json: String) {
        guard let model, let command = try? JSONDecoder().decode(Command.self, from: Data(json.utf8)) else { return }
        if case .volumeKeys? = command.target {
            // everything the volume keys change
            switch command.command {
            case "volume":
                guard let position = command.position else { return }
                model.setVolumeKeysLevel(position)
            case "mute":
                model.setVolumeKeysMuted(command.on)
            case "overlay": break
            default: return
            }
            if let keys = model.volumeKeysState() {
                showOverlay(level: keys.level, muted: keys.muted, label: keys.label,
                            color: model.audioState.colorCodePairs ? model.volumeKeysColor() : nil,
                            toggleMute: { [weak model] in model?.setVolumeKeysMuted(nil) })
            }
            return
        }
        let target = command.target.flatMap(strip)
        switch command.command {
        // "overlay": the same overlay, the fader not moved (a controller chose it).
        case "volume", "overlay":
            guard let target else { return }
            switch target {
            case let .mix(id):
                let db = command.db ?? command.position.map { FaderCurve.decibels(at: $0, range: InputMix.volumeRange) }
                if let db {
                    model.updateMix(id) { $0.volumeDB = min(max(db, InputMix.volumeRange.lowerBound), InputMix.volumeRange.upperBound) }
                }
                do {
                    if let mix = model.inputMixes.first(where: { $0.id == id }) {
                        showOverlay(level: MixVolumeStep.level(ofDB: mix.volumeDB), muted: mix.muted, label: model.displayName(ofMix: id), strip: id,
                                    toggleMute: { [weak model] in model?.updateMix(id) { $0.muted.toggle() } })
                    }
                }
            case let .source(id, mix):
                let db = command.db ?? command.position.map { FaderCurve.decibels(at: $0, range: MixSource.gainRange) }
                if let db {
                    model.updateSource(id, in: mix) { $0.gainDB = min(max(db, MixSource.gainRange.lowerBound), MixSource.gainRange.upperBound) }
                }
                do {
                    if let source = model.inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == id }) {
                        showOverlay(level: FaderCurve.position(source.gainDB, range: MixSource.gainRange), muted: source.muted,
                                    label: model.sourceName(source.kind), strip: id,
                                    toggleMute: { [weak model] in model?.updateSource(id, in: mix) { $0.muted.toggle() } })
                    }
                }
            case let .output(pair):
                // the slider's position; from dB: its gain is the position squared
                let level = command.position ?? command.db.map { sqrt(Decibels.gain($0)) }
                if let level {
                    model.updateVolume(for: pair) { $0.level = min(max(level, 0), 1) }
                }
                do {
                    if model.pairVolumes.indices.contains(pair) {
                        let volume = model.pairVolumes[pair]
                        showOverlay(level: volume.level, muted: volume.muted, label: model.numberedPairLabel(pair),
                                    strip: RouterModel.outputStripID(pair),
                                    toggleMute: { [weak model] in model?.updateVolume(for: pair) { $0.muted.toggle() } })
                    }
                }
            }
        case "pan":
            guard let target, let pan = command.pan else { return }
            switch target {
            case let .mix(id): model.updateMix(id) { $0.pan = pan }
            case let .source(id, mix): model.updateSource(id, in: mix) { $0.pan = pan }
            case .output: break
            }
        case "mute":
            guard let target else { return }
            switch target {
            case let .mix(id): model.updateMix(id) { $0.muted = command.on ?? !$0.muted }
            case let .source(id, mix): model.updateSource(id, in: mix) { $0.muted = command.on ?? !$0.muted }
            case let .output(pair): model.updateVolume(for: pair) { $0.muted = command.on ?? !$0.muted }
            }
        case "solo":
            guard let target else { return }
            switch target {
            case let .mix(id): model.updateMix(id) { $0.solo = command.on ?? !$0.solo }
            case let .source(id, mix): model.updateSource(id, in: mix) { $0.solo = command.on ?? !$0.solo }
            case .output: break
            }
        case "rename":
            if case let .mix(id) = target, let name = command.name, !name.isEmpty {
                model.updateMix(id) { $0.name = name }
            }
        case "fxBypass", "fxWet", "fxParam", "fxPreset", "fxPresetStep", "fxWindow":
            guard let target, let index = chainIndex(target), let fx = command.fx else { return }
            let chain = model.chain(for: index)
            guard fx >= 1, fx <= chain.count else { return }
            runEffect(command, slot: chain[fx - 1], chain: index)
        case "chainBypass":
            guard let output = command.output, output >= 1, output <= model.pairCount else { return }
            model.setChainBypassed(command.on ?? !model.isChainBypassed(output - 1), for: output - 1)
        case "loadChain":
            guard let output = command.output, output >= 1, output <= model.pairCount, let name = command.name,
                  let chain = model.savedChains().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            model.loadChain(chain.url, into: output - 1, append: false)
        case "scene":
            guard let name = command.name,
                  let scene = model.sceneLibrary.scene(named: name) else { return }
            model.loadScene(scene.url)
        case "refresh":
            // everything again with the next feedback
            sendAll = true
        case "safetyMute":
            model.safetyMute = command.on ?? !model.safetyMute
        case "muteGroup":
            let groups = model.mixerGroups.filter { $0.kind == .mute }
            guard let n = command.group, n >= 1, n <= groups.count else { return }
            model.updateGroup(groups[n - 1].id) { $0.muted = command.on ?? !$0.muted }
        default:
            break
        }
    }

    /// The presets of an effect in the order its menu shows them (factory, then yours).
    private func presets(of slot: EffectSlot) -> [JSFXPreset] {
        guard let model else { return [] }
        switch slot.kind {
        case .eq:
            let presets = model.eqPresets()
            return presets.factory + presets.user
        case .jsfx:
            #if JSFX
                let presets = model.jsfxPresets(slot.id)
                return presets.factory + presets.user
            #else
                return []
            #endif
        case .audioUnit, .clap:
            return []
        }
    }

    private func apply(_ preset: JSFXPreset, to slot: EffectSlot, chain: Int) {
        guard let model else { return }
        switch slot.kind {
        case let .eq(profileID): model.applyEQPreset(preset, to: profileID)
        case .jsfx:
            #if JSFX
                model.applyJSFXPreset(preset, slot: slot.id, in: chain)
            #endif
        case .audioUnit, .clap: break
        }
    }

    private func runEffect(_ command: Command, slot: EffectSlot, chain: Int) {
        guard let model else { return }
        switch command.command {
        case "fxBypass":
            model.updateSlot(slot.id, in: chain) { $0.bypassed = command.bypassed ?? !$0.bypassed }
        case "fxWet":
            if let wet = command.wet {
                model.setWet(wet, slot: slot.id, in: chain)
            }
        case "fxParam":
            guard let param = command.param, let position = command.position, param >= 1 else { return }
            setParameter(param, to: min(max(position, 0), 1), slot: slot, chain: chain)
        case "fxPreset":
            guard let name = command.name, let preset = presets(of: slot).first(where: { $0.name == name }) else { return }
            apply(preset, to: slot, chain: chain)
        case "fxPresetStep":
            let list = presets(of: slot)
            guard !list.isEmpty, let step = command.step else { return }
            let next = ((presetSteps[slot.id] ?? -step) + step + list.count) % list.count
            presetSteps[slot.id] = next
            apply(list[next], to: slot, chain: chain)
        case "fxWindow":
            if command.open ?? true {
                model.openEffect(slot.id, in: chain)
            }
        default:
            break
        }
    }

    /// An effect's parameter (1-based) set from a position 0…1: the EQ's (bands 1–10, Qs
    /// 11–20, preamp 21, as its JSFX in REAPER), a JSFX's sliders in their order, an Audio Unit's
    /// or CLAP effect's parameters.
    private func setParameter(_ param: Int, to position: Double, slot: EffectSlot, chain: Int) {
        guard let model else { return }
        switch slot.kind {
        case let .eq(profileID):
            let index = param - 1
            let range: ClosedRange<Double> = index < 10 ? GraphicEQ.gainRange : index < 20 ? 0.3 ... 8 : -24 ... 12
            guard index <= 20 else { return }
            let value = range.lowerBound + position * (range.upperBound - range.lowerBound)
            model.updateEQProfile(profileID) { EQPresetSliders.apply([index: value], to: &$0) }
        case .jsfx:
            guard let sliders = model.jsfxInfo(slot.id)?.sliders.sorted(by: { $0.index < $1.index }), param <= sliders.count else { return }
            let slider = sliders[param - 1]
            var value = slider.min + position * (slider.max - slider.min)
            if slider.step > 0 {
                value = (value / slider.step).rounded() * slider.step
            }
            model.setJSFXSlider(slider.index, to: value, slot: slot.id, in: chain)
        case .audioUnit:
            #if AUDIO_UNITS
                guard let node = model.effectState.effectNodes[slot.id] as? AUNode,
                      let parameters = node.unit.parameterTree?.allParameters, param <= parameters.count else { return }
                let p = parameters[param - 1]
                p.value = p.minValue + Float(position) * (p.maxValue - p.minValue)
            #endif
        case .clap:
            #if CLAP
                guard let node = model.clapNode(slot.id), param <= node.params.count else { return }
                let p = node.params[param - 1]
                var value = p.min + position * (p.max - p.min)
                if p.stepped {
                    value = value.rounded()
                }
                model.setCLAPParam(p.id, to: value, slot: slot.id)
            #endif
        }
    }

    // MARK: Feedback

    /// The state for feedback (`masterchain_core::control::State`).
    private struct State: Encodable {
        package struct Fx: Encodable { var name: String; var bypassed: Bool; var wet: Double }
        package struct Strip: Encodable {
            package var name: String
            package var position: Double
            package var db: Double
            package var pan: Double = 0
            package var muted: Bool
            package var solo: Bool = false
            package var vu: Double = 0
            package var vuLeft: Double = 0
            package var vuRight: Double = 0
            package var fx: [Fx] = []
            package var color = ""
        }

        package var tracks: [Strip]
        package var outputs: [Strip]
        package var chainBypassed: [Bool]
        package var safetyMuted: Bool
        package var muteGroups: [Bool]
        package var volumeKeys: Strip
        /// The mixes in the mixer's order with their sources (their own addresses).
        package struct MixStrips: Encodable { var strip: Strip; var sources: [Strip] }
        package var mixes: [MixStrips]
    }

    /// The meters as feedback sends them: peaks taken as the second reader of the engine's meters
    /// (the windows keep theirs), falling like the meters in the window (keys of their own).
    private func falling(_ peaks: (left: Float, right: Float), key: String) -> (left: Float, right: Float) {
        model?.falling(peaks, key: "remote-" + key) ?? peaks
    }

    /// A linear level on the meter's scale: -60 … +6 dB as 0 … 1.
    private static func meter(_ level: Float) -> Double {
        LevelMeter.meterPosition(level, floor: -60, ceiling: 6)
    }

    private func withMeters(_ strip: State.Strip, _ levels: (left: Float, right: Float)) -> State.Strip {
        var strip = strip
        strip.vuLeft = Self.meter(levels.left)
        strip.vuRight = Self.meter(levels.right)
        strip.vu = Self.meter(max(levels.left, levels.right))
        return strip
    }

    private func effects(_ index: Int?) -> [State.Fx] {
        guard let model, let index else { return [] }
        return model.chain(for: index).map { State.Fx(name: model.slotName($0), bypassed: $0.bypassed, wet: $0.wet) }
    }

    /// A mix's colour (its sources take it), as "#RRGGBB".
    private func color(ofMix id: UUID) -> String {
        guard let model, let index = model.mixChain(of: id) else { return "" }
        return PairColor.hex(NSColor(model.pairColorValue(index)))
    }

    /// A track's strip (a mix, or a source in it), with its meters (read: they reset).
    private func trackStrip(_ track: (mix: UUID, source: UUID?)) -> State.Strip? {
        guard let model, let mix = model.inputMixes.first(where: { $0.id == track.mix }) else { return nil }
        if let sourceID = track.source {
            guard let source = mix.sources.first(where: { $0.id == sourceID }) else { return nil }
            var strip = State.Strip(name: model.sourceName(source.kind),
                                    position: FaderCurve.position(source.gainDB, range: MixSource.gainRange), db: source.gainDB,
                                    pan: source.pan, muted: source.muted, solo: source.solo,
                                    fx: effects(model.sourceChain(of: source)))
            strip.color = color(ofMix: mix.id)
            // a source's level after its chain (shared by the mixes it is in)
            let peaks = model.sourceIndex(source.chainKey)
                .map { model.router.takeSourceMeters($0, reader: .remote) } ?? (0, 0)
            return withMeters(strip, falling(peaks, key: "source-" + source.chainKey))
        }
        var strip = State.Strip(name: model.displayName(ofMix: mix.id),
                                position: FaderCurve.position(mix.volumeDB, range: InputMix.volumeRange), db: mix.volumeDB,
                                pan: mix.pan, muted: mix.muted, solo: mix.solo, fx: effects(model.mixChain(of: mix.id)))
        strip.color = color(ofMix: mix.id)
        let peaks = model.inputMixes.firstIndex(where: { $0.id == mix.id })
            .map { model.router.takeMixMeters($0, reader: .remote) } ?? (0, 0)
        return withMeters(strip, falling(peaks, key: "mix-\(mix.id)"))
    }

    private func state() -> State? {
        guard let model else { return nil }
        refreshTracks()
        // Each strip once (reading the meters resets them): the tracks, then the mixes' own.
        var byID: [UUID: State.Strip] = [:]
        let strips: [State.Strip] = tracks.compactMap { track -> State.Strip? in
            let strip = trackStrip(track)
            if let strip { byID[track.source ?? track.mix] = strip }
            return strip
        }
        let mixes = orderedMixes.map { mix in
            State.MixStrips(strip: byID[mix.id] ?? State.Strip(name: model.displayName(ofMix: mix.id), position: 0, db: 0, muted: false),
                            sources: mix.sources.compactMap { byID[$0.id] })
        }
        let volumes = model.pairVolumes
        let channels = model.router.takeChannelMeters(reader: .remote)
        let outputs: [State.Strip] = (0 ..< model.pairCount).map { pair in
            let volume = pair < volumes.count ? volumes[pair] : PairVolume()
            let gain = volume.level * volume.level
            // Its numbers and name ("5/6 HDMI"), as the mixer shows it.
            var strip = State.Strip(name: model.numberedPairLabel(pair), position: volume.level,
                                    db: Decibels.of(gain, floor: -150), muted: volume.muted, fx: effects(pair))
            strip.color = PairColor.hex(NSColor(model.pairColorValue(pair)))
            let left = 2 * pair < channels.count ? channels[2 * pair] : 0
            let right = 2 * pair + 1 < channels.count ? channels[2 * pair + 1] : left
            return withMeters(strip, falling((left, right), key: "out-\(pair)"))
        }
        // Settings → Remote control → OSC → Feedback for tracks (0: all)
        let limit = UserDefaults.standard.integer(forKey: Keys.oscFeedbackTracks)
        return State(tracks: limit > 0 ? Array(strips.prefix(limit)) : strips, outputs: outputs, chainBypassed: (0 ..< model.pairCount).map { model.isChainBypassed($0) },
                     safetyMuted: model.safetyMute, muteGroups: model.mixerGroups.filter { $0.kind == .mute }.map(\.muted),
                     volumeKeys: model.volumeKeysState().map { State.Strip(name: $0.label, position: $0.level, db: 0, muted: $0.muted,
                                                                           color: model.volumeKeysColor().map { PairColor.hex(NSColor($0)) } ?? "") }
                        ?? State.Strip(name: "", position: 0, db: 0, muted: false),
                     mixes: mixes)
    }

    private func sendFeedback() {
        guard let control, let state = state(), let json = try? JSONEncoder().encode(state), let lines = rustString(mc_control_feedback(control, String(decoding: json, as: UTF8.self), sendAll)) else { return }
        sendAll = false
        for line in lines.split(separator: "\n") {
            let bytes = line.split(separator: " ").compactMap { UInt8($0, radix: 16) }
            sendMIDI(bytes)
        }
    }

    // MARK: MIDI

    /// The MIDI sources and destinations by name.
    package static func midiEndpoints(inputs: Bool) -> [String] {
        let count = inputs ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations()
        return (0 ..< count).compactMap { i in
            let endpoint = inputs ? MIDIGetSource(i) : MIDIGetDestination(i)
            var name: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let name else { return nil }
            return name.takeRetainedValue() as String
        }
    }

    private static func endpoint(named name: String, inputs: Bool) -> MIDIEndpointRef? {
        let count = inputs ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations()
        for i in 0 ..< count {
            let endpoint = inputs ? MIDIGetSource(i) : MIDIGetDestination(i)
            var value: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value) == noErr,
               let value, (value.takeRetainedValue() as String) == name
            {
                return endpoint
            }
        }
        return nil
    }

    private func startMIDI() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let address = UInt(bitPattern: context)
        guard MIDIClientCreateWithBlock("MasterChain" as CFString, &midiClient, nil) == noErr else { return }
        let status = MIDIInputPortCreateWithProtocol(midiClient, "MasterChain in" as CFString, ._1_0, &midiIn) { list, _ in
            // MIDI 1.0 channel voice messages in Universal MIDI Packets (type 2)
            var messages: [[UInt8]] = []
            for packet in list.unsafeSequence() {
                let count = Int(packet.pointee.wordCount)
                withUnsafeBytes(of: packet.pointee.words) { raw in
                    let words = raw.bindMemory(to: UInt32.self)
                    for i in 0 ..< min(count, words.count) where words[i] >> 28 == 0x2 {
                        let w = words[i]
                        messages.append([UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0x7F), UInt8(w & 0x7F)])
                    }
                }
            }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
                    let remote = Unmanaged<RemoteControl>.fromOpaque(pointer).takeUnretainedValue()
                    for message in messages {
                        remote.midiIn(message)
                    }
                }
            }
        }
        guard status == noErr else { return }
        MIDIOutputPortCreate(midiClient, "MasterChain out" as CFString, &midiOut)
        // the chosen input, or all of them
        let chosen = Stored.defaults.string(forKey: Keys.midiInput) ?? ""
        let chosenSource = chosen.isEmpty ? nil : Self.endpoint(named: chosen, inputs: true)
        for i in 0 ..< MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            if chosen.isEmpty || chosenSource == source {
                MIDIPortConnectSource(midiIn, source, nil)
            }
        }
        midiDestination = 0
    }

    private func stopMIDI() {
        if midiIn != 0 {
            MIDIPortDispose(midiIn)
        }
        if midiOut != 0 {
            MIDIPortDispose(midiOut)
        }
        if midiClient != 0 {
            MIDIClientDispose(midiClient)
        }
        midiIn = 0
        midiOut = 0
        midiClient = 0
        midiDestination = 0
    }

    private func midiIn(_ bytes: [UInt8]) {
        guard let control, let text = rustString(bytes.withUnsafeBufferPointer { mc_control_midi_in(control, $0.baseAddress, $0.count) }) else { return }
        if text.contains("\"learned\"") {
            learning = nil
            model?.viewState.midiLearning = nil
            saveBindings()
            model?.viewState.fileRevision += 1 // the settings list the controls
            sendAll = true
            return
        }
        run(text)
    }

    private func sendMIDI(_ bytes: [UInt8]) {
        guard midiOut != 0, bytes.count == 3 else { return }
        if midiDestination == 0, let name = Stored.defaults.string(forKey: Keys.midiOutput), !name.isEmpty {
            midiDestination = Self.endpoint(named: name, inputs: false) ?? 0
        }
        let destination = midiDestination
        guard destination != 0 else { return }
        // a MIDI 1.0 channel voice message as a Universal MIDI Packet (type 2, group 1)
        var word: UInt32 = 0x2000_0000 | UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])
        var list = MIDIEventList()
        let port = midiOut
        withUnsafeMutablePointer(to: &list) { pointer in
            let packet = MIDIEventListInit(pointer, ._1_0)
            _ = MIDIEventListAdd(pointer, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &word)
            MIDISendEventList(port, destination, pointer)
        }
    }

    /// The next MIDI control moved is learned onto `address` (nil: learning cancelled).
    package func learn(_ address: String?) {
        guard let control else { return }
        learning = address
        model?.viewState.midiLearning = address
        mc_control_learn(control, address)
    }

    /// The address of a strip's control as OSC and MIDI know it: `/track/<n>/<path>` (n as the
    /// tracks are numbered: each mix, then its sources). Nil if it isn't a track.
    package func trackAddress(mix: UUID, source: UUID?, _ path: String) -> String? {
        refreshTracks()
        guard let index = tracks.firstIndex(where: { $0.mix == mix && $0.source == source }) else { return nil }
        return "/track/\(index + 1)/\(path)"
    }

    /// The MIDI controls learned onto an address, as people read them ("CC 7 (channel 1)").
    package func learnedControls(for address: String) -> [String] {
        learnedControls().filter { $0.address == address }.map(\.title)
    }

    /// Forgets every MIDI control learned onto an address.
    package func forget(address: String) {
        guard let control else { return }
        // from the last: the places of those before stay
        for (index, learned) in learnedControls().enumerated().reversed() where learned.address == address {
            mc_control_forget(control, index)
        }
        saveBindings()
        model?.viewState.fileRevision += 1
    }

    /// The learned controls (as people read them, and the OSC address each moves).
    package func learnedControls() -> [(title: String, address: String)] {
        guard let control, let json = rustString(mc_control_learned(control)) else { return [] }
        struct Learned: Decodable { var title: String; var address: String }
        let list = (try? JSONDecoder().decode([Learned].self, from: Data(json.utf8))) ?? []
        return list.map { ($0.title, $0.address) }
    }

    /// Forgets a learned control (its place in `learnedControls()`).
    package func forget(_ index: Int) {
        guard let control, index >= 0 else { return }
        mc_control_forget(control, index)
        saveBindings()
    }

    /// The learned controls into their file (its comments stay).
    private func saveBindings() {
        guard let control, let text = rustString(mc_control_bindings(control)) else { return }
        let original = try? String(contentsOf: Self.bindingsURL, encoding: .utf8)
        guard let updated = try? CSON.text(json: text, updating: original) else { return }
        try? FileManager.default.createDirectory(at: AppFolders.base, withIntermediateDirectories: true)
        try? updated.write(to: Self.bindingsURL, atomically: true, encoding: .utf8)
    }

    /// MasterChain's default OSC pattern config, to save as a starting point.
    package static var defaultPatternConfig: String {
        rustString(mc_control_default_config()) ?? ""
    }

    /// What learning offers: the tracks', master's and outputs' main controls, as OSC addresses
    /// with a name.
    package func learnableAddresses() -> [(title: String, address: String)] {
        guard let model else { return [] }
        refreshTracks()
        var out: [(String, String)] = []
        for (i, track) in tracks.enumerated() {
            let mix = model.inputMixes.first { $0.id == track.mix }
            let name = track.source.flatMap { id in mix?.sources.first { $0.id == id }.map { model.sourceName($0.kind) } }
                ?? model.displayName(ofMix: track.mix)
            let n = i + 1
            for (what, path) in [("volume", "volume"), ("mute", "mute/toggle"), ("solo", "solo/toggle"), ("pan", "pan")] {
                out.append(("\(n) \(name) – \(what)", "/track/\(n)/\(path)"))
            }
        }
        // The mixes and their sources by their own addresses (by number; by name works too).
        for (m, mix) in orderedMixes.enumerated() {
            let name = model.displayName(ofMix: mix.id)
            out.append((String(localized: "Mix \(m + 1) \(name) – volume"), "/masterchain/mix/\(m + 1)/volume"))
            out.append((String(localized: "Mix \(m + 1) \(name) – mute"), "/masterchain/mix/\(m + 1)/mute/toggle"))
            for (i, source) in mix.sources.enumerated() {
                let title = "\(name) / \(model.sourceName(source.kind))"
                out.append((String(localized: "Source \(title) – volume"), "/masterchain/mix/\(m + 1)/source/\(i + 1)/volume"))
                out.append((String(localized: "Source \(title) – mute"), "/masterchain/mix/\(m + 1)/source/\(i + 1)/mute/toggle"))
            }
        }
        out.append((String(localized: "Master – volume"), "/master/volume"))
        for pair in 0 ..< model.pairCount {
            let label = model.pairLabel(pair)
            out.append(("\(label) – volume", "/masterchain/output/\(pair + 1)/volume"))
            out.append(("\(label) – mute", "/masterchain/output/\(pair + 1)/mute/toggle"))
            out.append(("\(label) – chain bypass", "/masterchain/output/\(pair + 1)/bypass/toggle"))
        }
        for (i, group) in model.mixerGroups.filter({ $0.kind == .mute }).enumerated() {
            out.append((String(localized: "Mute group \(group.name)"), "/masterchain/group/\(i + 1)/mute/toggle"))
        }
        out.append((String(localized: "Safety mute"), "/masterchain/mute/toggle"))
        return out
    }
}

extension RemoteControl {
    /// Where remote control's settings are in settings.cson (see `SettingField`).
    package static let settingFields: [SettingField] = [
        .at(Keys.oscEnabled, "remote.osc.enabled"),
        .at(Keys.oscPort, "remote.osc.port"),
        .at(Keys.oscHost, "remote.osc.feedback_host"),
        .at(Keys.oscSendPort, "remote.osc.feedback_port"),
        .at(Keys.oscPatternFile, "remote.osc.pattern_file"),
        .at(Keys.oscFeedbackTracks, "remote.osc.feedback_tracks"),
        .at(Keys.remoteVolumeOverlay, "remote.volume_overlay"),
        .at(Keys.midiEnabled, "remote.midi.enabled"),
        .at(Keys.midiInput, "remote.midi.input"),
        .at(Keys.midiOutput, "remote.midi.output"),
    ]
}
