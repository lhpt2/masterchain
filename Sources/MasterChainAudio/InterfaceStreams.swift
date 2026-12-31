import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

/// Interfaces with their own clock (docs/OWN_AGGREGATE.md, phase 2): instead of one aggregate
/// device of all interfaces, the engine runs on an aggregate of only the taps, and every
/// interface of the combination gets an IOProc of its own. Between the two clocks sits a clock
/// bridge (ring + adaptive resampler, Rust) per interface.
///
/// Made on the setup queue before the engine's I/O starts, taken down after it stopped; the
/// audio threads only read it.
package final class InterfaceStream: @unchecked Sendable {
    package let uid: String
    package let deviceID: AudioObjectID
    /// The interface's output channels (all its streams, in order).
    package let channels: Int
    package let deviceRate: Double
    package let engineRate: Double
    /// The fill the bridge keeps (engine frames), the interface's buffer (its frames).
    package let target: Int
    package let deviceFrames: Int
    /// The interface's input channels when it was made.
    package let inputChannels: Int
    /// For each of the interface's channels: the engine output it plays (-1: silence).
    package let engineChannels: UnsafeMutablePointer<Int>
    /// Only the channels that play go through the bridge (its resampler costs per channel):
    /// for each of the interface's channels its place in the bridge (-1: silence), and how many.
    package let slots: UnsafeMutablePointer<Int>
    package let carried: Int
    /// A stand-in (no interface of the combination there): every engine output onto its
    /// channels in turn, added up, as with one aggregate device.
    package let fold: Bool
    /// Its inputs (phase 4), the other way round: the interface's clock writes the ones the
    /// combination uses into a bridge of their own, the engine's takes them out each cycle.
    /// For each of the interface's input channels its place in that bridge (-1: unused), for
    /// each place the combination's input it is; how many (0: no input bridge).
    package let inputSlots: UnsafeMutablePointer<Int>
    package let inputTargets: UnsafeMutablePointer<Int>
    package let inputCarried: Int
    private let inputDeviceScratch: UnsafeMutablePointer<Float>
    private let inputEngineScratch: UnsafeMutablePointer<Float>
    private var inputBridgeIn: OpaquePointer?
    private var inputBridgeOut: OpaquePointer?
    private var inputStats: OpaquePointer?
    /// Interleaved frames, the engine's side and the interface's side.
    private let engineScratch: UnsafeMutablePointer<Float>
    private let deviceScratch: UnsafeMutablePointer<Float>
    private var bridgeIn: OpaquePointer?
    private var bridgeOut: OpaquePointer?
    private var stats: OpaquePointer?
    private var procID: AudioDeviceIOProcID?
    /// Seconds per host tick.
    private let secondsPerTick: Double

    package static let maxFrames = ChannelMaps.discardFrames

    /// nil if the interface isn't there or has no outputs.
    /// `inputs`: for each of the interface's input channels the combination's input it is (-1).
    package init?(uid: String, engineChannels map: [Int], inputs: [Int] = [], engineRate: Double, target: Int, fold: Bool = false) {
        guard let id = CA.deviceID(forUID: uid) else { return nil }
        let channels = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        let rate = CA.double(id, kAudioDevicePropertyNominalSampleRate) ?? 0
        guard channels > 0 || inputs.contains(where: { $0 >= 0 }), rate > 0, engineRate > 0 else { return nil }
        self.uid = uid
        deviceID = id
        self.channels = channels
        deviceRate = rate
        self.engineRate = engineRate
        self.target = target
        self.fold = fold
        deviceFrames = Int(CA.uint32(id, kAudioDevicePropertyBufferFrameSize))
        inputChannels = CA.channelCount(id, scope: kAudioObjectPropertyScopeInput)
        engineChannels = .allocate(capacity: channels)
        slots = .allocate(capacity: channels)
        var carried = 0
        for k in 0 ..< channels {
            engineChannels[k] = k < map.count ? map[k] : -1
            slots[k] = engineChannels[k] >= 0 || fold ? carried : -1
            if slots[k] >= 0 {
                carried += 1
            }
        }
        // None plays: one silent channel keeps the bridge (and the interface's clock) going.
        self.carried = max(carried, 1)
        engineScratch = .allocate(capacity: self.carried * Self.maxFrames)
        engineScratch.initialize(repeating: 0, count: self.carried * Self.maxFrames)
        deviceScratch = .allocate(capacity: self.carried * Self.maxFrames)
        deviceScratch.initialize(repeating: 0, count: self.carried * Self.maxFrames)
        let used = inputs.filter { $0 >= 0 }
        inputCarried = used.count
        inputSlots = .allocate(capacity: max(inputs.count, 1))
        inputTargets = .allocate(capacity: max(used.count, 1))
        var place = 0
        for (k, input) in inputs.enumerated() {
            inputSlots[k] = input >= 0 ? place : -1
            if input >= 0 {
                inputTargets[place] = input
                place += 1
            }
        }
        inputDeviceScratch = .allocate(capacity: max(used.count, 1) * Self.maxFrames)
        inputEngineScratch = .allocate(capacity: max(used.count, 1) * Self.maxFrames)
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9

        var input: OpaquePointer?
        var output: OpaquePointer?
        var stats: OpaquePointer?
        // Same rate: only the drift (≤ 0.2 %) to follow – cubic interpolation is clean enough
        // there and a fraction of the sinc's cost. Another rate: sinc.
        let poly = rate == engineRate
        guard mc_bridge_new(self.carried, engineRate, rate, target, poly, &input, &output, &stats) else {
            deallocate()
            return nil
        }
        bridgeIn = input
        bridgeOut = output
        self.stats = stats
        // The inputs: from the interface's rate to the engine's, the same fill (in its frames).
        if inputCarried > 0 {
            guard mc_bridge_new(inputCarried, rate, engineRate, Int(Double(target) * rate / engineRate), poly,
                                &inputBridgeIn, &inputBridgeOut, &inputStats)
            else {
                mc_bridge_free(bridgeIn, bridgeOut, self.stats)
                deallocate()
                return nil
            }
        }
    }

    /// Engine's audio thread: the engine's outputs of this cycle into the bridge.
    package func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
        let frames = min(frames, Self.maxFrames)
        guard frames > 0 else { return }
        // (Nothing plays: the scratch stays the silence it was made as.)
        let width = carried
        if fold {
            for i in 0 ..< frames * width {
                engineScratch[i] = 0
            }
            for c in 0 ..< count {
                guard let data = outputs[c].data else { continue }
                let stride = Int(outputs[c].stride), slot = c % width
                for i in 0 ..< min(frames, Int(outputs[c].frames)) {
                    engineScratch[i * width + slot] += data[i * stride]
                }
            }
            mc_bridge_write(bridgeIn, engineScratch, frames, width, Double(hostTime) * secondsPerTick)
            return
        }
        for k in 0 ..< channels {
            let slot = slots[k]
            guard slot >= 0 else { continue }
            let c = engineChannels[k]
            if c < count, let data = outputs[c].data {
                let stride = Int(outputs[c].stride)
                let available = min(frames, Int(outputs[c].frames))
                for i in 0 ..< available {
                    engineScratch[i * width + slot] = data[i * stride]
                }
                for i in available ..< frames {
                    engineScratch[i * width + slot] = 0
                }
            } else {
                for i in 0 ..< frames {
                    engineScratch[i * width + slot] = 0
                }
            }
        }
        mc_bridge_write(bridgeIn, engineScratch, frames, width, Double(hostTime) * secondsPerTick)
    }

    /// Engine's audio thread: this cycle's inputs of the interface into `buffers` (one of
    /// `ChannelMaps.discardFrames` per input of the combination).
    package func pull(into buffers: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64) {
        let frames = min(frames, Self.maxFrames), width = inputCarried
        guard width > 0, frames > 0 else { return }
        mc_bridge_read(inputBridgeOut, inputEngineScratch, frames, width, Double(hostTime) * secondsPerTick)
        for slot in 0 ..< width {
            let target = buffers + inputTargets[slot] * ChannelMaps.discardFrames
            for i in 0 ..< frames {
                target[i] = inputEngineScratch[i * width + slot]
            }
        }
    }

    /// Starts the interface's IOProc (setup queue).
    package func start() throws {
        let channels = channels
        let width = carried
        let slots = slots
        let scratch = deviceScratch
        let bridge = bridgeOut
        let secondsPerTick = secondsPerTick
        let inputWidth = inputCarried, inputSlots = inputSlots, inputScratch = inputDeviceScratch, inputBridge = inputBridgeIn
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, inInput, _, outOutput, _ in
            let now = Double(mach_absolute_time()) * secondsPerTick
            // Its inputs the combination uses, into their bridge.
            if inputWidth > 0 {
                var k = 0, inputFrames = 0
                for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput)) {
                    let streamWidth = Int(buffer.mNumberChannels)
                    guard streamWidth > 0 else { continue }
                    let bufferFrames = min(Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * streamWidth), InterfaceStream.maxFrames)
                    inputFrames = max(inputFrames, bufferFrames)
                    let data = buffer.mData?.assumingMemoryBound(to: Float.self)
                    for w in 0 ..< streamWidth {
                        let slot = inputSlots[k + w]
                        guard slot >= 0 else { continue }
                        for i in 0 ..< bufferFrames {
                            inputScratch[i * inputWidth + slot] = data?[i * streamWidth + w] ?? 0
                        }
                    }
                    k += streamWidth
                }
                if inputFrames > 0 {
                    mc_bridge_write(inputBridge, inputScratch, inputFrames, inputWidth, now)
                }
            }
            let buffers = UnsafeMutableAudioBufferListPointer(outOutput)
            var frames = 0
            if let first = buffers.first, first.mNumberChannels > 0 {
                frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
            }
            frames = min(frames, InterfaceStream.maxFrames)
            guard frames > 0 else { return }
            mc_bridge_read(bridge, scratch, frames, width, now)
            // Spread onto the interface's streams.
            var k = 0
            for buffer in buffers {
                let streamWidth = Int(buffer.mNumberChannels)
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self), streamWidth > 0 else { continue }
                let bufferFrames = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * streamWidth))
                for w in 0 ..< streamWidth {
                    let slot = k + w < channels ? slots[k + w] : -1
                    if slot >= 0 {
                        for i in 0 ..< bufferFrames {
                            data[i * streamWidth + w] = scratch[i * width + slot]
                        }
                    } else {
                        for i in 0 ..< bufferFrames {
                            data[i * streamWidth + w] = 0
                        }
                    }
                }
                k += streamWidth
            }
        }, String(localized: "Create IOProc"))
        self.procID = procID
        try check(AudioDeviceStart(deviceID, procID), String(localized: "Start audio"))
    }

    /// Still as it was made: the interface there under the same ID, at the same rate and
    /// buffer, with the same channels. Otherwise it is made anew (`StreamsOutput.sync`).
    package var isCurrent: Bool {
        guard let id = CA.deviceID(forUID: uid), id == deviceID else { return false }
        return CA.double(id, kAudioDevicePropertyNominalSampleRate) == deviceRate
            && Int(CA.uint32(id, kAudioDevicePropertyBufferFrameSize)) == deviceFrames
            && CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) == channels
            && CA.channelCount(id, scope: kAudioObjectPropertyScopeInput) == inputChannels
    }

    /// The interface's rate, buffer and channels: `changed` on the setup queue when one of them
    /// changes (until `stop`).
    private var watched: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    package func watch(_ changed: @escaping () -> Void) {
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        for (selector, scope) in [(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput),
                                  (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)]
        {
            var address = CA.address(selector, scope: scope)
            if AudioObjectAddPropertyListenerBlock(deviceID, &address, StereoRouter.setupQueue, block) == noErr {
                watched.append((address, block))
            }
        }
    }

    /// Stops the IOProc and the watching (setup queue; may block on Core Audio).
    package func stop() {
        for (address, block) in watched {
            var address = address
            AudioObjectRemovePropertyListenerBlock(deviceID, &address, StereoRouter.setupQueue, block)
        }
        watched = []
        guard let procID else { return }
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
        self.procID = nil
    }

    package typealias Status = (fill: UInt64, overruns: UInt64, underruns: UInt64, ppm: Int64)

    /// The outputs' bridge: fill (engine frames), overruns, underruns, drift correction (ppm);
    /// zeros once freed.
    package func status() -> Status {
        Self.status(stats)
    }

    /// The inputs' bridge (fill in the interface's frames); nil without inputs.
    package func inputStatus() -> Status? {
        inputCarried > 0 ? Self.status(inputStats) : nil
    }

    private static func status(_ stats: OpaquePointer?) -> Status {
        guard stats != nil else { return (0, 0, 0, 0) }
        var fill: UInt64 = 0, overruns: UInt64 = 0, underruns: UInt64 = 0, ppm: Int64 = 0
        mc_bridge_stats(stats, &fill, &overruns, &underruns, &ppm)
        return (fill, overruns, underruns, ppm)
    }

    /// After `stop()` and after the engine's I/O stopped: nothing uses it any more.
    package func free() {
        mc_bridge_free(bridgeIn, bridgeOut, stats)
        mc_bridge_free(inputBridgeIn, inputBridgeOut, inputStats)
        bridgeIn = nil
        bridgeOut = nil
        stats = nil
        inputBridgeIn = nil
        inputBridgeOut = nil
        inputStats = nil
        deallocate()
    }

    private func deallocate() {
        engineChannels.deallocate()
        slots.deallocate()
        engineScratch.deallocate()
        deviceScratch.deallocate()
        inputSlots.deallocate()
        inputTargets.deallocate()
        inputDeviceScratch.deallocate()
        inputEngineScratch.deallocate()
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        if status != noErr {
            throw CoreAudioError(operation: operation, status: status)
        }
    }

    /// The fill every bridge keeps – its latency – the same for all, so the bridges shift no
    /// interface against another and the delay compensation lines them up as with one aggregate
    /// device. It must hold the engine's buffer and the largest interface buffer of the
    /// combination (both arrive or go at once), the fade reserve (384 frames) and 4 ms for jitter.
    package static func target(for combination: InterfaceCombination, engineRate: Double, engineFrames: Int) -> Int {
        // (None there: the stand-in's. At least 512 frames: an interface coming back later –
        // a Bluetooth speaker's buffer is large – gets the same fill. Low latency chosen: no
        // such floor, 1 ms for jitter instead of 4.)
        let low = Stored.defaults.bool(forKey: Keys.ownStreamsLowLatency)
        var largest = low ? 0.0 : 512.0
        for uid in combination.presentUIDs.isEmpty ? StereoRouter.standIn().map({ [$0] }) ?? [] : combination.presentUIDs {
            guard let id = CA.deviceID(forUID: uid), let rate = CA.double(id, kAudioDevicePropertyNominalSampleRate), rate > 0 else { continue }
            let frames = Double(max(CA.uint32(id, kAudioDevicePropertyBufferFrameSize), 64))
            largest = max(largest, frames * engineRate / rate)
        }
        return Int(Double(engineFrames) + largest + 384 + engineRate * (low ? 0.001 : 0.004))
    }

    /// The stand-in's stream (`StereoRouter.standIn`): all engine outputs onto it in turn.
    package static func standIn(engineRate: Double, target: Int) -> InterfaceStream? {
        StereoRouter.standIn().flatMap { InterfaceStream(uid: $0, engineChannels: [], engineRate: engineRate, target: target, fold: true) }
    }

    /// The stream of one interface of the combination, with the engine outputs the combination
    /// puts on its channels and the combination's inputs it delivers (nil: not there).
    package static func make(uid: String, combination: InterfaceCombination, engineRate: Double, target: Int) -> InterfaceStream? {
        guard let id = CA.deviceID(forUID: uid) else { return nil }
        func map(inputs: Bool) -> [Int] {
            var map = [Int](repeating: -1, count: CA.channelCount(id, scope: inputs ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput))
            for (engine, channel) in combination.channels(inputs: inputs).enumerated() where channel.device == uid {
                if let index = channel.index, index < map.count, engine < StereoRouter.maxChannels {
                    map[index] = engine
                }
            }
            return map
        }
        return InterfaceStream(uid: uid, engineChannels: map(inputs: false), inputs: map(inputs: true), engineRate: engineRate, target: target)
    }
}

/// The streams the engine feeds (docs/OWN_AGGREGATE.md, phase 3: interfaces come and go
/// without the engine restarting). A fixed table the engine's audio thread reads every cycle
/// without a lock; the setup queue fills and empties its slots (one pointer each), and holds
/// each stream until the audio thread can't be using it any more.
package final class StreamTable: @unchecked Sendable {
    package static let capacity = 32
    private let slots = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: capacity)
    /// For the other threads (the audio thread doesn't take it).
    private let lock = NSLock()

    package init() {
        slots.initialize(repeating: nil, count: Self.capacity)
    }

    deinit {
        _ = takeAll()
        slots.deallocate()
    }

    /// Engine's audio thread: this cycle's outputs into every stream.
    package func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
        for i in 0 ..< Self.capacity {
            if let stream = slots[i] {
                Unmanaged<InterfaceStream>.fromOpaque(stream).takeUnretainedValue().push(outputs, count: count, frames: frames, hostTime: hostTime)
            }
        }
    }

    /// Engine's audio thread: the interfaces' inputs of this cycle into `buffers`.
    package func pull(into buffers: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64) {
        for i in 0 ..< Self.capacity {
            if let stream = slots[i] {
                Unmanaged<InterfaceStream>.fromOpaque(stream).takeUnretainedValue().pull(into: buffers, frames: frames, hostTime: hostTime)
            }
        }
    }

    /// The streams now, in their order (any thread but the audio one).
    package var streams: [InterfaceStream] {
        lock.withLock {
            (0 ..< Self.capacity).compactMap { slots[$0].map { Unmanaged<InterfaceStream>.fromOpaque($0).takeUnretainedValue() } }
        }
    }

    /// Setup queue: the engine feeds it from its next cycle on (false: the table is full).
    @discardableResult
    package func insert(_ stream: InterfaceStream) -> Bool {
        lock.withLock {
            guard let free = (0 ..< Self.capacity).first(where: { slots[$0] == nil }) else { return false }
            slots[free] = Unmanaged.passRetained(stream).toOpaque()
            return true
        }
    }

    /// Setup queue: takes streams out; once `settle` has let a cycle or two pass, they are the
    /// caller's to stop and free.
    package func remove(_ remove: [InterfaceStream]) -> [InterfaceStream] {
        lock.withLock {
            (0 ..< Self.capacity).compactMap { i -> InterfaceStream? in
                guard let pointer = slots[i] else { return nil }
                let stream = Unmanaged<InterfaceStream>.fromOpaque(pointer)
                guard remove.contains(where: { $0 === stream.takeUnretainedValue() }) else { return nil }
                slots[i] = nil
                return stream.takeRetainedValue()
            }
        }
    }

    package func takeAll() -> [InterfaceStream] {
        remove(streams)
    }

    /// Setup queue: waits until the audio thread has let go of what was just taken out (it reads
    /// a slot once per cycle; cycles are far below 100 ms).
    package static func settle() {
        usleep(100_000)
    }
}

/// Each interface of the combination with a stream of its own (none there: the stand-in
/// plays everything); they come and go while the engine plays on.
package final class StreamsOutput: AudioOutput, @unchecked Sendable {
    package let combination: InterfaceCombination
    private let table = StreamTable()
    /// Setup queue only: the engine's rate and buffer, the bridges' fill; nil once stopped.
    private var setup: (rate: Double, frames: Int, target: Int)?
    /// Main thread: the streams changed on their own (an interface's rate, buffer or channels).
    private let changed: @MainActor () -> Void
    /// Setup queue: a change already waiting (several notifications come at once).
    private var changePending = false

    package init(combination: InterfaceCombination, changed: @escaping @MainActor () -> Void) {
        self.combination = combination
        self.changed = changed
    }

    package var ownStreams: Bool { true }
    package var streams: [InterfaceStream] { table.streams }

    package func prepare(engineRate: Double, engineFrames: Int) {
        // Kept from before a restart: at another engine rate their bridges don't fit any more.
        if let old = setup, old.rate != engineRate {
            stop()
        }
        setup = (engineRate, engineFrames, InterfaceStream.target(for: combination, engineRate: engineRate, engineFrames: engineFrames))
    }

    package func start() {
        sync()
    }

    package func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
        table.push(outputs, count: count, frames: frames, hostTime: hostTime)
    }

    package func pull(into buffers: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64) {
        table.pull(into: buffers, frames: frames, hostTime: hostTime)
    }

    package func devicesChanged(then done: @escaping @MainActor () -> Void) -> Bool {
        StereoRouter.setupQueue.async { [self] in
            sync()
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
        return true
    }

    package func stop() {
        setup = nil
        // The engine writes into them no more: their own I/O stops, then they go.
        for stream in table.takeAll() {
            stream.stop()
            stream.free()
        }
    }

    /// Setup queue: the interfaces there now get their streams, the gone ones lose theirs
    /// (also back under another device ID: unplugged and plugged in again); the stand-in
    /// only while none is there.
    /// A stream's interface changed its rate, buffer or channels (setup queue): once it has
    /// settled, that stream is made anew – the engine plays on.
    private func interfaceChanged() {
        guard setup != nil, !changePending else { return }
        changePending = true
        StereoRouter.setupQueue.asyncAfter(deadline: .now() + 0.3) { [self] in
            changePending = false
            sync()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.changed() } }
        }
    }

    private func sync() {
        guard var setup else { return }
        let present = combination.presentUIDs
        // A larger buffer than the fill has room for: all streams anew with the larger fill
        // (the same for all, so the delay compensation keeps them aligned).
        let target = InterfaceStream.target(for: combination, engineRate: setup.rate, engineFrames: setup.frames)
        let grows = target > setup.target
        if grows {
            Log.audio.note("own streams: the fill grows from %ld to %ld frames", setup.target, target)
            setup.target = target
            self.setup = setup
        }
        let gone = table.remove(table.streams.filter {
            grows || !$0.isCurrent || ($0.fold ? !present.isEmpty : !present.contains($0.uid))
        })
        if !gone.isEmpty {
            StreamTable.settle()
            for stream in gone {
                stream.stop()
                stream.free()
            }
        }
        let playing = Set(table.streams.map(\.uid))
        var new = present.filter { !playing.contains($0) }
            .compactMap { InterfaceStream.make(uid: $0, combination: combination, engineRate: setup.rate, target: setup.target) }
        if present.isEmpty, !table.streams.contains(where: \.fold),
           let standIn = InterfaceStream.standIn(engineRate: setup.rate, target: setup.target)
        {
            new.append(standIn)
        }
        // Each on its own: one that won't start stays out, the others play.
        for stream in new {
            do {
                try stream.start()
                stream.watch { [weak self] in self?.interfaceChanged() }
                table.insert(stream)
            } catch {
                stream.stop()
                stream.free()
                Log.audio.note("the stream of %@ did not start: %@", stream.uid, error.localizedDescription)
            }
        }
        Log.audio.note("own output streams now: %ld interfaces", table.streams.count)
    }
}
