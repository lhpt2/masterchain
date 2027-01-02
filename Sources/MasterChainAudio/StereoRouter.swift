import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

/// Captures the stereo mix of all apps via a Core Audio process tap and writes it
/// to any number of channels of an output device (e.g. 1/2 and 3/4).
///
/// How it works:
///  1. Global stereo tap over all processes (except ourselves). The original output is muted
///     (`mutedWhenTapped`) so nothing plays twice or delayed on 1/2.
///  2. Private aggregate device = target audio interface + tap. The tap shows up as its input.
///  3. An IOProc on the aggregate hands the tap (and the device's inputs) to the shared engine
///     (Rust), which routes, runs the effect chains and writes every output channel.
///
/// Input mixes: every application a mix takes gets a stereo tap of its own (its processes,
/// helpers included), also in the aggregate; the main tap leaves these processes out, and
/// their original output is muted – they play only through their mixes. When applications
/// start or quit, the taps follow (their process lists are changed live).
package final class StereoRouter {
    package static let aggregateUIDPrefix = "de.masterchain.aggregate."

    package var tapID = AudioObjectID(kAudioObjectUnknown)
    package var aggregateID = AudioObjectID(kAudioObjectUnknown)
    package var ioProcID: AudioDeviceIOProcID?
    /// Where the engine's outputs play (set up with the aggregate, on the setup queue).
    package var output: AudioOutput = AggregateOutput()

    /// Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    package let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    package let postGainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    package let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    /// Number of channels the tap delivers (L/R are its first two).
    package let tapChannelsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    package static let maxChannels = 128
    /// Most applications captured on their own (the engine's limit).
    package static let maxApps = Int(MC_MAX_APPS)
    package static let maxAppChannels = Int(MC_MAX_APP_CHANNELS)

    /// Audio thread: how many captures the engine knows (`capturedApps`), how many channels
    /// their taps have in the aggregate (after the main tap's), and per capture the first of
    /// its channels among them (-1: no tap) and how many it has (1: mono, both sides).
    package let appCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    package let appTapCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    package let appTapSlotsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    package let appTapWidthsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    /// The interface's own input channels in the aggregate (they come first): where the taps'
    /// channels start, also while captures are added or removed live.
    package let deviceInputsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// MasterChain's combination of interfaces: per channel the aggregate's channel, -1 for a
    /// missing interface's placeholder (outputs, then inputs); the counts (0: no map).
    package let channelMaps = ChannelMaps()
    /// Delay compensation per output (Settings → Audio), after the engine.
    package let outputDelays = OutputDelays()
    package let rustApps = UnsafeMutablePointer<McInput>.allocate(capacity: StereoRouter.maxApps * StereoRouter.maxAppChannels)

    /// What the input mixes capture on their own, by `MixSource.Kind.key`: applications
    /// ("app:…") and what plays to a device ("device:…", e.g. a browser tab sent to a
    /// MasterChain device); their index is the engine's application index. Changing them takes
    /// a restart (`setCapturedApps`).
    package var capturedApps: [String] = []
    /// Per capture: its tap (unknown: none could be made, e.g. not running when started), the
    /// process objects it taps (applications) and its channels.
    package var appTaps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)] = []

    /// The bundle ID of an application capture ("app:…": muted elsewhere, plays through its
    /// mixes).
    package static func captureApp(_ key: String) -> String? {
        key.hasPrefix("app:") ? String(key.dropFirst(4)) : nil
    }

    /// The processes the captures take away from the main tap.
    package var mutedCaptureProcesses: [[AudioObjectID]] {
        // Not the dormant taps (no capture: an empty key).
        zip(capturedApps, appTaps).filter { !$0.0.isEmpty }.map(\.1.processes)
    }

    package static func captureDevice(_ key: String) -> String? {
        key.hasPrefix("device:") ? String(key.dropFirst(7)) : nil
    }

    /// The processes the main tap leaves out (ourselves and the captured applications).
    package var mainTapExcluded: [AudioObjectID] = []
    /// The input mixes, for the engine (index = mix).
    package var mixes: [InputMix] = []
    /// The routing per output channel, as set (`pushRoutes` hands it to the engine).
    package var routes: [ChannelSource] = []

    /// Effect chain per output pair (runs after routing, before volume).
    package let effects = EffectEngine()

    /// Sample rate of the running device (48 kHz until started).
    package var sampleRate: Double = 48000
    /// Called on the main thread when the device's sample rate changes while running.
    package var onSampleRateChange: ((Double) -> Void)?
    /// Called on the main thread when the tap and aggregate device should be built anew: the
    /// interface's or the tap's format changed (e.g. the sample rate macOS sets shortly after
    /// login), or the audio thread keeps missing its deadlines right after starting. The
    /// device as it was set up then no longer matches; a restart sets it up as it is now.
    package var onRestartNeeded: ((String) -> Void)?
    /// Own streams: a stream was made anew on its own (an interface's rate, buffer or channels).
    package var onStreamsChanged: (@MainActor () -> Void)?
    /// The captures' channels as their taps have them (by `MixSource.Kind.key`), once laid out
    /// (main thread).
    package var onCaptureChannels: (([String: Int]) -> Void)?

    package var isRunning = false

    /// The shared engine (Rust, as on Linux): routing, effect chains, volume.
    /// Made and freed only while no I/O runs.
    package var rustEngine: OpaquePointer?
    // Its channel descriptions per I/O cycle, allocated once (nothing is allocated on the
    // audio thread).
    package let rustInputs = UnsafeMutablePointer<McInput>.allocate(capacity: StereoRouter.maxChannels)
    package let rustOutputs = UnsafeMutablePointer<McOutput>.allocate(capacity: StereoRouter.maxChannels)

    package init() {
        gainsPtr.initialize(repeating: 1, count: Self.maxChannels)
        postGainsPtr.initialize(repeating: 1, count: Self.maxChannels)
        tapChannelsPtr.initialize(to: 2)
        appCountPtr.initialize(to: 0)
        appTapCountPtr.initialize(to: 0)
        appTapSlotsPtr.initialize(repeating: -1, count: Self.maxApps)
        appTapWidthsPtr.initialize(repeating: 0, count: Self.maxApps)
        deviceInputsPtr.initialize(to: 0)
        routesPtr.initialize(repeating: ChannelSource.off.rawValue, count: Self.maxChannels)
    }

    deinit {
        stop(waiting: true)
        ioEnabledPtr.deallocate()
        perfPtr.deallocate()
        gainsPtr.deallocate()
        postGainsPtr.deallocate()
        tapChannelsPtr.deallocate()
        routesPtr.deallocate()
        rustInputs.deallocate()
        rustOutputs.deallocate()
        appCountPtr.deallocate()
        appTapCountPtr.deallocate()
        appTapSlotsPtr.deallocate()
        appTapWidthsPtr.deallocate()
        deviceInputsPtr.deallocate()
        rustApps.deallocate()
        channelMaps.free()
        outputDelays.free()
    }

    /// The live settings to the shared engine, if it runs.
    package func pushToRustEngine() {
        guard let rustEngine else { return }
        mc_engine_set_gains(rustEngine, gainsPtr, Self.maxChannels)
        mc_engine_set_post_gains(rustEngine, postGainsPtr, Self.maxChannels)
        mc_engine_set_mono_pairs(rustEngine, monoPairs)
        mc_engine_set_mono_outputs(rustEngine, monoOutputs)
        mc_engine_set_limits(rustEngine, limits, limits.count)
        mc_engine_set_source_detail(rustEngine, sourceDetail)
        mc_engine_set_limit_after_post(rustEngine, limiterAfterPost)
        mc_engine_set_safety_limit(rustEngine, safetyLimit)
        pushMixes()
    }

    /// The input mixes and their sources to the engine (all its places: unused ones off). Mix m
    /// is the engine's mix m (its first lane, which its chains, meters and the routing know);
    /// a mix of more lanes (`InputMix.lanes`) gets the others after all mixes' first ones.
    package func pushMixes() {
        guard let rustEngine else { return }
        let sources = InputMixStorage.sources(mixes)
        let inputs: [McSourceInput] = sources.map { source -> McSourceInput in
            switch source.kind {
            case .app, .device:
                guard let app = capturedApps.firstIndex(of: source.kind.key) else { return McSourceInput(kind: 0, index: 0, channel: 0) }
                // A strip: one channel of it.
                return McSourceInput(kind: source.channel == nil ? 1 : 5, index: UInt32(app), channel: UInt32(source.channel ?? 0))
            case let .input(channel):
                return McSourceInput(kind: 2, index: UInt32(max(0, channel)), channel: 0)
            case let .inputPair(first):
                guard let strip = source.channel else { return McSourceInput(kind: 3, index: UInt32(max(0, first)), channel: 0) }
                return McSourceInput(kind: 2, index: UInt32(max(0, first + strip)), channel: 0)
            case .others:
                // The main tap: what plays in no mix of its own.
                return McSourceInput(kind: 4, index: 0, channel: 0)
            }
        }
        mc_engine_set_sources(rustEngine, inputs, inputs.count)
        let gains = sources.map { sourceInputGains[$0.chainKey] ?? 1 }
        mc_engine_set_source_gains(rustEngine, gains, gains.count)
        // The engine's own sum of the main tap plays nowhere: the mixes play it ("Everything else", a source).
        mc_engine_set_main_gain(rustEngine, 0)
        let index = Dictionary(sources.enumerated().map { ($1.chainKey, $0) }, uniquingKeysWith: { first, _ in first })
        let lanes = Self.lanes(of: mixes)
        let anySolo = mixes.contains(where: \.solo)
        var used = Set<Int>()
        for (m, mix) in mixes.enumerated() {
            let perChannel = mix.chainsPerChannel
            let soloInMix = mix.hasSoloedSource
            // Per lane: its sources (a strip onto its channel's side, a whole source as it is
            // onto the first two channels).
            var entries = [[McMixSource]](repeating: [], count: lanes[m].count)
            for source in mix.sources.prefix(InputMix.maxSources) {
                let gains = source.channelGains(soloInMix: soloInMix)
                if source.strips > 1, mix.playsStereo {
                    // Into a stereo mix: its channels mixed down (or two of them, chosen), its own
                    // level and balance on top.
                    let pair = source.stereoPairStart
                    for strip in pair.map({ $0 ..< $0 + 2 }) ?? (0 ..< source.strips) {
                        guard let k = index[source.stripKey(strip)] else { continue }
                        let share: (Float, Float) = pair.map { strip == $0 ? (1, 0) : (0, 1) }
                            ?? MixSource.downmixGains(ofChannel: strip, of: source.strips)
                        guard share.0 > 0 || share.1 > 0 else { continue }
                        let (left, right) = (InputMix.place(ofChannel: 0, perChannel: perChannel), InputMix.place(ofChannel: 1, perChannel: perChannel))
                        if left.lane == right.lane {
                            entries[left.lane].append(McMixSource(source: UInt32(k), gain_left: share.0 * gains.left, gain_right: share.1 * gains.right))
                        } else {
                            entries[left.lane].append(McMixSource(source: UInt32(k), gain_left: share.0 * gains.left, gain_right: 0))
                            entries[right.lane].append(McMixSource(source: UInt32(k), gain_left: 0, gain_right: share.1 * gains.right))
                        }
                    }
                } else if source.strips > 1 {
                    let level = max(gains.left, gains.right)
                    for strip in 0 ..< source.strips {
                        let level = level * source.stripGain(strip)
                        guard let k = index[source.stripKey(strip)] else { continue }
                        let place = InputMix.place(ofChannel: min(source.stripTarget(strip), mix.channels - 1), perChannel: perChannel)
                        entries[place.lane].append(McMixSource(source: UInt32(k), gain_left: place.side == 0 ? level : 0,
                                                               gain_right: place.side == 1 ? level : 0))
                    }
                } else if let k = index[source.chainKey] {
                    let (left, right) = (InputMix.place(ofChannel: 0, perChannel: perChannel), InputMix.place(ofChannel: 1, perChannel: perChannel))
                    if left.lane == right.lane {
                        entries[left.lane].append(McMixSource(source: UInt32(k), gain_left: gains.left, gain_right: gains.right))
                    } else {
                        entries[left.lane].append(McMixSource(source: UInt32(k), gain_left: gains.left, gain_right: 0))
                        entries[right.lane].append(McMixSource(source: UInt32(k), gain_left: 0, gain_right: gains.right))
                    }
                }
            }
            // Its outputs and the mixes it plays into, per lane and side.
            // (Bit n of side s: [lane][s][n / 64].)
            var outputs = [[[UInt64]]](repeating: [[0, 0], [0, 0]], count: lanes[m].count)
            var into = outputs
            for channel in 0 ..< mix.channels {
                let place = InputMix.place(ofChannel: channel, perChannel: perChannel)
                let mask = mix.outputMask(ofChannel: channel)
                outputs[place.lane][place.side][0] |= mask.low
                outputs[place.lane][place.side][1] |= mask.high
            }
            for target in mix.intoMixes {
                guard let t = mixes.firstIndex(where: { $0.id == target }) else { continue }
                for from in 0 ..< mix.channels {
                    for to in mix.targets(ofChannel: from, intoMix: target, of: mixes[t].channels) {
                        let source = InputMix.place(ofChannel: from, perChannel: perChannel)
                        let goal = InputMix.place(ofChannel: to, perChannel: mixes[t].chainsPerChannel)
                        guard goal.lane < lanes[t].count else { continue }
                        let bit = 2 * lanes[t][goal.lane] + goal.side
                        into[source.lane][source.side][bit / 64] |= 1 << UInt64(bit % 64)
                    }
                }
            }
            let balance = InputMix.balanceGains(mix.pan)
            for (lane, engineMix) in lanes[m].enumerated() {
                used.insert(engineMix)
                // The balance on the first two channels' sides.
                let left = InputMix.place(ofChannel: 0, perChannel: perChannel), right = InputMix.place(ofChannel: 1, perChannel: perChannel)
                mc_engine_set_balance(rustEngine, engineMix, lane == left.lane ? balance.left : 1, lane == right.lane ? balance.right : 1)
                mc_engine_set_mix(rustEngine, engineMix, true, mix.gain(soloAmongMixes: anySolo), entries[lane], entries[lane].count)
                let (o, n) = (outputs[lane], into[lane])
                mc_engine_set_mix_outputs(rustEngine, engineMix, o[0][0], o[0][1], o[1][0], o[1][1])
                mc_engine_set_mix_into(rustEngine, engineMix, n[0][0], n[0][1], n[1][0], n[1][1])
            }
        }
        for engineMix in 0 ..< Int(MC_MAX_MIXES) where !used.contains(engineMix) {
            mc_engine_set_mix(rustEngine, engineMix, false, 0, nil, 0)
        }
        // A mix after the ones playing into it (each with all its lanes).
        let order = mixes.nestingOrder.filter { $0 < lanes.count }.flatMap { lanes[$0] }.map { UInt8($0) }
        mc_engine_set_mix_order(rustEngine, order, order.count)
        // The routing's mix sides: where they are in the lanes.
        pushRoutes()
    }

    /// Each mix's lanes in the engine: its own index first, then the rest after all first
    /// lanes (as many as there are places).
    package static func lanes(of mixes: [InputMix]) -> [[Int]] {
        var next = mixes.count
        return mixes.enumerated().map { m, mix in
            [m] + (1 ..< max(1, mix.lanes)).compactMap { _ in
                guard next < Int(MC_MAX_MIXES) else { return nil }
                defer { next += 1 }
                return next
            }
        }
    }

    /// The input mixes (can be changed live; their applications are set with
    /// `setCapturedApps`).
    package func setMixes(_ mixes: [InputMix]) {
        self.mixes = Array(mixes.prefix(Int(MC_MAX_MIXES)))
        pushMixes()
    }

    /// A device made anew under the same UID (a MasterChain device renamed): its taps (captured
    /// or dormant) take it again, live – only their description is set anew. False if Core
    /// Audio didn't take it (then audio is set up anew).
    package func retapDevice(_ uid: String) -> Bool {
        guard isRunning, aggregateID != kAudioObjectUnknown else { return true }
        let key = "device:" + uid
        let processes = CA.audioProcesses()
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        var retapped = 0
        for index in capturedApps.indices where index < appTaps.count && appTaps[index].id != kAudioObjectUnknown {
            let dormant = capturedApps[index].isEmpty
            guard (dormant ? dormantTargets[index] : capturedApps[index]) == key else { continue }
            guard let made = description(for: key, tap: appTaps[index], dormant: dormant, processes: processes, own: own),
                  Self.update(tap: appTaps[index].id, made.description),
                  let channels = CA.tapChannelCount(appTaps[index].id), channels > 0
            else {
                Log.audio.note("the tap of %@ could not take the device made anew", uid)
                return false
            }
            appTaps[index].channels = channels
            retapped += 1
        }
        if retapped > 0 {
            layoutTaps()
            Log.audio.note("%ld taps of %@ took the device made anew (live)", retapped, uid)
            relayoutTapsSoon()
        }
        return true
    }

    /// Mix sources' input gains (linear, by chain key: before their chains), live.
    package var sourceInputGains: [String: Float] = [:]

    package func setSourceInputGains(_ gains: [String: Float]) {
        guard gains != sourceInputGains else { return }
        sourceInputGains = gains
        pushMixes()
    }

    // MARK: Meters, shared by their readers

    /// Who reads the meters: the windows, and remote control (OSC/MIDI feedback). The engine
    /// hands out peaks "since the last call" – read by both, each would take the other's peaks.
    /// So they are taken once and shared: each reader gets the highest peak since its own last
    /// read.
    package enum MeterReader: CaseIterable {
        case interface, remote
    }

    /// The peaks taken from the engine and not yet read, per reader and meter.
    package var meterBacklog: [MeterReader: [String: (left: Float, right: Float)]] = [:]

    /// Dormant taps (index → what they tap: "app:<bundle ID>" or "device:<UID>"): captures no
    /// longer wanted whose tap stays in the aggregate, to be taken over again.
    package var dormantTargets: [Int: String] = [:]

    /// Linear gain per output channel (can be changed live). Channels without an entry play at 1.
    package func setChannelGains(_ gains: [Float]) {
        for i in 0 ..< Self.maxChannels {
            gainsPtr[i] = i < gains.count ? max(0, min(gains[i], 2)) : 1
        }
        pushToRustEngine()
    }

    /// Per channel: the gain its pair's post-fader chain hears it at (the interface's own level).
    package func setPostGains(_ gains: [Float]) {
        for i in 0 ..< Self.maxChannels {
            postGainsPtr[i] = i < gains.count ? max(0, min(gains[i], 2)) : 1
        }
        pushToRustEngine()
    }

    /// Safety mute: the level (linear; 0: off) above which an output pair goes silent. Live.
    package var safetyLimit: Float = 0

    package func setSafetyLimit(_ limit: Float) {
        safetyLimit = limit
        if let rustEngine {
            mc_engine_set_safety_limit(rustEngine, limit)
        }
    }

    /// The output pairs the safety mute silenced (a bit per pair).
    package func safetyTripped() -> UInt64 {
        rustEngine.map { mc_engine_safety_tripped($0) } ?? 0
    }

    package func resetSafety(_ pairs: UInt64) {
        if let rustEngine {
            mc_engine_reset_safety(rustEngine, pairs)
        }
    }

    /// Per output pair: the brickwall limiter's ceiling (linear; 0: off). Live.
    package private(set) var limits: [Float] = []

    package func setLimits(_ ceilings: [Float]) {
        guard ceilings != limits else { return }
        limits = ceilings
        if let rustEngine {
            mc_engine_set_limits(rustEngine, ceilings, ceilings.count)
        }
    }

    /// The output limiters after the post-fader chains (else before them). Live.
    package var limiterAfterPost = Stored.defaults.bool(forKey: Keys.limiterAfterPost) {
        didSet {
            if let rustEngine {
                mc_engine_set_limit_after_post(rustEngine, limiterAfterPost)
            }
        }
    }

    /// Whether the engine measures the sources' RMS and loudness. Live.
    package var sourceDetail = Stored.defaults.bool(forKey: Keys.sourceMeterDetail) {
        didSet {
            if let rustEngine {
                mc_engine_set_source_detail(rustEngine, sourceDetail)
            }
        }
    }

    /// Output pairs played in mono (a bit per pair; a check). Live.
    package var monoPairs: UInt64 = 0

    package func setMonoPairs(_ pairs: UInt64) {
        guard pairs != monoPairs else { return }
        monoPairs = pairs
        if let rustEngine {
            mc_engine_set_mono_pairs(rustEngine, pairs)
        }
    }

    /// Output pairs that are mono outputs (their left side only; a bit per pair). Live.
    package var monoOutputs: UInt64 = 0

    package func setMonoOutputs(_ pairs: UInt64) {
        guard pairs != monoOutputs else { return }
        monoOutputs = pairs
        if let rustEngine {
            mc_engine_set_mono_outputs(rustEngine, pairs)
        }
    }

    /// Routing per output channel (can be changed live). Channels without an entry stay silent.
    package func setRoutes(_ routes: [ChannelSource]) {
        self.routes = routes
        pushToRustEngine()
    }

    /// The routing to the engine: a mix's right side is where its second channel is (in the
    /// next lane, if its chains work per channel).
    package func pushRoutes() {
        for i in 0 ..< Self.maxChannels {
            var route = i < routes.count ? routes[i] : .off
            if let side = route.mixSide, side.right, side.index < mixes.count, mixes[side.index].chainsPerChannel {
                let lanes = Self.lanes(of: mixes)[side.index]
                route = lanes.count > 1 ? .mix(lanes[1], right: true) : .off
            }
            routesPtr[i] = route.rawValue
        }
        if let rustEngine {
            mc_engine_set_routes(rustEngine, routesPtr, Self.maxChannels)
        }
    }

    // MARK: - Setting up (off the main thread)

    /// Where audio is set up: the calls to Core Audio that make the taps and the aggregate
    /// device and start its I/O block until `coreaudiod` answers – at login, or with an
    /// interface waking up, for seconds. Here, not on the main thread, so the menu bar and the
    /// windows stay responsive.
    ///
    /// Who owns what while it sets up (`isSettingUp`): the taps, the aggregate and what describes
    /// them (`tapID`, `aggregateID`, `appTaps`, `capturedApps`, `dormantTargets`, the audio
    /// thread's pointers) belong to the setup queue; the main thread doesn't touch them (it
    /// reads its own values: `sampleRate`, `bufferFrames`, `mixes`, routes, gains). The engine
    /// is made on the main thread between the two steps; its settings can be changed from
    /// there at any time (they are atomic).
    package static let setupQueue = DispatchQueue(label: "de.masterchain.audio-setup", qos: .userInitiated)

    /// What the first step found out.
    package struct BuiltDevices {
        package var sampleRate: Double?
        package var bufferFrames: UInt32
        package var channels: Int
    }

    /// The setup queue, first step: the taps and the aggregate device.
    private func buildDevices(outputDeviceUID: String, capturedUID: String?) throws -> BuiltDevices {
        // Core Audio tears a destroyed aggregate down in the background; one made right after
        // it with the same sub-devices can stay silent: a moment after the last one (here, on
        // the setup queue – nobody waits for it).
        if let destroyed = destroyedOnQueue {
            let wait = 0.5 - Date().timeIntervalSince(destroyed)
            if wait > 0 {
                usleep(useconds_t(wait * 1_000_000))
            }
        }
        try createTap(deviceUID: capturedUID)
        // Own streams kept from the stop before (a restart): they play on, faded out until the
        // new aggregate pushes again – if the combination is still the same.
        #if OWN_STREAMS
            let kept = keptStreams
            keptStreams = nil
            let combination = Self.ownStreamsCombination(outputDeviceUID)
            if let kept, kept.combination != combination {
                kept.stop()
            }
            output = combination.map { combination in
                kept.flatMap { $0.combination == combination ? $0 : nil }
                    ?? StreamsOutput(combination: combination) { [weak self] in self?.onStreamsChanged?() }
            } ?? AggregateOutput()
        #else
            output = AggregateOutput()
        #endif
        try createAggregate(outputDeviceUID: outputDeviceUID, onlyTaps: output.ownStreams)
        if output.ownStreams {
            // The interfaces' inputs come through their streams (`AudioOutput.pull`).
            deviceInputsPtr.pointee = 0
        } else {
            // The interface's own inputs (of each sub-device of a chosen aggregate).
            let interfaces = Self.subDevices(of: outputDeviceUID)?.uids ?? [outputDeviceUID]
            deviceInputsPtr.pointee = interfaces.compactMap { CA.deviceID(forUID: $0) }
                .reduce(0) { $0 + CA.channelCount($1, scope: kAudioObjectPropertyScopeInput) }
        }
        let rate = CA.double(aggregateID, kAudioDevicePropertyNominalSampleRate).flatMap { $0 > 0 ? $0 : nil }
        let frames = applyBufferSize()
        output.prepare(engineRate: rate ?? 48000, engineFrames: Int(frames))
        return BuiltDevices(sampleRate: rate, bufferFrames: frames,
                            channels: min(CA.channelCount(aggregateID, scope: kAudioObjectPropertyScopeOutput), Self.maxChannels))
    }

    /// Setup queue only: the own streams a restart's stop left playing (see `stop(keepingStreams:)`).
    #if OWN_STREAMS
        private var keptStreams: StreamsOutput?
    #endif

    /// Setup queue only: when it last destroyed an aggregate device.
    private var destroyedOnQueue: Date?
    /// What the audio thread notes about itself, read by `performance()` (each word written by
    /// one thread only; a torn read only skews one reading):
    /// 0 the longest cycle since the last reading (ns), 1 the cycles' frames,
    /// 2 dropouts seen by the audio thread (cycles that came late: the I/O's sample time jumped),
    /// 3 the last cycle's output sample time (bits of a Double), 4 overloads Core Audio reported
    /// (main thread), 5 the mach timebase (numer << 32 | denom), 6 the cycles' time added up
    /// (ns) and 7 how many cycles, since the last reading (the average load).
    package let perfPtr: UnsafeMutablePointer<UInt64> = {
        let pointer = UnsafeMutablePointer<UInt64>.allocate(capacity: 8)
        pointer.initialize(repeating: 0, count: 8)
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        pointer[5] = UInt64(timebase.numer) << 32 | UInt64(timebase.denom)
        return pointer
    }()

    /// How the audio thread keeps up: the load (the longest cycle since the last call, as a share
    /// of the time a cycle has), the dropouts since audio started (late cycles, or the overloads
    /// Core Audio reported, whichever counted more). Main thread, about once a second.
    package func performance() -> (load: Double, average: Double, dropouts: Int) {
        let peak = perfPtr[0]
        perfPtr[0] = 0 // the audio thread may have just written a larger one: the next reading has it
        let (sum, cycles) = (perfPtr[6], perfPtr[7])
        perfPtr[6] = 0
        perfPtr[7] = 0
        let frames = Double(perfPtr[1])
        let budget = frames > 0 && sampleRate > 0 ? frames / sampleRate * 1e9 : 0
        let load = budget > 0 && isRunning ? Double(peak) / budget : 0
        let average = budget > 0 && isRunning && cycles > 0 ? Double(sum) / Double(cycles) / budget : 0
        // One dropout is often both: a late cycle and Core Audio's overload note.
        return (load, average, Int(max(perfPtr[2], perfPtr[4])))
    }

    /// Counted anew (audio set up anew, or the count reset by hand).
    package func resetDropouts() {
        perfPtr[4] = 0
        perfPtr[2] = 0
    }

    /// Read by the audio thread: 0 – write silence, leave the engine alone (stopping).
    package let ioEnabledPtr: UnsafeMutablePointer<Int32> = {
        let pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        return pointer
    }()

    /// Being set up (on the setup queue); see `setupQueue`.
    package private(set) var isSettingUp = false
    /// Raised by every start and stop: a setup that finds it changed was overtaken – what it
    /// made is taken down again.
    private var setupGeneration = 0
    /// A start asked for while one was being set up: it follows.
    private var startAfterSetup: (output: String, capture: String?, all: Bool, before: (() -> Void)?, done: (Error?) -> Void)?
    /// Asked for while setting up (they would change what the setup queue reads): applied after.
    package var capturesAfterSetup: [String]?
    package var exclusionsAfterSetup: Set<String>?

    /// Starts audio: sets it up on the setup queue and calls `done` on the main thread (nil:
    /// it runs). `before` runs first, on the setup queue (other blocking Core Audio work).
    /// A start while one is being set up replaces it; `stop()` meanwhile cancels it.
    /// `captureUID`: the device whose output is captured; `nil` for the system output.
    /// `captureAll`: everything that plays, on every device.
    package func start(outputDeviceUID: String, captureUID: String? = nil, captureAll: Bool = false,
               before: (() -> Void)? = nil, done: @escaping (Error?) -> Void)
    {
        if isSettingUp {
            setupGeneration += 1
            startAfterSetup = (outputDeviceUID, captureUID, captureAll, before, done)
            return
        }
        stop(keepingStreams: true)
        isSettingUp = true
        setupGeneration += 1
        let generation = setupGeneration
        let began = Date()
        // Every device: a global stereo tap (no device of its own to follow).
        capturesAll = captureAll
        let captured = captureAll ? nil : (captureUID ?? CA.defaultOutputDeviceUID())
        capturedUID = captured

        Self.setupQueue.async { [self] in
            before?()
            let built = Result { try buildDevices(outputDeviceUID: outputDeviceUID, capturedUID: captured) }
            DispatchQueue.main.async { [self] in
                guard generation == setupGeneration else { return setupOvertaken() }
                let devices: BuiltDevices
                switch built {
                case let .success(value): devices = value
                case let .failure(error): return setupFailed(error, done: done)
                }
                if let rate = devices.sampleRate {
                    sampleRate = rate
                }
                bufferFrames = devices.bufferFrames
                effects.setSampleRate(sampleRate)
                observeSampleRate()
                var channels = devices.channels
                // The combination: its channels as combined (placeholders for missing interfaces).
                if InterfaceCombination.isCombined(outputDeviceUID), let combination = InterfaceCombination.current, !combination.members.isEmpty {
                    channelMaps.set(outputs: combination.channelMap(inputs: false), inputs: combination.channelMap(inputs: true))
                    // None of its interfaces there: all its outputs onto the stand-in in turn.
                    channelMaps.foldChannels.pointee = combination.presentUIDs.isEmpty && !output.ownStreams ? devices.channels : 0
                    channels = min(channelMaps.outputCount.pointee, Self.maxChannels)
                } else {
                    channelMaps.set(outputs: [], inputs: [])
                    channelMaps.foldChannels.pointee = 0
                }
                channelMaps.ownStreams.pointee = output.ownStreams ? 1 : 0
                rustEngine = mc_engine_new(channels, nil, nil)
                pushToRustEngine()
                effects.attach(rustEngine)

                // Second step: the I/O (starting it can block too).
                Self.setupQueue.async { [self] in
                    let started = Result { try startIO() }
                    DispatchQueue.main.async { [self] in
                        guard generation == setupGeneration else { return setupOvertaken() }
                        if case let .failure(error) = started {
                            return setupFailed(error, done: done)
                        }
                        isSettingUp = false
                        isRunning = true
                        // The taps' channels arrive once audio runs: check them a moment later.
                        relayoutTapsSoon()
                        observeFormatChanges(outputDeviceUID: outputDeviceUID)
                        followMasterChainDevicePlayers()
                        let took = Date().timeIntervalSince(began)
                        if took > 0.2 {
                            Log.audio.note("starting the audio took %.0f ms (off the main thread)", took * 1000)
                        }
                        applyWhatCameDuringSetup()
                        done(nil)
                    }
                }
            }
        }
    }

    /// Main thread: the setup failed – what it made goes again.
    private func setupFailed(_ error: Error, done: (Error?) -> Void) {
        isSettingUp = false
        stop()
        takeWhatCameDuringSetup()
        done(error)
    }

    /// Main thread: a stop or another start came while setting up – what was made goes; the
    /// start asked for meanwhile follows (once Core Audio has let the old aggregate go).
    private func setupOvertaken() {
        isSettingUp = false
        stop()
        takeWhatCameDuringSetup()
        guard let next = startAfterSetup else { return }
        startAfterSetup = nil
        let generation = setupGeneration
        let wait = lastStop.map { max(0, 0.5 - Date().timeIntervalSince($0)) } ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            // Nothing else started or stopped meanwhile.
            guard let self, generation == setupGeneration, !self.isSettingUp else { return }
            start(outputDeviceUID: next.output, captureUID: next.capture, captureAll: next.all,
                  before: next.before, done: next.done)
        }
    }

    /// Main thread, audio not running (the setup failed or was overtaken): what came meanwhile,
    /// as it is.
    private func takeWhatCameDuringSetup() {
        if let apps = capturesAfterSetup {
            capturedApps = Array(apps.prefix(Self.maxApps))
        }
        if let apps = exclusionsAfterSetup {
            excludedApps = apps
        }
        capturesAfterSetup = nil
        exclusionsAfterSetup = nil
    }

    /// Main thread, audio running: the captures and exclusions changed while it was set up.
    private func applyWhatCameDuringSetup() {
        if let apps = capturesAfterSetup {
            capturesAfterSetup = nil
            if setCapturedApps(apps) {
                onRestartNeeded?("captures changed while starting")
            }
        }
        if let apps = exclusionsAfterSetup {
            exclusionsAfterSetup = nil
            setExcludedApps(apps)
        }
    }

    /// When an aggregate device was last destroyed (see `settleTime`).
    package var lastStop: Date?

    /// Core Audio tears a destroyed aggregate device down in the background; one created right
    /// after it with the same sub-devices (e.g. interface + BlackHole) can stay silent. Stops
    /// and says how long to wait before `start` (at most half a second) – the caller waits
    /// without blocking the main thread.
    package func settleTime() -> TimeInterval {
        stop(keepingStreams: true)
        guard let lastStop else { return 0 }
        return max(0, 0.5 - Date().timeIntervalSince(lastStop))
    }

    /// Stops audio. The blocking part – stopping the I/O, destroying the aggregate device and
    /// the taps – runs on the setup queue: stopping the I/O waits for Core Audio's I/O thread,
    /// which can hang for seconds (e.g. while macOS asks for permission to record audio), and
    /// the main thread must not wait for it. The audio thread leaves the engine alone at once;
    /// a start right after comes behind the teardown (the queue is serial).
    /// `waiting`: until it is done (quitting).
    /// `keepingStreams`: a start follows – the interfaces' own streams keep playing (their
    /// bridges fade out while nothing comes, and in again once the new setup pushes), so the
    /// outputs don't stop and start again. A start with another combination stops them.
    package func stop(waiting: Bool = false, keepingStreams: Bool = false) {
        // Being set up: that setup takes down what it made, once it is back (see `setupOvertaken`).
        if isSettingUp {
            setupGeneration += 1
            startAfterSetup = nil
            return
        }
        pendingDormantTaps?.cancel()
        pendingDormantTaps = nil
        exclusionTimer?.invalidate()
        exclusionTimer = nil
        // From the next I/O cycle on, the audio thread writes silence and doesn't touch the
        // engine (or its plugins) any more.
        ioEnabledPtr.pointee = 0
        let listeners = listeners
        self.listeners.removeAll()
        let aggregate = aggregateID
        let procID = ioProcID
        let output = output
        self.output = AggregateOutput()
        let engine = rustEngine
        let tap = tapID
        let appTapIDs = appTaps.map(\.id).filter { $0 != kAudioObjectUnknown }
        if aggregate != kAudioObjectUnknown {
            lastStop = Date()
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        effects.attach(nil)
        rustEngine = nil
        tapID = AudioObjectID(kAudioObjectUnknown)
        appTaps = []
        dormantTargets = [:]
        appTapCountPtr.pointee = 0
        appCountPtr.pointee = 0
        isRunning = false

        let teardown = { [weak self] in
            for listener in listeners {
                var address = listener.address
                AudioObjectRemovePropertyListenerBlock(listener.object, &address, .main, listener.block)
            }
            if aggregate != kAudioObjectUnknown {
                if let procID {
                    AudioDeviceStop(aggregate, procID)
                    AudioDeviceDestroyIOProcID(aggregate, procID)
                }
                AudioHardwareDestroyAggregateDevice(aggregate)
                self?.destroyedOnQueue = Date()
            }
            #if OWN_STREAMS
                if keepingStreams, let streams = output as? StreamsOutput {
                    self?.keptStreams?.stop()
                    self?.keptStreams = streams
                } else {
                    output.stop()
                    self?.keptStreams?.stop()
                    self?.keptStreams = nil
                }
            #else
                output.stop()
            #endif
            // The I/O has stopped: nothing uses the shared engine any more.
            if let engine {
                mc_engine_free(engine)
            }
            if tap != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tap)
            }
            for id in appTapIDs {
                AudioHardwareDestroyProcessTap(id)
            }
        }
        if waiting {
            Self.setupQueue.sync(execute: teardown)
        } else {
            Self.setupQueue.async(execute: teardown)
        }
    }

    // MARK: - Setup

    package var tapUUID = UUID()

    /// The device whose output is captured (for watching its format).
    package var capturedUID: String?

    /// The device the main tap taps (`nil`: all of the Mac's output).
    package var tappedDeviceUID: String?

    /// Applications (bundle IDs) rules leave out of the stereo mix: they play as without
    /// MasterChain. Live.
    package var excludedApps: Set<String> = []

    /// Capturing every interface (a global tap), not one device.
    package var capturesAll = false
    /// Capturing every interface: the processes' devices change without the process list
    /// changing (a tab sent to a MasterChain device) – checked every two seconds.
    package var exclusionTimer: Timer?

    /// Places kept free for captures that get a tap of their own later.
    package static let freeCapturePlaces = 6

    /// Spare taps, made with the aggregate: dormant taps of no application, for applications
    /// started (or first playing) later – a capture of one, or its dormant tap when it starts,
    /// takes a spare over instead of changing the aggregate's tap list. More would cost a little
    /// for each (Core Audio mixes every tap), for dropouts that are rare anyway.
    package static let spareTaps = 3
    /// The target of a spare tap (in `dormantTargets`).
    package static let spareTarget = "spare"

    /// An application started while audio runs: its dormant tap a moment later (its helper
    /// processes come one by one; one change of the aggregate for all of them).
    package var pendingDormantTaps: DispatchWorkItem?

    /// The result of the last check (`verifyTapLayout`); nil before one.
    package var tapLayoutVerified: Bool?

    /// Diagnosis: the aggregate's input channels (the device's, the main tap's, the captures'),
    /// and per capture whether it has a tap, its channels and where they are.
    package struct CaptureInfo: Identifiable {
        package let key: String
        package let tapped: Bool
        /// For a device capture: whether an application plays to the device now.
        package let deviceRunning: Bool?
        package let channels: Int
        /// Its first channel among the captures' (-1: none).
        package let first: Int
        package var id: String {
            key
        }
    }

    // MARK: - Buffer size

    /// The I/O buffer as it runs (frames).
    package var bufferFrames: UInt32 = 0

    // MARK: - Format changes and overloads

    /// Property listeners added by `observeFormatChanges`, removed again in `stop()`. The ones
    /// on the interface must be: unlike the tap and aggregate, it outlives a stop.
    package var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    /// When the audio thread missed its deadline, during the first minute after a start.
    package var overloads: [Date] = []
    package var startedAt = Date()
}
