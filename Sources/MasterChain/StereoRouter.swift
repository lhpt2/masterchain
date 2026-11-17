import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore

/// Captures the stereo mix of all apps via a Core Audio process tap and writes it
/// to any number of channels of an output device (e.g. 1/2 and 3/4).
///
/// How it works:
///  1. Global stereo tap over all processes (except ourselves). The original output is muted
///     (`mutedWhenTapped`) so nothing plays twice or delayed on 1/2.
///  2. Private aggregate device = target audio interface + tap. The tap shows up as its input.
///  3. An IOProc on the aggregate copies L/R from the tap to every routed output channel.
final class StereoRouter {
    static let aggregateUIDPrefix = "de.masterchain.aggregate."

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "de.masterchain.io", qos: .userInteractive)

    // Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    private let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    private let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    /// Number of channels the tap delivers (L/R are its first two).
    private let tapChannelsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    static let maxChannels = 128

    /// Effect chain per output pair (runs after routing, before volume).
    let effects = EffectEngine()
    /// Unity gains for the mixer; volume is applied after the effect chains.
    private let unityGains = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)

    /// Sample rate of the running device (48 kHz until started).
    private(set) var sampleRate: Double = 48_000
    /// Called on the main thread when the device's sample rate changes while running.
    var onSampleRateChange: ((Double) -> Void)?

    private(set) var isRunning = false

    init() {
        gainsPtr.initialize(repeating: 1, count: Self.maxChannels)
        unityGains.initialize(repeating: 1, count: Self.maxChannels)
        tapChannelsPtr.initialize(to: 2)
        routesPtr.initialize(repeating: ChannelSource.off.rawValue, count: Self.maxChannels)
    }

    deinit {
        stop()
        gainsPtr.deallocate()
        unityGains.deallocate()
        tapChannelsPtr.deallocate()
        routesPtr.deallocate()
    }

    /// Linear gain per output channel (can be changed live). Channels without an entry play at 1.
    func setChannelGains(_ gains: [Float]) {
        for i in 0..<Self.maxChannels {
            gainsPtr[i] = i < gains.count ? max(0, min(gains[i], 2)) : 1
        }
    }

    /// Routing per output channel (can be changed live). Channels without an entry stay silent.
    func setRoutes(_ routes: [ChannelSource]) {
        for i in 0..<Self.maxChannels {
            routesPtr[i] = i < routes.count ? routes[i].rawValue : ChannelSource.off.rawValue
        }
    }

    func start(outputDeviceUID: String) throws {
        stop()
        // Core Audio tears a destroyed aggregate device down in the background; one created
        // right after it with the same sub-devices (e.g. interface + BlackHole) can stay
        // silent. So after a recent stop, wait a moment (at most half a second).
        if let lastStop {
            let wait = 0.5 - Date().timeIntervalSince(lastStop)
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        do {
            try createTap()
            try createAggregate(outputDeviceUID: outputDeviceUID)
            readSampleRate()
            effects.setSampleRate(sampleRate)
            observeSampleRate()
            try startIO()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    /// When an aggregate device was last destroyed (see `start`).
    private var lastStop: Date?

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            lastStop = Date()
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: - Setup

    private var tapUUID = UUID()

    private func createTap() throws {
        let exclude = CA.processObject(for: getpid()).map { [$0] } ?? []
        let description: CATapDescription
        if let outputUID = CA.defaultOutputDeviceUID() {
            // Tap the system output device's first stream as it is. A stereo mixdown would
            // average a multichannel device's channels – on a 4-channel interface (apps playing
            // on 1/2, 3/4 empty) that halves the level (-6 dB).
            description = CATapDescription(excludingProcesses: exclude, deviceUID: outputUID, stream: 0)
        } else {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        }
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "MasterChain Tap"
        description.isPrivate = true
        // Mute the apps' original output while we are tapping –
        // we play the signal ourselves (on all routed channels).
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), String(localized: "Create process tap"))
        tapID = id
        tapChannelsPtr.pointee = CA.tapChannelCount(id) ?? 2
    }

    private func createAggregate(outputDeviceUID: String) throws {
        // An aggregate device can't contain another one: if the chosen device is an aggregate
        // (e.g. interface + BlackHole), use its sub-devices directly, in the same order (so the
        // channels stay the same), with its clock device as main and drift compensation for
        // the others.
        let subDevices: [[String: Any]]
        let main: String
        if let aggregate = CA.aggregateSubDevices(ofUID: outputDeviceUID) {
            main = aggregate.main
            subDevices = aggregate.uids.map { uid in
                [kAudioSubDeviceUIDKey: uid, kAudioSubDeviceDriftCompensationKey: uid != aggregate.main]
            }
        } else {
            main = outputDeviceUID
            subDevices = [[kAudioSubDeviceUIDKey: outputDeviceUID]]
        }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MasterChain",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: main,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                ]
            ],
        ]

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), String(localized: "Create aggregate device"))
        aggregateID = id
    }

    private func startIO() throws {
        let gainsPtr = self.gainsPtr
        let routesPtr = self.routesPtr
        let effects = self.effects
        let unityGains = self.unityGains
        let tapChannelsPtr = self.tapChannelsPtr

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            Self.render(input: input, output: output, tapChannels: tapChannelsPtr.pointee, routes: routesPtr,
                        gains: gainsPtr, unityGains: unityGains, effects: effects)
        }, String(localized: "Create IOProc"))
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), String(localized: "Start audio"))
    }

    // MARK: - Sample rate

    private func readSampleRate() {
        if let rate = CA.double(aggregateID, kAudioDevicePropertyNominalSampleRate), rate > 0 {
            sampleRate = rate
        }
    }

    private func observeSampleRate() {
        var addr = CA.address(kAudioDevicePropertyNominalSampleRate)
        let device = aggregateID
        // The listener goes away with the aggregate device when it is destroyed in `stop()`.
        AudioObjectAddPropertyListenerBlock(device, &addr, .main) { [weak self] _, _ in
            guard let self, self.aggregateID == device else { return }
            self.readSampleRate()
            self.effects.setSampleRate(self.sampleRate)
            self.onSampleRateChange?(self.sampleRate)
        }
    }

    // MARK: - Real-time rendering

    /// Returns pointer + stride for a channel, counted across all buffers.
    @inline(__always)
    private static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int) -> SourceChannel? {
        var base = 0
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if flatIndex < base + channels {
                guard let data = buffer.mData, channels > 0 else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let ptr = UnsafePointer(data.assumingMemoryBound(to: Float.self)) + (flatIndex - base)
                return SourceChannel(data: ptr, stride: channels, frames: frames)
            }
            base += channels
        }
        return nil
    }

    /// Mutable pointer + stride for an output channel, counted across all buffers.
    @inline(__always)
    private static func outputChannel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int)
        -> (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
        var base = 0
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if flatIndex < base + channels {
                guard let data = buffer.mData, channels > 0 else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                return (data.assumingMemoryBound(to: Float.self) + (flatIndex - base), channels, frames)
            }
            base += channels
        }
        return nil
    }

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               tapChannels: Int,
                               routes: UnsafeMutablePointer<UInt8>,
                               gains: UnsafeMutablePointer<Float>,
                               unityGains: UnsafeMutablePointer<Float>,
                               effects: EffectEngine) {
        effects.sync()

        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }

        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels, tapChannels: tapChannels)
        let left = indices.flatMap { channel(input, $0.left) }
        let right = indices.flatMap { channel(input, $0.right) }

        // 1. Routing (at unity gain).
        var outputChannels = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            defer { outputChannels += channels }
            guard let raw = buffer.mData, channels > 0 else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            Mixer.render(output: raw.assumingMemoryBound(to: Float.self),
                         channels: channels, frames: frames, firstChannel: outputChannels,
                         left: left, right: right,
                         routes: routes, gains: unityGains, routeCount: maxChannels)
        }

        // 2. Effect chain per pair, 3. volume.
        let channelLimit = min(outputChannels, maxChannels)
        var pair = 0
        while pair * 2 < channelLimit {
            defer { pair += 1 }
            let lIndex = pair * 2
            let rIndex = lIndex + 1
            guard let l = outputChannel(output, lIndex) else { continue }
            let r = rIndex < channelLimit ? outputChannel(output, rIndex) : nil
            let gainL = gains[lIndex]
            let gainR = rIndex < maxChannels ? gains[rIndex] : 0
            let frames = min(l.frames, r?.frames ?? l.frames)

            if effects.hasChain(pair: pair) {
                let scratchL = effects.scratchL
                let scratchR = effects.scratchR
                var start = 0
                while start < frames {
                    let n = min(EffectEngine.maxFrames, frames - start)
                    for f in 0..<n {
                        scratchL[f] = l.data[(start + f) * l.stride]
                        scratchR[f] = r.map { $0.data[(start + f) * $0.stride] } ?? 0
                    }
                    effects.processScratch(pair: pair, frames: n)
                    for f in 0..<n {
                        l.data[(start + f) * l.stride] = scratchL[f] * gainL
                    }
                    if let r {
                        for f in 0..<n { r.data[(start + f) * r.stride] = scratchR[f] * gainR }
                    }
                    start += n
                }
            } else {
                if gainL != 1 { for f in 0..<l.frames { l.data[f * l.stride] *= gainL } }
                if let r, gainR != 1 { for f in 0..<r.frames { r.data[f * r.stride] *= gainR } }
            }
        }
    }
}
