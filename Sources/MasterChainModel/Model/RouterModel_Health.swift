import CoreAudio
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation

/// An interface's own latency (frames): its output side, from Core Audio.
package struct DeviceLatency: Equatable {
    package var output: Int
}

/// Operating safety: how the audio thread keeps up (load, dropouts), the latency of each output,
/// and what happens when the interface goes: played on a fallback interface while it is away
/// (Settings → Audio), switched back once it is there again; a start that fails while it is
/// there is tried again.
extension RouterModel {
    // MARK: Load and dropouts

    /// Once a second (the latency timer): the audio thread's load and dropouts.
    package func updateHealth() {
        guard audioState.isRunning else {
            if audioState.cpuLoad != 0 {
                audioState.cpuLoad = 0
            }
            if audioState.cpuLoadAverage != 0 {
                audioState.cpuLoadAverage = 0
            }
            return
        }
        let perf = router.performance()
        // Set only when it shows differently (every change redraws what shows it).
        if abs(perf.load - audioState.cpuLoad) >= 0.01 {
            audioState.cpuLoad = perf.load
        }
        if abs(perf.average - audioState.cpuLoadAverage) >= 0.01 {
            audioState.cpuLoadAverage = perf.average
        }
        if perf.dropouts != audioState.dropouts {
            if perf.dropouts > audioState.dropouts {
                audioState.lastDropout = Date()
            }
            audioState.dropouts = perf.dropouts
        }
    }

    /// Counts the dropouts from zero again.
    package func resetDropouts() {
        router.resetDropouts()
        audioState.dropouts = 0
        audioState.lastDropout = nil
    }

    // MARK: Latency per output

    private static func frames(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> Int {
        var address = CA.address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard object != kAudioObjectUnknown, AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return Int(value)
    }

    /// A device's latency in a scope: its own, its safety offset and its first stream's.
    private static func latency(of device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var total = frames(device, kAudioDevicePropertyLatency, scope: scope)
            + frames(device, kAudioDevicePropertySafetyOffset, scope: scope)
        var address = CA.address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr, let first = streams.first {
                total += frames(first, kAudioStreamPropertyLatency, scope: kAudioObjectPropertyScopeGlobal)
            }
        }
        return total
    }

    /// Once audio runs: the interfaces' and the aggregate's latencies (Core Audio is asked once,
    /// not while drawing).
    package func measureLatencies() {
        var latencies: [String: DeviceLatency] = [:]
        // Interfaces with their own clock (`InterfaceStream`): each plays its own buffer too
        // (with one aggregate, all share its buffer), and may run at another rate than the engine;
        // the ones with a stream now (the stand-in too).
        #if OWN_STREAMS
            let streamUIDs = router.output.streams.map(\.uid)
        #else
            let streamUIDs: [String] = []
        #endif
        let own = !streamUIDs.isEmpty
        let uids = own ? streamUIDs
            : InterfaceCombination.isCombined(selectedUID) ? (InterfaceCombination.current?.presentUIDs ?? []) : [selectedUID]
        let engineRate = router.sampleRate
        for uid in uids {
            guard let id = CA.deviceID(forUID: uid) else { continue }
<<<<<<< HEAD
            var frames = Double(Self.latency(of: id, scope: kAudioObjectPropertyScopeOutput))
            if own {
                frames += Double(CA.uint32(id, kAudioDevicePropertyBufferFrameSize))
            }
            // In the engine's frames (the delays are counted in them): an interface may report
            // at another rate (a drift-compensated Bluetooth device at 44.1 kHz).
            if let rate = CA.double(id, kAudioDevicePropertyNominalSampleRate), rate > 0, engineRate > 0 {
                frames *= engineRate / rate
            }
            latencies[uid] = DeviceLatency(output: Int(frames.rounded()))
=======
            let frames = Double(Self.latency(of: id, scope: kAudioObjectPropertyScopeOutput))
            latencies[uid] = DeviceLatency(output: DelayMath.engineFrames(frames, interfaceRate: CA.double(id, kAudioDevicePropertyNominalSampleRate),
                                                                          engineRate: engineRate))
>>>>>>> no-migrations
        }
        audioState.deviceLatencies = latencies
        audioState.inputLatency = Self.latency(of: router.aggregateID, scope: kAudioObjectPropertyScopeInput)
    }

    // MARK: Delay compensation

    /// MasterChain's outputs as they are on the interfaces now: the interface (UID) and its
    /// channel (0-based) per output; nil where one plays nowhere.
    package func outputPlaces() -> [(uid: String, index: Int)?] {
        if InterfaceCombination.isCombined(selectedUID) {
            return (InterfaceCombination.current?.channels(inputs: false) ?? []).map { channel in
                guard let uid = channel.device, let index = channel.index, !InterfaceCombination.isPlaceholder(uid) else { return nil }
                return (uid, index)
            }
        }
        return (0 ..< (selectedDevice?.outputChannels ?? 0)).map { (selectedUID, $0) }
    }

    /// The delays (Settings → Audio → Delay compensation) handed to the audio thread – after
    /// audio was set up, the sample rate changed, or a delay was changed.
    package func applyOutputDelays() {
        let rate = router.sampleRate > 0 ? router.sampleRate : 48000
        router.outputDelays.set(frames: outputPlaces().map { place in
            guard let place else { return 0 }
            return DelayMath.frames(ms: DelayCompensation.total(place.uid, index: place.index), rate: rate)
        })
    }

    /// The delay set for an output pair (its left output), in ms.
    package func outputDelayMS(_ pair: Int) -> Double {
        let places = outputPlaces()
        guard pair * 2 < places.count, let place = places[pair * 2] else { return 0 }
        return DelayCompensation.total(place.uid, index: place.index)
    }

    /// Each interface in use delayed so its outputs come out with the slowest one's (by the
    /// output latency the interfaces report – what comes after them, e.g. a wireless system or
    /// a speaker's own processing, isn't known and is added by hand).
    package func alignInterfaceDelays() {
        let rate = router.sampleRate
        // Only the interfaces chosen for it (Settings → Audio → Delay compensation).
        let chosen = audioState.deviceLatencies.filter { DelayCompensation.isAligned($0.key) }
        guard rate > 0, chosen.count >= 2 else { return }
        let ms = chosen.mapValues { Double($0.output) / rate * 1000 }
        // Outputs left out keep what they had in all (with delays per output).
        var kept: [DelayMath.Output: Double] = [:]
        if DelayCompensation.perOutput {
            for place in outputPlaces().compactMap(\.self)
                where ms[place.uid] != nil && !DelayCompensation.isAligned(place.uid, index: place.index)
            {
                kept[DelayMath.Output(place.uid, place.index)] = DelayCompensation.total(place.uid, index: place.index)
            }
        }
        guard var change = DelayMath.aligned(latencies: ms, kept: kept) else { return }
        // Your corrections by hand since the last alignment stay on top of the new values.
        var aligned = DelayCompensation.aligned
        for (uid, delay) in change.interfaces {
            change.interfaces[uid] = max(delay + DelayCompensation.correction(uid), 0)
            aligned[uid] = delay
        }
        DelayCompensation.aligned = aligned
        setDelays(change)
        viewState.fileRevision += 1
    }

    /// The output that sounds latest (the smallest delay) becomes the reference: its delay 0,
    /// every other output's lowered by as much – the differences between them stay. Returns
    /// whether anything changed.
    @discardableResult
    package func setLatestOutputAsReference() -> Bool {
        var totals: [DelayMath.Output: Double] = [:]
        for place in outputPlaces().compactMap(\.self) {
            totals[DelayMath.Output(place.uid, place.index)] = DelayCompensation.total(place.uid, index: place.index)
        }
        guard let change = DelayMath.latestAsReference(totals: totals, perOutput: DelayCompensation.perOutput) else { return false }
        setDelays(change)
        return true
    }

    /// Keeps the delays and hands them to the audio thread.
    private func setDelays(_ change: DelayMath.Change) {
        for (uid, ms) in change.interfaces {
            DelayCompensation.setInterface(uid, ms)
        }
        for (output, ms) in change.outputs {
            DelayCompensation.setOutput(output.uid, index: output.index, ms)
        }
        applyOutputDelays()
        viewState.fileRevision += 1
    }

    /// The output(s) with the smallest delay now – the reference the others are delayed to.
    package func delayReferenceName() -> String? {
        let outputs = outputPlaces().compactMap(\.self).map { DelayMath.Output($0.uid, $0.index) }
        let references = DelayMath.references(outputs) { DelayCompensation.total($0.uid, index: $0.index) }
        guard !references.isEmpty else { return nil }
        // A whole interface, or its outputs by name.
        return references.map { reference in
            let device = audioState.devices.first { $0.uid == reference.uid }
            let name = device?.name ?? reference.uid
            guard let indices = reference.indices else { return name }
            return "\(name): " + indices.map { DelayMath.outputName($0, channelNames: device?.channelNames ?? []) }.joined(separator: ", ")
        }.sorted().joined(separator: " · ")
    }

    /// The interface an output pair plays on now (its UID).
    package func interfaceUID(ofPair pair: Int) -> String? {
        guard InterfaceCombination.isCombined(selectedUID) else { return selectedUID }
        let channels = InterfaceCombination.current?.channels(inputs: false) ?? []
        guard pair * 2 < channels.count, let uid = channels[pair * 2].device, !InterfaceCombination.isPlaceholder(uid) else { return nil }
        return uid
    }

    /// How long the sound takes through MasterChain to an output pair, in ms: in (the
    /// aggregate's input side), a buffer in and one out, the chain's plugins, then the
    /// interface's output side. Nil while audio doesn't run or the pair plays nowhere.
    package func outputLatencyMS(_ pair: Int) -> Double? {
        let rate = router.sampleRate
        guard audioState.isRunning, rate > 0, let uid = interfaceUID(ofPair: pair) else { return nil }
        return latency(ofPair: pair, uid: uid, rate: rate).totalMS
    }

    /// The parts of an output pair's latency now.
    private func latency(ofPair pair: Int, uid: String, rate: Double) -> OutputLatency {
        OutputLatency(rate: rate, inputFrames: audioState.inputLatency, bufferFrames: runningBufferFrames,
                      interfaceFrames: audioState.deviceLatencies[uid]?.output ?? 0, pluginsMS: chainLatencyMS(pair),
                      delayMS: outputDelayMS(pair))
    }

    /// The parts of `outputLatencyMS`, for its tooltip.
    package func outputLatencyParts(_ pair: Int) -> String {
        let rate = router.sampleRate
        guard rate > 0, let uid = interfaceUID(ofPair: pair) else { return "" }
        func ms(_ value: Double) -> String {
            String(format: "%.1f ms", value)
        }
        let parts = latency(ofPair: pair, uid: uid, rate: rate)
        return String(localized: "In: \(ms(parts.inputMS)) · buffers: \(ms(parts.buffersMS)) · plugins: \(ms(parts.pluginsMS)) · delay: \(ms(parts.delayMS)) · interface out: \(ms(parts.interfaceMS))")
    }

    // MARK: When the interface goes

    /// The interface to play on while the chosen one is gone (Settings → Audio; empty: none).
    package var fallbackUID: String {
        get { defaults.string(forKey: Keys.fallbackDevice) ?? "" }
        set { defaults.set(newValue, forKey: Keys.fallbackDevice) }
    }

    /// Playing on the fallback: the interface it stands in for.
    package var failoverFrom: String? {
        get { defaults.string(forKey: Keys.failoverFrom).flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: Keys.failoverFrom) }
    }

    /// After the device list changed: the chosen interface gone → its fallback (if set and
    /// there); back → on it again. Returns whether it switched (audio is set up anew then).
    /// `before`: the devices before the change (for the names of those gone).
    package func followInterfaceAvailability(before: [OutputDevice]) -> Bool {
        let present = Set(audioState.devices.map(\.uid))
        func name(_ uid: String) -> String {
            (before + audioState.devices).first { $0.uid == uid }?.name ?? uid
        }
        let wanted = audioState.isRunning || defaults.bool(forKey: Keys.running)
        switch Failover.decide(selected: selectedUID, selectedThere: selectedDevice != nil, present: present, failoverFrom: failoverFrom,
                               fallback: fallbackUID, wanted: wanted) {
        case nil:
            return false
        case let .back(original):
            failoverFrom = nil
            let fallback = selectedUID
            selectedUID = original // sets audio up anew if it runs
            if !audioState.isRunning, defaults.bool(forKey: Keys.running) {
                start()
            }
            audioState.errorMessage = String(localized: "“\(name(original))” is back – playing on it again (instead of “\(name(fallback))”).")
            return true
        case let .toFallback(fallback, gone):
            failoverFrom = gone
            selectedUID = fallback
            if !audioState.isRunning {
                start()
            }
            audioState.errorMessage = String(localized: "“\(name(gone))” is gone – playing on the fallback “\(name(fallback))” until it is back.")
            return true
        }
    }

    /// Playing on a combination of interfaces: says which of them went or came back (their
    /// outputs are silent meanwhile).
    package func noteCombinationChange(present: [String]) {
        guard let combination = InterfaceCombination.current else { return }
        let before = Set(audioState.combinationPresentAtStart), now = Set(present)
        let names = { (uids: Set<String>) in combination.members.filter { uids.contains($0.uid) }.map(\.name).joined(separator: ", ") }
        let gone = before.subtracting(now), back = now.subtracting(before)
        if !gone.isEmpty {
            audioState.errorMessage = String(localized: "Missing: \(names(gone)) – its outputs are silent until it is back (the others play on).")
        } else if !back.isEmpty {
            audioState.errorMessage = String(localized: "Back: \(names(back)) – its outputs play again.")
        }
    }

    /// A start failed while the interface is there: tried again a few times (an interface just
    /// plugged in often isn't ready at once).
    package func retryFailedStart() {
        guard selectedDevice != nil, defaults.bool(forKey: Keys.running),
              let delay = Failover.retryDelay(attempt: audioState.startRetries + 1) else { return }
        audioState.startRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.audioState.isRunning, !self.audioState.isStarting else { return }
                Log.model.note("retrying the audio start (%ld)", self.audioState.startRetries)
                self.start()
            }
        }
    }
}
