import AudioToolbox
import CoreAudio
import Foundation
import MultiStereoCore

/// Captures the stereo mix of all apps via a Core Audio process tap and writes it
/// to any number of channels of an output device (e.g. 1/2 and 3/4).
///
/// How it works:
///  1. Global stereo tap over all processes (except ourselves). The original output is muted
///     (`mutedWhenTapped`) so nothing plays twice or delayed on 1/2.
///  2. Private aggregate device = target audio interface + tap. The tap shows up as its input.
///  3. An IOProc on the aggregate copies L/R from the tap to every routed output channel.
final class StereoRouter {
    static let aggregateUIDPrefix = "de.multistereo.aggregate."

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "de.multistereo.io", qos: .userInteractive)

    // Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    private let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    private let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    static let maxChannels = 128

    /// Per-channel EQ (applied after routing and volume).
    let eq = EQBank(channelCount: StereoRouter.maxChannels)

    /// Sample rate of the running device (48 kHz until started).
    private(set) var sampleRate: Double = 48_000
    /// Called on the main thread when the device's sample rate changes while running.
    var onSampleRateChange: ((Double) -> Void)?

    private(set) var isRunning = false

    init() {
        gainsPtr.initialize(repeating: 1, count: Self.maxChannels)
        routesPtr.initialize(repeating: ChannelSource.off.rawValue, count: Self.maxChannels)
    }

    deinit {
        stop()
        gainsPtr.deallocate()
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
        do {
            try createTap()
            try createAggregate(outputDeviceUID: outputDeviceUID)
            readSampleRate()
            observeSampleRate()
            try startIO()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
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
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "MultiStereo Tap"
        description.isPrivate = true
        // Mute the apps' original output while we are tapping –
        // we play the signal ourselves (on all routed channels).
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), String(localized: "Create process tap"))
        tapID = id
    }

    private func createAggregate(outputDeviceUID: String) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MultiStereo",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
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
        let eq = self.eq

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            Self.render(input: input, output: output, routes: routesPtr, gains: gainsPtr, eq: eq)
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

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               routes: UnsafeMutablePointer<UInt8>,
                               gains: UnsafeMutablePointer<Float>,
                               eq: EQBank) {
        eq.syncFromMainThread()

        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }

        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels)
        let left = indices.flatMap { channel(input, $0.left) }
        let right = indices.flatMap { channel(input, $0.right) }

        var flat = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            defer { flat += channels }
            guard let raw = buffer.mData, channels > 0 else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let dst = raw.assumingMemoryBound(to: Float.self)
            Mixer.render(output: dst,
                         channels: channels, frames: frames, firstChannel: flat,
                         left: left, right: right,
                         routes: routes, gains: gains, routeCount: maxChannels)
            for c in 0..<channels {
                eq.process(channel: flat + c, data: dst + c, stride: channels, frames: frames)
            }
        }
    }
}
