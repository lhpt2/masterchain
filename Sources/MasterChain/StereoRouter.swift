import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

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

    // Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    private let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    private let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    /// Per pair: the pair it follows (an aux output fed after that pair's effect chain), or -1.
    private let followsPtr = UnsafeMutablePointer<Int16>.allocate(capacity: StereoRouter.maxChannels / 2)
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
    /// Called on the main thread when the tap and aggregate device should be built anew: the
    /// interface's or the tap's format changed (e.g. the sample rate macOS sets shortly after
    /// login), or the audio thread keeps missing its deadlines right after starting. The
    /// device as it was set up then no longer matches; a restart sets it up as it is now.
    var onRestartNeeded: ((String) -> Void)?

    private(set) var isRunning = false

    /// The shared engine (Rust), if the Rust foundation is on: routing, aux outputs and volume;
    /// it calls the pairs' Swift effect chains. Made and freed only while no I/O runs.
    private var rustEngine: OpaquePointer?
    // Its channel descriptions per I/O cycle, allocated once (nothing is allocated on the
    // audio thread).
    private let rustInputs = UnsafeMutablePointer<McInput>.allocate(capacity: StereoRouter.maxChannels)
    private let rustOutputs = UnsafeMutablePointer<McOutput>.allocate(capacity: StereoRouter.maxChannels)

    /// The shared engine's callback into a pair's effect chain (context: the EffectEngine).
    private static let rustChain: McPairChain = { context, pair, left, right, frames in
        guard let context, let left, let right else { return }
        Unmanaged<EffectEngine>.fromOpaque(context)._withUnsafeGuaranteedRef {
            $0.processPair(pair: pair, left: left, right: right, frames: frames)
        }
    }

    init() {
        gainsPtr.initialize(repeating: 1, count: Self.maxChannels)
        unityGains.initialize(repeating: 1, count: Self.maxChannels)
        tapChannelsPtr.initialize(to: 2)
        routesPtr.initialize(repeating: ChannelSource.off.rawValue, count: Self.maxChannels)
        followsPtr.initialize(repeating: -1, count: Self.maxChannels / 2)
    }

    deinit {
        stop()
        gainsPtr.deallocate()
        unityGains.deallocate()
        tapChannelsPtr.deallocate()
        routesPtr.deallocate()
        followsPtr.deallocate()
        rustInputs.deallocate()
        rustOutputs.deallocate()
    }

    /// The live settings to the shared engine, if it runs.
    private func pushToRustEngine() {
        guard let rustEngine else { return }
        mc_engine_set_routes(rustEngine, routesPtr, Self.maxChannels)
        mc_engine_set_follows(rustEngine, followsPtr, Self.maxChannels / 2)
        mc_engine_set_gains(rustEngine, gainsPtr, Self.maxChannels)
    }

    /// Linear gain per output channel (can be changed live). Channels without an entry play at 1.
    func setChannelGains(_ gains: [Float]) {
        for i in 0..<Self.maxChannels {
            gainsPtr[i] = i < gains.count ? max(0, min(gains[i], 2)) : 1
        }
        pushToRustEngine()
    }

    /// Routing per output channel (can be changed live). Channels without an entry stay silent.
    func setRoutes(_ routes: [ChannelSource]) {
        for i in 0..<Self.maxChannels {
            routesPtr[i] = i < routes.count ? routes[i].rawValue : ChannelSource.off.rawValue
        }
        pushToRustEngine()
    }

    /// Which pair each pair follows (`nil`: none). Can be changed live.
    func setFollows(_ follows: [Int?]) {
        for i in 0..<Self.maxChannels / 2 {
            followsPtr[i] = i < follows.count ? Int16(follows[i] ?? -1) : -1
        }
        pushToRustEngine()
    }

    /// `captureUID`: the device whose output is captured; `nil` for the system output.
    func start(outputDeviceUID: String, captureUID: String? = nil) throws {
        stop()
        // Core Audio tears a destroyed aggregate device down in the background; one created
        // right after it with the same sub-devices (e.g. interface + BlackHole) can stay
        // silent. So after a recent stop, wait a moment (at most half a second).
        if let lastStop {
            let wait = 0.5 - Date().timeIntervalSince(lastStop)
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        do {
            try createTap(deviceUID: captureUID ?? CA.defaultOutputDeviceUID())
            capturedUID = captureUID ?? CA.defaultOutputDeviceUID()
            try createAggregate(outputDeviceUID: outputDeviceUID)
            readSampleRate()
            effects.setSampleRate(sampleRate)
            observeSampleRate()
            if RustFoundation.isEnabled {
                let channels = min(CA.channelCount(aggregateID, scope: kAudioObjectPropertyScopeOutput), Self.maxChannels)
                rustEngine = mc_engine_new(channels, Self.rustChain, Unmanaged.passUnretained(effects).toOpaque())
                pushToRustEngine()
            }
            try startIO()
            observeFormatChanges(outputDeviceUID: outputDeviceUID)
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    /// When an aggregate device was last destroyed (see `start`).
    private var lastStop: Date?

    func stop() {
        removeListeners()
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
        // The I/O has stopped: nothing uses the shared engine any more.
        if let rustEngine { mc_engine_free(rustEngine) }
        rustEngine = nil

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: - Setup

    private var tapUUID = UUID()

    /// The device whose output is captured (for watching its format).
    private var capturedUID: String?

    private func createTap(deviceUID: String?) throws {
        let exclude = CA.processObject(for: getpid()).map { [$0] } ?? []
        let description: CATapDescription
        if let outputUID = deviceUID {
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
        let followsPtr = self.followsPtr
        let effects = self.effects
        let unityGains = self.unityGains
        let tapChannelsPtr = self.tapChannelsPtr
        let rustEngine = self.rustEngine
        let rustInputs = self.rustInputs
        let rustOutputs = self.rustOutputs

        var procID: AudioDeviceIOProcID?
        // No dispatch queue: the block then runs on Core Audio's own real-time I/O thread. On a
        // queue it would wait for an ordinary thread, which misses deadlines when the Mac is
        // busy (e.g. right after login).
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            if let rustEngine {
                Self.renderShared(engine: rustEngine, input: input, output: output, tapChannels: tapChannelsPtr.pointee,
                                  effects: effects, inputs: rustInputs, outputs: rustOutputs)
            } else {
                Self.render(input: input, output: output, tapChannels: tapChannelsPtr.pointee, routes: routesPtr, follows: followsPtr,
                            gains: gainsPtr, unityGains: unityGains, effects: effects)
            }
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

    // MARK: - Format changes and overloads

    /// Property listeners added by `observeFormatChanges`, removed again in `stop()`. The ones
    /// on the interface must be: unlike the tap and aggregate, it outlives a stop.
    private var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    /// When the audio thread missed its deadline, during the first minute after a start.
    private var overloads: [Date] = []
    private var startedAt = Date()

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ handler: @escaping () -> Void) {
        var address = CA.address(selector, scope: scope)
        guard object != kAudioObjectUnknown, AudioObjectHasProperty(object, &address) else { return }
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
            listeners.append((object, address, block))
        }
    }

    private func removeListeners() {
        for listener in listeners {
            var address = listener.address
            AudioObjectRemovePropertyListenerBlock(listener.object, &address, .main, listener.block)
        }
        listeners.removeAll()
    }

    /// Watches what the tap and aggregate device were built for: the interfaces' sample rate
    /// and channels, and the tap's format. Also watches for overloads right after starting.
    private func observeFormatChanges(outputDeviceUID: String) {
        startedAt = Date()
        overloads.removeAll()
        let aggregate = aggregateID
        let restart: (String) -> Void = { [weak self] reason in
            guard let self, self.aggregateID == aggregate else { return }
            self.onRestartNeeded?(reason)
        }
        let interfaces = CA.aggregateSubDevices(ofUID: outputDeviceUID)?.uids ?? [outputDeviceUID]
        var watched = Set(interfaces)
        if let captured = capturedUID { watched.insert(captured) } // the tapped one
        for uid in watched {
            guard let device = CA.deviceID(forUID: uid) else { continue }
            let rate = CA.double(device, kAudioDevicePropertyNominalSampleRate)
            listen(device, kAudioDevicePropertyNominalSampleRate) {
                if CA.double(device, kAudioDevicePropertyNominalSampleRate) != rate { restart("sample rate of \(uid)") }
            }
            let channels = CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput)
            listen(device, kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput) {
                if CA.channelCount(device, scope: kAudioObjectPropertyScopeOutput) != channels { restart("channels of \(uid)") }
            }
        }
        let tap = tapID
        let tapChannels = tapChannelsPtr.pointee
        listen(tap, kAudioTapPropertyFormat) {
            if (CA.tapChannelCount(tap) ?? tapChannels) != tapChannels { restart("tap format") }
        }
        // Repeated overloads in the first minute: the device wasn't settled yet when it was set
        // up (typically at login). Later ones are left alone (a busy Mac, not a setup problem).
        listen(aggregate, kAudioDeviceProcessorOverload) { [weak self] in
            guard let self, Date().timeIntervalSince(self.startedAt) < 60 else { return }
            let now = Date()
            self.overloads = self.overloads.filter { now.timeIntervalSince($0) < 10 } + [now]
            if self.overloads.count >= 3 {
                self.overloads.removeAll()
                restart("overloads")
            }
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

    /// Copies one channel's samples into another (aux outputs).
    @inline(__always)
    private static func copy(_ source: (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int),
                             to target: (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)) {
        let frames = min(source.frames, target.frames)
        for f in 0..<frames { target.data[f * target.stride] = source.data[f * source.stride] }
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

    /// One I/O cycle through the shared engine: it gets the channels where Core Audio has them.
    private static func renderShared(engine: OpaquePointer,
                                     input: UnsafeMutableAudioBufferListPointer,
                                     output: UnsafeMutableAudioBufferListPointer,
                                     tapChannels: Int,
                                     effects: EffectEngine,
                                     inputs: UnsafeMutablePointer<McInput>,
                                     outputs: UnsafeMutablePointer<McOutput>) {
        effects.sync()

        func described(_ channel: SourceChannel?) -> McInput {
            guard let channel else { return McInput(data: nil, stride: 1, frames: 0) }
            return McInput(data: channel.data, stride: channel.stride, frames: channel.frames)
        }

        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }
        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels, tapChannels: tapChannels)
        let left = described(indices.flatMap { Self.channel(input, $0.left) })
        let right = described(indices.flatMap { Self.channel(input, $0.right) })
        let deviceInputs = min(Mixer.deviceInputCount(totalInputChannels: inputChannels, tapChannels: tapChannels), maxChannels)
        for i in 0..<deviceInputs { inputs[i] = described(Self.channel(input, i)) }

        var outputChannels = 0
        for buffer in output { outputChannels += Int(buffer.mNumberChannels) }
        let count = min(outputChannels, maxChannels)
        var frames = 0
        for c in 0..<count {
            if let channel = outputChannel(output, c) {
                outputs[c] = McOutput(data: channel.data, stride: channel.stride, frames: channel.frames)
                frames = max(frames, channel.frames)
            } else {
                outputs[c] = McOutput(data: nil, stride: 1, frames: 0)
            }
        }
        mc_engine_process(engine, left, right, inputs, deviceInputs, outputs, count, frames)
    }

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               tapChannels: Int,
                               routes: UnsafeMutablePointer<UInt8>,
                               follows: UnsafeMutablePointer<Int16>,
                               gains: UnsafeMutablePointer<Float>,
                               unityGains: UnsafeMutablePointer<Float>,
                               effects: EffectEngine) {
        effects.sync()

        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }

        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels, tapChannels: tapChannels)
        let left = indices.flatMap { Self.channel(input, $0.left) }
        let right = indices.flatMap { Self.channel(input, $0.right) }
        // The interface's own inputs (before the tap's channels), for routes to an input.
        let deviceInputs = Mixer.deviceInputCount(totalInputChannels: inputChannels, tapChannels: tapChannels)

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
                         routes: routes, gains: unityGains, routeCount: maxChannels,
                         input: { $0 < deviceInputs ? Self.channel(input, $0) : nil })
        }

        // 2. Effect chain per pair (pairs that follow another have none).
        let channelLimit = min(outputChannels, maxChannels)
        let pairLimit = (channelLimit + 1) / 2
        var pair = 0
        while pair < pairLimit {
            defer { pair += 1 }
            guard follows[pair] < 0, effects.hasChain(pair: pair) else { continue }
            let lIndex = pair * 2
            let rIndex = lIndex + 1
            guard let l = outputChannel(output, lIndex) else { continue }
            let r = rIndex < channelLimit ? outputChannel(output, rIndex) : nil
            let frames = min(l.frames, r?.frames ?? l.frames)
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
                for f in 0..<n { l.data[(start + f) * l.stride] = scratchL[f] }
                if let r {
                    for f in 0..<n { r.data[(start + f) * r.stride] = scratchR[f] }
                }
                start += n
            }
        }

        // 3. Aux outputs: a pair that follows another gets that pair's signal after its chain
        //    (before its volume).
        pair = 0
        while pair < pairLimit {
            defer { pair += 1 }
            let leader = Int(follows[pair])
            guard leader >= 0, leader < pairLimit, leader != pair, follows[leader] < 0,
                  let sourceL = outputChannel(output, leader * 2) else { continue }
            let sourceR = leader * 2 + 1 < channelLimit ? outputChannel(output, leader * 2 + 1) : nil
            if let target = outputChannel(output, pair * 2) { copy(sourceL, to: target) }
            if pair * 2 + 1 < channelLimit, let target = outputChannel(output, pair * 2 + 1) {
                copy(sourceR ?? sourceL, to: target)
            }
        }

        // 4. Volume.
        var channel = 0
        while channel < channelLimit {
            defer { channel += 1 }
            let gain = gains[channel]
            guard gain != 1, let c = outputChannel(output, channel) else { continue }
            for f in 0..<c.frames { c.data[f * c.stride] *= gain }
        }
    }
}
