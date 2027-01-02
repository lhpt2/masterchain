import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    // MARK: Volume

    package var pairCount: Int {
        Volume.pairCount(channelCount: channelCount)
    }

    /// Pairs with at least one output that isn't Off. Pairs that are completely off are hidden
    /// in the menu, the effects window and the rack (their settings are kept).
    package var activePairs: [Int] {
        // Routed, or an input mix plays on it.
        let routed = (0 ..< pairCount).map { pair in
            source(for: 2 * pair) != .off || source(for: 2 * pair + 1) != .off || !mixes(onPair: pair).isEmpty
        }
        return (0 ..< pairCount).filter { routed[$0] }
    }

    /// The pairs with an effect chain shown (the active ones).
    package var chainPairs: [Int] {
        activePairs
    }

    /// "1/2", "3/4", …; a mix source's chain by the source's name.
    /// The names an output pair's channels have (your own, Settings → Audio, or the
    /// interface's), shortened where they share a beginning ("Monitor L", "Monitor R": "Monitor
    /// L/R"); nil while they are only numbered.
    package func outputPairName(_ pair: Int) -> String? {
        OutputNames.pairName(pair, channelNames: selectedDevice?.channelNames ?? [], mono: isMonoOutput(pair)) { Self.numberedOutputName($0) }
    }

    /// "Output n", localized once per number (asked for every channel on every redraw;
    /// formatting a localized text is slow).
    private static func numberedOutputName(_ number: Int) -> String {
        if let known = numberedOutputNames[number] { return known }
        let name = String(localized: "Output \(number)")
        numberedOutputNames[number] = name
        return name
    }

    private static var numberedOutputNames: [Int: String] = [:]

    /// An output channel as a mix's routing takes it: a mono output's right channel (its
    /// placeholder) is its left one.
    package func routedOutput(_ output: Int) -> Int {
        isMonoOutput(output / 2) ? output / 2 * 2 : output
    }

    /// An output channel's name ("3: Center"); a mono output's right one is its left one's.
    package func outputChannelName(_ output: Int) -> String {
        let names = selectedDevice?.channelNames ?? []
        let channel = routedOutput(output)
        return names.indices.contains(channel) ? names[channel] : Self.numberedOutputName(channel + 1)
    }

    /// The outputs a mix's channel plays on, by name ("3: Monitor L, 5: Sub"); empty: none.
    package func outputNames(of mix: InputMix, channel: Int) -> String {
        let names = selectedDevice?.channelNames ?? []
        // A mono output's right channel is a placeholder: its left one names it.
        var seen = Set<Int>()
        return mix.outputs(ofChannel: channel)
            .map { isMonoOutput($0 / 2) ? $0 / 2 * 2 : $0 }
            .filter { seen.insert($0).inserted }
            .map { names.indices.contains($0) ? names[$0] : Self.numberedOutputName($0 + 1) }
            .joined(separator: ", ")
    }

    /// An output pair as the mixer names it: its channels' names if they have any, else its
    /// numbers ("Outputs 1/2").
    package func outputPairTitle(_ pair: Int) -> String {
        numberedPairName(pair) ?? String(localized: "Outputs \(pairLabel(pair))")
    }

    /// An output pair's name with its numbers before it ("3/4 Monitor"), if it has a name.
    package func numberedPairName(_ pair: Int) -> String? {
        outputPairName(pair).map { "\(Volume.pairLabel(pair: pair, channelCount: channelCount)) \($0)" }
    }

    /// A chain's label as shown: an output pair with its numbers and name ("3/4 Monitor"), any
    /// other chain (a mix, a source, a post-fader chain) by its own label.
    package func entityLabel(_ index: Int) -> String {
        index < pairCount ? numberedPairLabel(index) : pairLabel(index)
    }

    /// An output pair's numbers, with its name after them where it has one ("3/4 Monitor").
    package func numberedPairLabel(_ pair: Int) -> String {
        numberedPairName(pair) ?? Volume.pairLabel(pair: pair, channelCount: channelCount)
    }

    package func pairLabel(_ pair: Int) -> String {
        if let output = self.pair(ofPostChain: pair) {
            return String(localized: "\(numberedPairLabel(output)) post-fader")
        }
        if let mix = mix(ofPostChain: pair) {
            return String(localized: "\(displayName(ofMix: mix.id)) post-fader")
        }
        if let mix = mix(ofChain: pair) {
            return displayName(ofMix: mix.id)
        }
        if let index = sourceIndex(ofChain: pair) {
            let source = mixSources[index]
            let name = sourceName(source.kind)
            // A chain of its own: with the mixes it is in.
            return source.chainKey == source.kind.key ? name : "\(name) (\(mixNames(using: source.chainKey)))"
        }
        return Volume.pairLabel(pair: pair, channelCount: channelCount)
    }

    package func volume(for pair: Int) -> PairVolume {
        pair < pairVolumes.count ? pairVolumes[pair] : PairVolume()
    }

    package func updateVolume(for pair: Int, _ change: (inout PairVolume) -> Void) {
        ensureRoutes()
        guard pair < pairVolumes.count else { return }
        let old = pairVolumes[pair]
        let before = old.level
        change(&pairVolumes[pair])
        spreadOutputChange(pair, before: old, after: pairVolumes[pair])
        // Linked faders follow (mixes and other outputs).
        if pairVolumes[pair].level != before {
            followLinks(of: Self.outputStripID(pair), from: Volume.decibels(forLevel: before),
                        db: Volume.decibels(forLevel: pairVolumes[pair].level))
        }
    }

    package func loadVolumes() {
        let saved: Data? = stored(Keys.volumes)
        pairVolumes = Volume.decode(saved, pairCount: pairCount)
    }

    /// The I/O buffer as it runs (frames; 0 while stopped).
    package var runningBufferFrames: Int {
        audioState.isRunning ? Int(router.bufferFrames) : 0
    }

    /// The plugins with a latency of their own (frames at the current rate), most first.
    package var latentPlugins: [(id: UUID, frames: Int)] {
        audioState.appliedLatencies.filter { $0.value > 0 }.map { (id: $0.key, frames: $0.value) }.sorted { $0.frames > $1.frames }
    }

    /// The latency of the longest chain's plugins together (frames).
    package var longestChainLatency: Int {
        let chains = pairEffects + sourceChains.map(\.effects)
        return chains.map { chain in chain.filter { !$0.bypassed }.reduce(0) { $0 + (audioState.appliedLatencies[$1.id] ?? 0) } }.max() ?? 0
    }

    /// Settings → Audio: the clock interface to this rate – audio stopped, the rate set, set
    /// up anew once the interface runs at it (or followed live, if so set).
    package func setClockSampleRate(_ rate: Double, deviceID: AudioObjectID) {
        guard CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) != rate else { return }
        guard audioState.isRunning, audioState.sampleRateRestarts else {
            CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
            return
        }
        holdStartSilence()
        router.stop()
        CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
        // Started again once the interface is at the rate (at most two seconds).
        var tries = 0
        func startWhenReady() {
            tries += 1
            if CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) == rate || tries >= 20 {
                start()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { startWhenReady() } }
            }
        }
        startWhenReady()
    }

    /// Whether anything is routed to a pair: one of its channels plays something, or a mix
    /// plays on it.
    package func pairReceivesAudio(_ pair: Int) -> Bool {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < routes.count }
        return channels.contains { routes[$0] != .off } || !mixes(onPair: pair).isEmpty
    }

    // MARK: Presets

    /// Where the mixes that play everything else play (the other mixes stay where they are).
    package func apply(_ preset: RoutingPreset) {
        for id in everythingElseMixes {
            updateMix(id) { mix in
                for pair in 0 ..< pairCount {
                    mix.setRoutes(preset.routes(onPair: pair), onPair: pair)
                }
            }
        }
    }

    package var channelCount: Int {
        min(selectedDevice?.outputChannels ?? 0, StereoRouter.maxChannels)
    }

    /// The selected interface's output channels MasterChain plays on.
    package var outputChannelCount: Int {
        channelCount
    }

    /// Swaps what a pair's two channels play (L ↔ R; also two inputs).
    package func swapChannels(ofPair pair: Int) {
        let left = 2 * pair
        let right = left + 1
        guard right < channelCount else { return }
        // Each plays what the other did (stereo mix L/R, mono, inputs).
        let a = source(for: left)
        let b = source(for: right)
        setSource(b, for: left)
        setSource(a, for: right)
        // The mixes' points: what went to the pair's left goes to its right, and back.
        for index in mixes(onPair: pair) {
            let swapped = InputMix.RouteBit.mirrored(inputMixes[index].routes(onPair: pair))
            setMixRoutes(index, onPair: pair, swapped)
        }
    }

    package func loadRoutes() {
        let saved: [Int]? = stored(Keys.routes)
        routes = RoutingStorage.decode(saved, channelCount: channelCount)
    }

    package func refreshDevices() {
        let previousCount = selectedDevice?.outputChannels
        syncInterfaceCombination()
        var devices = CA.outputDevices()
        // The combination is there even when none of its interfaces is (its channels are
        // placeholders then): MasterChain keeps playing on it.
        if let combination = InterfaceCombination.current, !combination.members.isEmpty,
           !devices.contains(where: { InterfaceCombination.isCombined($0.uid) })
        {
            devices.append(OutputDevice(id: AudioObjectID(kAudioObjectUnknown), uid: InterfaceCombination.uid,
                                        name: InterfaceCombination.name,
                                        channelNames: ChannelNaming.apply(combination.channelNames(inputs: false), device: InterfaceCombination.uid, inputs: false),
                                        inputNames: ChannelNaming.apply(combination.channelNames(inputs: true), device: InterfaceCombination.uid, inputs: true)))
        }
        // Set only when changed: every setting redraws the whole interface.
        if devices != audioState.devices {
            audioState.devices = devices
        }
        if let count = selectedDevice?.outputChannels, count != previousCount || routes.count != count {
            loadRoutes()
            loadVolumes()
            loadEffects()
        }
    }

    package func observeDeviceList() {
        var addr = CA.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in
            Task { @MainActor in self?.deviceListChanged() }
        }
        // The tap listens to the system output device; follow it when it changes.
        var output = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(CA.system, &output, .main) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkSystemOutput()
                // Only while following the system output; a chosen device stays. Own streams:
                // the taps follow it live (no interruption).
                if self.audioState.isRunning, self.captureDevice == nil,
                   !self.router.followSystemOutput(self.audioState.systemOutputUID)
                {
                    self.start()
                }
            }
        }
        checkSystemOutput()
    }

    /// Reads the interfaces again on request (Settings → Audio): as when the system says the list
    /// changed; while audio is being set up, right after.
    package func reloadDevices() {
        deviceListChanged()
    }

    /// A change of the device list that came while starting: now.
    package func catchUpOnDeviceList() {
        guard deviceListChangedWhileStarting, !audioState.isStarting, audioState.launched else { return }
        deviceListChangedWhileStarting = false
        deviceListChanged()
    }

    package func checkSystemOutput() {
        let systemOutput = CA.defaultOutputDeviceUID()
        if audioState.systemOutputUID != systemOutput {
            audioState.systemOutputUID = systemOutput
        }
        // (MasterChain's own devices are aggregates too, but their tap delivers: no warning.)
        let sub = systemOutput.flatMap { $0.hasPrefix(MasterChainDevices.uidPrefix) ? nil : CA.aggregateSubDevices(ofUID: $0) }
        let aggregate = sub != nil
        if audioState.systemOutputIsAggregate != aggregate {
            audioState.systemOutputIsAggregate = aggregate
        }
        let candidates = (sub?.uids ?? []).compactMap { uid -> (uid: String, name: String)? in
            guard let id = CA.deviceID(forUID: uid) else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid)
        }
        // "MasterChain System" chosen as the system output (Settings → Audio): that one, else an
        // interface of the aggregate.
        let system = aggregate && systemOutputOnMasterChain && CA.deviceID(forUID: MasterChainDevices.systemUID) != nil
            ? (uid: MasterChainDevices.systemUID, name: MasterChainDevices.systemName) : nil
        let suggestion = system ?? candidates.first { !$0.name.localizedCaseInsensitiveContains("BlackHole") } ?? candidates.first
        if audioState.suggestedSystemOutput?.uid != suggestion?.uid {
            audioState.suggestedSystemOutput = suggestion
        }
    }

    /// Sets the system output to the suggested device (the listener then restarts the tap).
    package func useSuggestedSystemOutput() {
        guard let suggestion = audioState.suggestedSystemOutput else { return }
        if !CA.setDefaultOutputDevice(uid: suggestion.uid) {
            audioState.errorMessage = String(localized: "The system output could not be changed. Change it in System Settings → Sound.")
        }
    }

    /// The combination of interfaces (Settings → Audio): its channels as last seen kept, its
    /// aggregate device made anew when an interface came or went.
    /// Interfaces recognized wherever they are plugged in: saved UIDs that aren't there now taken
    /// over by the same model on another USB port (unless identical interfaces are told apart by
    /// port, Settings → Audio) – the combination's members, their channel names, the fallback and
    /// the stereo mix's device.
    package func rehomeDevices() {
        guard !CA.devicesByPort else { return }
        let present = CA.allDeviceUIDs()
        var claimed = Set<String>()
        var combination = InterfaceCombination.current
        // The members there under their own UID claim it first.
        for member in combination?.members ?? [] where present.contains(member.uid) {
            claimed.insert(member.uid)
        }
        for member in combination?.members ?? [] where !present.contains(member.uid) {
            guard let new = CA.presentUID(for: member.uid, among: present, claimed: claimed) else { continue }
            Log.model.note("interface %@ recognized as %@ (another USB port)", member.uid, new)
            combination?.replaceUID(member.uid, with: new)
            ChannelNaming.move(from: member.uid, to: new)
            DelayCompensation.move(from: member.uid, to: new)
            claimed.insert(new)
        }
        if let combination, combination != InterfaceCombination.current {
            InterfaceCombination.current = combination
        }
        for key in [Keys.fallbackDevice, Keys.capture] {
            guard let saved = defaults.string(forKey: key), !saved.isEmpty, !present.contains(saved),
                  let new = CA.presentUID(for: saved, among: present, claimed: []) else { continue }
            defaults.set(new, forKey: key)
            if key == Keys.capture {
                audioState.captureUID = new
            }
        }
        let selected = selectedUID
        if !selected.isEmpty, !InterfaceCombination.isCombined(selected), !present.contains(selected),
           let new = CA.presentUID(for: selected, among: present, claimed: claimed)
        {
            selectedUID = new
            ChannelNaming.move(from: selected, to: new)
            DelayCompensation.move(from: selected, to: new)
        }
    }

    package func deviceListChanged() {
        // While audio is set up (or Core Audio is first contacted at launch): afterwards, once.
        // The setup itself changes the device list (its aggregate device), and reading the
        // list now would wait for Core Audio on the main thread – the menu wouldn't open – or
        // even start the setup anew.
        if audioState.isStarting || !audioState.launched {
            deviceListChangedWhileStarting = true
            return
        }
        let before = audioState.devices
        refreshDevices()
        refreshFeedbackInputs(force: true)
        // An interface that came (back) – a Bluetooth speaker reconnecting – gets its level.
        if audioState.devices != before {
            applyOutputGains()
        }
        // Playing on the combination: an interface of it came or went – audio set up anew (the
        // channels stay where they are, the missing ones placeholders), and said so.
        if audioState.isRunning, InterfaceCombination.isCombined(selectedUID) {
            let present = InterfaceCombination.current?.presentUIDs ?? []
            if present != audioState.combinationPresentAtStart {
                noteCombinationChange(present: present)
                // Each interface on its own stream: only its stream comes or goes, the engine
                // plays on (also when none is left: they play again when they are back).
                // (Their latencies anew: the delay alignment's suggestion.)
                if router.output.devicesChanged(then: { [weak self] in self?.measureLatencies() }) {
                    audioState.combinationPresentAtStart = present
                    if present.isEmpty, let standIn = StereoRouter.standIn() {
                        let name = audioState.devices.first { $0.uid == standIn }?.name ?? standIn
                        audioState.errorMessage = String(localized: "None of the combination's interfaces is there – everything plays on “\(name)” until one is back.")
                    }
                    return
                }
                start()
                return
            }
        }
        // The interface gone: on the fallback (Settings → Audio); back: on it again.
        if followInterfaceAvailability(before: before) {
            return
        }
        // Interface unplugged → stop cleanly; plugged back in → resume automatically.
        if audioState.isRunning, selectedDevice == nil {
            router.stop()
            audioState.phase = .stopped
            audioState.errorMessage = String(localized: "Output device was disconnected – MasterChain plays again as soon as it is back. A fallback interface can stand in meanwhile (Settings → Audio).")
        } else if !audioState.isRunning, selectedDevice != nil, defaults.bool(forKey: Keys.running) {
            start()
        } else if audioState.isRunning, audioState.capturing != captureKey {
            // The chosen capture device was unplugged (system output now) or is back.
            start()
        }
    }
}
