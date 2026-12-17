import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// Interfaces with their own clock (docs/OWN_AGGREGATE.md, phase 2): instead of one aggregate
/// device of all interfaces, the engine runs on an aggregate of only the taps, and every
/// interface of the combination gets an IOProc of its own. Between the two clocks sits a clock
/// bridge (ring + adaptive resampler, Rust) per interface.
///
/// Made on the setup queue before the engine's I/O starts, taken down after it stopped; the
/// audio threads only read it.
final class InterfaceStream: @unchecked Sendable {
    let uid: String
    let deviceID: AudioObjectID
    /// The interface's output channels (all its streams, in order).
    let channels: Int
    let deviceRate: Double
    let engineRate: Double
    /// The fill the bridge keeps (engine frames), the interface's buffer (its frames).
    let target: Int
    let deviceFrames: Int
    /// For each of the interface's channels: the engine output it plays (-1: silence).
    let engineChannels: UnsafeMutablePointer<Int>
    /// Only the channels that play go through the bridge (its resampler costs per channel):
    /// for each of the interface's channels its place in the bridge (-1: silence), and how many.
    let slots: UnsafeMutablePointer<Int>
    let carried: Int
    /// A stand-in (no interface of the combination there): every engine output onto its
    /// channels in turn, added up, as with one aggregate device.
    let fold: Bool
    /// Interleaved frames, the engine's side and the interface's side.
    private let engineScratch: UnsafeMutablePointer<Float>
    private let deviceScratch: UnsafeMutablePointer<Float>
    private var bridgeIn: OpaquePointer?
    private var bridgeOut: OpaquePointer?
    private var stats: OpaquePointer?
    private var procID: AudioDeviceIOProcID?
    /// Seconds per host tick.
    private let secondsPerTick: Double

    static let maxFrames = ChannelMaps.discardFrames

    /// nil if the interface isn't there or has no outputs.
    init?(uid: String, engineChannels map: [Int], engineRate: Double, target: Int, fold: Bool = false) {
        guard let id = CA.deviceID(forUID: uid) else { return nil }
        let channels = CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput)
        let rate = CA.double(id, kAudioDevicePropertyNominalSampleRate) ?? 0
        guard channels > 0, rate > 0, engineRate > 0 else { return nil }
        self.uid = uid
        deviceID = id
        self.channels = channels
        deviceRate = rate
        self.engineRate = engineRate
        self.target = target
        self.fold = fold
        deviceFrames = Int(CA.uint32(id, kAudioDevicePropertyBufferFrameSize))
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
        engineScratch = .allocate(capacity: channels * Self.maxFrames)
        engineScratch.initialize(repeating: 0, count: channels * Self.maxFrames)
        deviceScratch = .allocate(capacity: channels * Self.maxFrames)
        deviceScratch.initialize(repeating: 0, count: channels * Self.maxFrames)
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
            engineChannels.deallocate()
            slots.deallocate()
            engineScratch.deallocate()
            deviceScratch.deallocate()
            return nil
        }
        bridgeIn = input
        bridgeOut = output
        self.stats = stats
    }

    /// Engine's audio thread: the engine's outputs of this cycle into the bridge.
    func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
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

    /// Starts the interface's IOProc (setup queue).
    func start() throws {
        let channels = channels
        let width = carried
        let slots = slots
        let scratch = deviceScratch
        let bridge = bridgeOut
        let secondsPerTick = secondsPerTick
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, _, _, outOutput, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(outOutput)
            var frames = 0
            if let first = buffers.first, first.mNumberChannels > 0 {
                frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
            }
            frames = min(frames, InterfaceStream.maxFrames)
            guard frames > 0 else { return }
            mc_bridge_read(bridge, scratch, frames, width, Double(mach_absolute_time()) * secondsPerTick)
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

    /// Stops the IOProc (setup queue; may block on Core Audio).
    func stop() {
        guard let procID else { return }
        AudioDeviceStop(deviceID, procID)
        AudioDeviceDestroyIOProcID(deviceID, procID)
        self.procID = nil
    }

    /// Fill (engine frames), overruns, underruns, drift correction (ppm); zeros once freed.
    func status() -> (fill: UInt64, overruns: UInt64, underruns: UInt64, ppm: Int64) {
        guard stats != nil else { return (0, 0, 0, 0) }
        var fill: UInt64 = 0, overruns: UInt64 = 0, underruns: UInt64 = 0, ppm: Int64 = 0
        mc_bridge_stats(stats, &fill, &overruns, &underruns, &ppm)
        return (fill, overruns, underruns, ppm)
    }

    /// After `stop()` and after the engine's I/O stopped: nothing uses it any more.
    func free() {
        mc_bridge_free(bridgeIn, bridgeOut, stats)
        bridgeIn = nil
        bridgeOut = nil
        stats = nil
        engineChannels.deallocate()
        slots.deallocate()
        engineScratch.deallocate()
        deviceScratch.deallocate()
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
    static func target(for combination: InterfaceCombination, engineRate: Double, engineFrames: Int) -> Int {
        // (None there: the stand-in's. At least 512 frames: an interface coming back later –
        // a Bluetooth speaker's buffer is large – gets the same fill. Low latency chosen: no
        // such floor, 1 ms for jitter instead of 4.)
        let low = Stored.defaults.bool(forKey: Keys.ownStreamsLowLatency)
        var largest = low ? 0.0 : 512.0
        for uid in combination.presentUIDs.isEmpty ? StereoRouter.standIn().map { [$0] } ?? [] : combination.presentUIDs {
            guard let id = CA.deviceID(forUID: uid), let rate = CA.double(id, kAudioDevicePropertyNominalSampleRate), rate > 0 else { continue }
            let frames = Double(max(CA.uint32(id, kAudioDevicePropertyBufferFrameSize), 64))
            largest = max(largest, frames * engineRate / rate)
        }
        return Int(Double(engineFrames) + largest + 384 + engineRate * (low ? 0.001 : 0.004))
    }

    /// The stand-in's stream (`StereoRouter.standIn`): all engine outputs onto it in turn.
    static func standIn(engineRate: Double, target: Int) -> InterfaceStream? {
        StereoRouter.standIn().flatMap { InterfaceStream(uid: $0, engineChannels: [], engineRate: engineRate, target: target, fold: true) }
    }

    /// The stream of one interface of the combination, with the engine outputs the combination
    /// puts on its channels (nil: not there).
    static func make(uid: String, combination: InterfaceCombination, engineRate: Double, target: Int) -> InterfaceStream? {
        guard let id = CA.deviceID(forUID: uid) else { return nil }
        var map = [Int](repeating: -1, count: CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput))
        for (engine, channel) in combination.channels(inputs: false).enumerated() where channel.device == uid {
            if let index = channel.index, index < map.count, engine < StereoRouter.maxChannels {
                map[index] = engine
            }
        }
        return InterfaceStream(uid: uid, engineChannels: map, engineRate: engineRate, target: target)
    }
}

/// The streams the engine feeds (docs/OWN_AGGREGATE.md, phase 3: interfaces come and go
/// without the engine restarting). A fixed table the engine's audio thread reads every cycle
/// without a lock; the setup queue fills and empties its slots (one pointer each), and holds
/// each stream until the audio thread can't be using it any more.
final class StreamTable: @unchecked Sendable {
    static let capacity = 32
    private let slots = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: capacity)
    /// For the other threads (the audio thread doesn't take it).
    private let lock = NSLock()

    init() {
        slots.initialize(repeating: nil, count: Self.capacity)
    }

    deinit {
        _ = takeAll()
        slots.deallocate()
    }

    /// Engine's audio thread: this cycle's outputs into every stream.
    func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
        for i in 0 ..< Self.capacity {
            if let stream = slots[i] {
                Unmanaged<InterfaceStream>.fromOpaque(stream).takeUnretainedValue().push(outputs, count: count, frames: frames, hostTime: hostTime)
            }
        }
    }

    /// The streams now, in their order (any thread but the audio one).
    var streams: [InterfaceStream] {
        lock.withLock {
            (0 ..< Self.capacity).compactMap { slots[$0].map { Unmanaged<InterfaceStream>.fromOpaque($0).takeUnretainedValue() } }
        }
    }

    /// Setup queue: the engine feeds it from its next cycle on (false: the table is full).
    @discardableResult
    func insert(_ stream: InterfaceStream) -> Bool {
        lock.withLock {
            guard let free = (0 ..< Self.capacity).first(where: { slots[$0] == nil }) else { return false }
            slots[free] = Unmanaged.passRetained(stream).toOpaque()
            return true
        }
    }

    /// Setup queue: takes streams out; once `settle` has let a cycle or two pass, they are the
    /// caller's to stop and free.
    func remove(_ remove: [InterfaceStream]) -> [InterfaceStream] {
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

    func takeAll() -> [InterfaceStream] {
        remove(streams)
    }

    /// Setup queue: waits until the audio thread has let go of what was just taken out (it reads
    /// a slot once per cycle; cycles are far below 100 ms).
    static func settle() {
        usleep(100_000)
    }
}
