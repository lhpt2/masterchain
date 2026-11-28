import AppKit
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
///  3. An IOProc on the aggregate hands the tap (and the device's inputs) to the shared engine
///     (Rust), which routes, runs the effect chains and writes every output channel.
///
/// Input mixes: every application a mix takes gets a stereo tap of its own (its processes,
/// helpers included), also in the aggregate; the main tap leaves these processes out, and
/// their original output is muted – they play only through their mixes. When applications
/// start or quit, the taps follow (their process lists are changed live).
final class StereoRouter {
    static let aggregateUIDPrefix = "de.masterchain.aggregate."

    var tapID = AudioObjectID(kAudioObjectUnknown)
    var aggregateID = AudioObjectID(kAudioObjectUnknown)
    var ioProcID: AudioDeviceIOProcID?

    // Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    /// Number of channels the tap delivers (L/R are its first two).
    let tapChannelsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    static let maxChannels = 128
    /// Most applications captured on their own (the engine's limit).
    static let maxApps = Int(MC_MAX_APPS)

    /// Audio thread: how many captures the engine knows (`capturedApps`), how many channels
    /// their taps have in the aggregate (after the main tap's), and per capture the first of
    /// its channels among them (-1: no tap) and how many it has (1: mono, both sides).
    let appCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let appTapCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let appTapSlotsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    let appTapWidthsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    /// The interface's own input channels in the aggregate (they come first): where the taps'
    /// channels start, also while captures are added or removed live.
    let deviceInputsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// MasterChain's combination of interfaces: per channel the aggregate's channel, -1 for a
    /// missing interface's placeholder (outputs, then inputs); the counts (0: no map).
    let channelMaps = ChannelMaps()
    let rustApps = UnsafeMutablePointer<McInput>.allocate(capacity: 2 * StereoRouter.maxApps)

    /// What the input mixes capture on their own, by `MixSource.Kind.key`: applications
    /// ("app:…") and what plays to a device ("device:…", e.g. a browser tab sent to a
    /// MasterChain device); their index is the engine's application index. Changing them takes
    /// a restart (`setCapturedApps`).
    var capturedApps: [String] = []
    /// Per capture: its tap (unknown: none could be made, e.g. not running when started), the
    /// process objects it taps (applications) and its channels.
    var appTaps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)] = []

    /// The bundle ID of an application capture ("app:…": muted elsewhere, plays through its
    /// mixes).
    static func captureApp(_ key: String) -> String? {
        key.hasPrefix("app:") ? String(key.dropFirst(4)) : nil
    }

    /// The processes the captures take away from the main tap.
    var mutedCaptureProcesses: [[AudioObjectID]] {
        // Not the dormant taps (no capture: an empty key).
        zip(capturedApps, appTaps).filter { !$0.0.isEmpty }.map(\.1.processes)
    }
    static func captureDevice(_ key: String) -> String? { key.hasPrefix("device:") ? String(key.dropFirst(7)) : nil }
    /// The processes the main tap leaves out (ourselves and the captured applications).
    var mainTapExcluded: [AudioObjectID] = []
    /// The input mixes, for the engine (index = mix).
    var mixes: [InputMix] = []

    /// Effect chain per output pair (runs after routing, before volume).
    let effects = EffectEngine()

    /// Sample rate of the running device (48 kHz until started).
    var sampleRate: Double = 48_000
    /// Called on the main thread when the device's sample rate changes while running.
    var onSampleRateChange: ((Double) -> Void)?
    /// Called on the main thread when the tap and aggregate device should be built anew: the
    /// interface's or the tap's format changed (e.g. the sample rate macOS sets shortly after
    /// login), or the audio thread keeps missing its deadlines right after starting. The
    /// device as it was set up then no longer matches; a restart sets it up as it is now.
    var onRestartNeeded: ((String) -> Void)?

    var isRunning = false

    /// The shared engine (Rust, as on Linux): routing, effect chains, volume.
    /// Made and freed only while no I/O runs.
    var rustEngine: OpaquePointer?
    // Its channel descriptions per I/O cycle, allocated once (nothing is allocated on the
    // audio thread).
    let rustInputs = UnsafeMutablePointer<McInput>.allocate(capacity: StereoRouter.maxChannels)
    let rustOutputs = UnsafeMutablePointer<McOutput>.allocate(capacity: StereoRouter.maxChannels)

    init() {
        gainsPtr.initialize(repeating: 1, count: Self.maxChannels)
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
        gainsPtr.deallocate()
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
    }

    /// The live settings to the shared engine, if it runs.
    func pushToRustEngine() {
        guard let rustEngine else { return }
        mc_engine_set_routes(rustEngine, routesPtr, Self.maxChannels)
        mc_engine_set_gains(rustEngine, gainsPtr, Self.maxChannels)
        mc_engine_set_mono_pairs(rustEngine, monoPairs)
        mc_engine_set_safety_limit(rustEngine, safetyLimit)
        pushMixes()
    }

    /// The input mixes and their sources to the engine (all its places: unused ones off).
    func pushMixes() {
        guard let rustEngine else { return }
        let sources = InputMixStorage.sources(mixes)
        let inputs: [McSourceInput] = sources.map { source -> McSourceInput in
            switch source.kind {
            case .app, .device:
                guard let app = capturedApps.firstIndex(of: source.kind.key) else { return McSourceInput(kind: 0, index: 0) }
                return McSourceInput(kind: 1, index: UInt32(app))
            case .input(let channel):
                return McSourceInput(kind: 2, index: UInt32(max(0, channel)))
            case .inputPair(let first):
                return McSourceInput(kind: 3, index: UInt32(max(0, first)))
            case .others:
                // The main tap: what plays in no mix of its own.
                return McSourceInput(kind: 4, index: 0)
            }
        }
        mc_engine_set_sources(rustEngine, inputs, inputs.count)
        let gains = sources.map { sourceInputGains[$0.chainKey] ?? 1 }
        mc_engine_set_source_gains(rustEngine, gains, gains.count)
        // The engine's own sum of the main tap plays nowhere: the mixes play it ("Everything else", a source).
        mc_engine_set_main_gain(rustEngine, 0)
        let index = Dictionary(sources.enumerated().map { ($1.chainKey, $0) }, uniquingKeysWith: { first, _ in first })
        for mixIndex in 0...Int(MC_MAX_MIXES) {
            guard mixIndex < mixes.count, mixIndex != Int(MC_MAIN_MIX) else {
                mc_engine_set_mix(rustEngine, mixIndex, false, 0, 0, nil, 0)
                continue
            }
            let mix = mixes[mixIndex]
            let soloInMix = mix.hasSoloedSource
            let entries: [McMixSource] = mix.sources.prefix(InputMix.maxSources).compactMap { source -> McMixSource? in
                guard let k = index[source.chainKey] else { return nil }
                let gains = source.channelGains(soloInMix: soloInMix)
                return McMixSource(source: UInt32(k), gain_left: gains.left, gain_right: gains.right)
            }
            let balance = InputMix.balanceGains(mix.pan)
            mc_engine_set_balance(rustEngine, mixIndex, balance.left, balance.right)
            mc_engine_set_mix(rustEngine, mixIndex, true, mix.gain(soloAmongMixes: mixes.contains(where: \.solo)),
                              mix.outputPairMask, entries, entries.count)
            mc_engine_set_mix_routes(rustEngine, mixIndex, mix.routeMask(InputMix.RouteBit.leftToLeft),
                                     mix.routeMask(InputMix.RouteBit.leftToRight), mix.routeMask(InputMix.RouteBit.rightToLeft),
                                     mix.routeMask(InputMix.RouteBit.rightToRight))
        }
    }

    /// The input mixes (can be changed live; their applications are set with
    /// `setCapturedApps`).
    func setMixes(_ mixes: [InputMix]) {
        self.mixes = Array(mixes.prefix(Int(MC_MAX_MIXES)))
        pushMixes()
    }

    /// A device made anew under the same UID (a MasterChain device renamed): its taps (captured
    /// or dormant) take it again, live – only their description is set anew. False if Core
    /// Audio didn't take it (then audio is set up anew).
    func retapDevice(_ uid: String) -> Bool {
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
                  let channels = CA.tapChannelCount(appTaps[index].id), channels > 0 else {
                Log.audio.note("the tap of %@ could not take the device made anew", uid)
                return false
            }
            appTaps[index].channels = channels
            retapped += 1
        }
        if retapped > 0 {
            layoutTaps()
            Log.audio.note("%ld taps of %@ took the device made anew (live)", retapped, uid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.isRunning else { return }
                self.layoutTaps()
                self.verifyTapLayout()
            }
        }
        return true
    }

    /// Mix sources' input gains (linear, by chain key: before their chains), live.
    var sourceInputGains: [String: Float] = [:]

    func setSourceInputGains(_ gains: [String: Float]) {
        guard gains != sourceInputGains else { return }
        sourceInputGains = gains
        pushMixes()
    }

    // MARK: Meters, shared by their readers

    /// Who reads the meters: the windows, and remote control (OSC/MIDI feedback). The engine
    /// hands out peaks "since the last call" – read by both, each would take the other's peaks.
    /// So they are taken once and shared: each reader gets the highest peak since its own last
    /// read.
    enum MeterReader: CaseIterable {
        case interface, remote
    }

    /// The peaks taken from the engine and not yet read, per reader and meter.
    private var meterBacklog: [MeterReader: [String: (left: Float, right: Float)]] = [:]

    /// Fresh peaks of a meter given to every reader; the asking reader's highest since its last
    /// read returned (and cleared).
    private func share(_ key: String, _ peaks: (left: Float, right: Float), with reader: MeterReader) -> (left: Float, right: Float) {
        for r in MeterReader.allCases {
            let old = meterBacklog[r]?[key] ?? (0, 0)
            meterBacklog[r, default: [:]][key] = (max(old.left, peaks.left), max(old.right, peaks.right))
        }
        let mine = meterBacklog[reader]?[key] ?? (0, 0)
        meterBacklog[reader]?[key] = (0, 0)
        return mine
    }

    /// Main thread: a capture's peaks as captured (by its key) since the reader's last call.
    func takeCaptureMeters(_ key: String, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine, let index = capturedApps.firstIndex(of: key) else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_app_meters(rustEngine, index, &left, &right)
        return share("capture:" + key, (left, right), with: reader)
    }

    /// Main thread: a mix source's peaks after its chain (left, right, linear) since the
    /// reader's last call (index in `InputMixStorage.sources`).
    func takeSourceMeters(_ index: Int, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_source_meters(rustEngine, index, &left, &right)
        return share("source:\(index)", (left, right), with: reader)
    }

    /// Main thread: every output channel's peak (after its volume, linear) since the reader's
    /// last call.
    func takeChannelMeters(reader: MeterReader = .interface) -> [Float] {
        guard let rustEngine else { return [] }
        var peaks = [Float](repeating: 0, count: Self.maxChannels)
        let n = peaks.withUnsafeMutableBufferPointer { mc_engine_take_channel_meters(rustEngine, $0.baseAddress, $0.count) }
        return (0..<n).map { share("channel:\($0)", (peaks[$0], peaks[$0]), with: reader).left }
    }

    /// Main thread: every output channel's RMS level (after its volume, linear, ~300 ms).
    func channelRMS() -> [Float] {
        guard let rustEngine else { return [] }
        var rms = [Float](repeating: 0, count: Self.maxChannels)
        let n = rms.withUnsafeMutableBufferPointer { mc_engine_channel_rms(rustEngine, $0.baseAddress, $0.count) }
        return Array(rms.prefix(n))
    }

    /// Main thread: an input mix's RMS level (left, right, linear, ~300 ms).
    func mixRMS(_ index: Int) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_mix_rms(rustEngine, index, &left, &right)
        return (left, right)
    }

    /// Main thread: an input mix's peaks (left, right, linear) since the reader's last call.
    func takeMixMeters(_ index: Int, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_mix_meters(rustEngine, index, &left, &right)
        return share("mix:\(index)", (left, right), with: reader)
    }

    /// Main thread: loudness in LUFS (momentary 400 ms, short-term 3 s; nil while silent) of an
    /// output pair after its volume, or of an input mix after its gain.
    func pairLoudness(_ pair: Int) -> (momentary: Float?, shortTerm: Float?) {
        guard let rustEngine else { return (nil, nil) }
        var momentary = Float.nan
        var shortTerm = Float.nan
        mc_engine_pair_loudness(rustEngine, pair, &momentary, &shortTerm)
        return (momentary.isNaN ? nil : momentary, shortTerm.isNaN ? nil : shortTerm)
    }

    func mixLoudness(_ index: Int) -> (momentary: Float?, shortTerm: Float?) {
        guard let rustEngine else { return (nil, nil) }
        var momentary = Float.nan
        var shortTerm = Float.nan
        mc_engine_mix_loudness(rustEngine, index, &momentary, &shortTerm)
        return (momentary.isNaN ? nil : momentary, shortTerm.isNaN ? nil : shortTerm)
    }

    /// What the input mixes capture on their own (`MixSource.Kind.key`s of applications and
    /// devices). Returns whether audio must be started anew for them to be captured (it is
    /// running and they changed).
    func setCapturedApps(_ apps: [String]) -> Bool {
        let apps = Array(apps.prefix(Self.maxApps))
        // While setting up, the setup queue owns the captures: afterwards.
        if isSettingUp {
            capturesAfterSetup = apps
            return false
        }
        // The same ones in another order (a source moved to another mix): the taps stay as
        // they are (the engine finds each by its key).
        guard Set(apps) != Set(capturedApps.filter { !$0.isEmpty }) else { return false }
        if isRunning, updateCapturesLive(apps) {
            pushMixes()
            return false
        }
        capturedApps = apps
        pushMixes()
        return isRunning
    }

    /// Changes the captures while audio runs, without setting it up anew (which browsers
    /// playing to a MasterChain device often don't survive).
    ///
    /// The aggregate's tap list changes as rarely as possible – every change reconfigures the
    /// aggregate, and what plays through it can drop out for a moment:
    /// - A capture that is no longer wanted keeps its tap, dormant (not muted, nothing taken from
    ///   the stereo mix, ignored by the engine), so it can be used again without a new tap.
    /// - A new capture of the same application or device (e.g. an application taken out of its
    ///   mixes and put into one again) takes over that tap:
    ///   only its description changes (muted or not, its processes).
    /// - Only a capture with nothing to take over gets a new tap (the tap list changes).
    /// A removed capture keeps its place, so the others keep their engine index.
    /// Returns false if Core Audio didn't take it (then audio is set up anew).
    func updateCapturesLive(_ wanted: [String]) -> Bool {
        guard aggregateID != kAudioObjectUnknown, tapID != kAudioObjectUnknown else { return false }
        let processes = CA.audioProcesses()
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        var keys = capturedApps
        var taps = appTaps
        var targets = dormantTargets
        // No longer wanted: dormant (their tap stays).
        var newlyDormant: Set<Int> = []
        for (index, key) in keys.enumerated() where !key.isEmpty && !wanted.contains(key) {
            keys[index] = ""
            if taps[index].id != kAudioObjectUnknown {
                targets[index] = Self.target(key)
                newlyDormant.insert(index)
            }
        }
        var retargeted: [Int] = []
        var added: [AudioObjectID] = []
        var removed: [AudioObjectID] = []
        for key in wanted where !keys.contains(key) {
            // A dormant tap of the same application or device: taken over.
            if let index = targets.first(where: { $0.value == Self.target(key) && keys[$0.key].isEmpty })?.key {
                keys[index] = key
                targets[index] = nil
                retargeted.append(index)
                continue
            }
            // An application that plays now: a spare tap takes it (the tap list stays).
            if let bundleID = Self.captureApp(key), !CA.processObjects(ofApp: bundleID, in: processes).isEmpty,
               let index = targets.first(where: { $0.value == Self.spareTarget && keys[$0.key].isEmpty })?.key {
                keys[index] = key
                targets[index] = nil
                retargeted.append(index)
                continue
            }
            let tap = makeTap(for: key, processes: processes, own: own)
            if tap.id != kAudioObjectUnknown { added.append(tap.id) }
            // A free place (no tap), else a new one at the end, else one of a dormant tap
            // (that tap goes).
            if let free = keys.indices.first(where: { keys[$0].isEmpty && taps[$0].id == kAudioObjectUnknown }) {
                keys[free] = key
                taps[free] = tap
            } else if keys.count < Self.maxApps {
                keys.append(key)
                taps.append(tap)
            } else if let dormant = keys.indices.first(where: { keys[$0].isEmpty }) {
                removed.append(taps[dormant].id)
                targets[dormant] = nil
                keys[dormant] = key
                taps[dormant] = tap
            } else {
                if tap.id != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap.id) }
                added.removeAll { $0 == tap.id }
                break
            }
        }
        // Taps taken over or gone dormant: their description follows (muted or not, processes).
        for index in keys.indices where taps[index].id != kAudioObjectUnknown
            && (retargeted.contains(index) || (newlyDormant.contains(index) && targets[index] != nil)) {
            let key = keys[index].isEmpty ? (targets[index] ?? "") : keys[index]
            // Checked: a dormant tap that still muted its application would leave it silent
            // (in no mix, and taken from the stereo mix's sound). If Core Audio didn't take the
            // change as asked, audio is set up anew (without dormant taps).
            guard let description = description(for: key, tap: taps[index], dormant: keys[index].isEmpty, processes: processes, own: own),
                  Self.update(tap: taps[index].id, description.description),
                  CA.tapDescription(taps[index].id)?.muteBehavior == description.description.muteBehavior else {
                Log.audio.note("the tap of %@ could not be taken over or set dormant", key)
                for id in added { AudioHardwareDestroyProcessTap(id) }
                return false
            }
            taps[index].processes = description.processes
            taps[index].channels = CA.tapChannelCount(taps[index].id) ?? taps[index].channels
        }
        if !added.isEmpty || !removed.isEmpty {
            guard setTapList(taps) else {
                for id in added { AudioHardwareDestroyProcessTap(id) }
                Log.audio.note("the aggregate didn't take the new tap list; audio is set up anew")
                return false
            }
        }
        capturedApps = keys
        appTaps = taps
        dormantTargets = targets
        layoutTaps()
        for id in removed { AudioHardwareDestroyProcessTap(id) }
        let excluded = excludedProcesses(mutedCaptureProcesses)
        if excluded != mainTapExcluded, Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
            mainTapExcluded = excluded
        }
        Log.audio.note("captures changed live (%ld new taps, %ld taken over, %ld dormant, %ld removed; tap list %@)",
              added.count, retargeted.count, targets.count, removed.count,
              added.isEmpty && removed.isEmpty ? "unchanged" : "changed")
        if !added.isEmpty || !removed.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.isRunning else { return }
                self.layoutTaps()
                self.verifyTapLayout()
            }
        }
        return true
    }

    /// Dormant taps (index → what they tap: "app:<bundle ID>" or "device:<UID>"): captures no
    /// longer wanted whose tap stays in the aggregate, to be taken over again.
    var dormantTargets: [Int: String] = [:]

    /// What a capture taps: the application or device.
    static func target(_ key: String) -> String {
        if let bundleID = captureApp(key) { return "app:" + bundleID }
        return key
    }

    /// The description of a capture's tap (kept: its UUID): muted elsewhere when captured, not
    /// muted when dormant. Nil if there is nothing to tap now.
    func description(for key: String, tap: (id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int),
                             dormant: Bool, processes: [(object: AudioObjectID, bundleID: String)],
                             own: [AudioObjectID]) -> (description: CATapDescription, processes: [AudioObjectID])? {
        // A spare tap: our own process, not muted (the engine ignores it; it takes nothing from
        // the stereo mix).
        if key == Self.spareTarget {
            guard !own.isEmpty else { return nil }
            return (Self.appTapDescription(own, uuid: tap.uuid, bundleID: "spare", deviceUID: tappedDeviceUID, listening: true), [])
        }
        if let deviceUID = Self.captureDevice(key) {
            let description = CATapDescription(excludingProcesses: own, deviceUID: deviceUID, stream: 0)
            description.uuid = tap.uuid
            description.name = "MasterChain Tap (\(deviceUID))"
            description.isPrivate = true
            // Dormant: what plays to the device plays on as without MasterChain.
            description.muteBehavior = dormant ? .unmuted : .mutedWhenTapped
            return (description, [])
        }
        guard let bundleID = Self.captureApp(key) else { return nil }
        let objects = CA.processObjects(ofApp: bundleID, in: processes)
        // An application that doesn't play now: its processes as they were.
        let tapped = objects.isEmpty ? tap.processes : objects
        guard !tapped.isEmpty else { return nil }
        return (Self.appTapDescription(tapped, uuid: tap.uuid, bundleID: bundleID, deviceUID: tappedDeviceUID,
                                       listening: dormant), tapped)
    }

    /// Sets the aggregate's tap list live: the stereo mix tap first, then the captures' (in
    /// their order).
    func setTapList(_ taps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)]) -> Bool {
        let uids = ([tapUUID] + taps.filter { $0.id != kAudioObjectUnknown && $0.channels > 0 }.map(\.uuid)).map(\.uuidString)
        var list = uids as CFArray
        var address = CA.address(kAudioAggregateDevicePropertyTapList)
        let status = withUnsafeMutablePointer(to: &list) {
            AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0)
        }
        Log.audio.note("tap list set live (%ld taps): %d", uids.count, status)
        return status == noErr
    }

    /// Linear gain per output channel (can be changed live). Channels without an entry play at 1.
    func setChannelGains(_ gains: [Float]) {
        for i in 0..<Self.maxChannels {
            gainsPtr[i] = i < gains.count ? max(0, min(gains[i], 2)) : 1
        }
        pushToRustEngine()
    }

    /// Safety mute: the level (linear; 0: off) above which an output pair goes silent. Live.
    var safetyLimit: Float = 0

    func setSafetyLimit(_ limit: Float) {
        safetyLimit = limit
        if let rustEngine { mc_engine_set_safety_limit(rustEngine, limit) }
    }

    /// The output pairs the safety mute silenced (a bit per pair).
    func safetyTripped() -> UInt64 {
        rustEngine.map { mc_engine_safety_tripped($0) } ?? 0
    }

    func resetSafety(_ pairs: UInt64) {
        if let rustEngine { mc_engine_reset_safety(rustEngine, pairs) }
    }

    /// Output pairs played in mono (a bit per pair; a check). Live.
    var monoPairs: UInt64 = 0

    func setMonoPairs(_ pairs: UInt64) {
        guard pairs != monoPairs else { return }
        monoPairs = pairs
        if let rustEngine { mc_engine_set_mono_pairs(rustEngine, pairs) }
    }

    /// Routing per output channel (can be changed live). Channels without an entry stay silent.
    func setRoutes(_ routes: [ChannelSource]) {
        for i in 0..<Self.maxChannels {
            routesPtr[i] = i < routes.count ? routes[i].rawValue : ChannelSource.off.rawValue
        }
        pushToRustEngine()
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
    static let setupQueue = DispatchQueue(label: "de.masterchain.audio-setup", qos: .userInitiated)

    /// What the first step found out.
    struct BuiltDevices {
        var sampleRate: Double?
        var bufferFrames: UInt32
        var channels: Int
    }

    /// The setup queue, first step: the taps and the aggregate device.
    private func buildDevices(outputDeviceUID: String, capturedUID: String?) throws -> BuiltDevices {
        // Core Audio tears a destroyed aggregate down in the background; one made right after
        // it with the same sub-devices can stay silent: a moment after the last one (here, on
        // the setup queue – nobody waits for it).
        if let destroyed = destroyedOnQueue {
            let wait = 0.5 - Date().timeIntervalSince(destroyed)
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        try createTap(deviceUID: capturedUID)
        try createAggregate(outputDeviceUID: outputDeviceUID)
        // The interface's own inputs (of each sub-device of a chosen aggregate).
        let interfaces = Self.subDevices(of: outputDeviceUID)?.uids ?? [outputDeviceUID]
        deviceInputsPtr.pointee = interfaces.compactMap { CA.deviceID(forUID: $0) }
            .reduce(0) { $0 + CA.channelCount($1, scope: kAudioObjectPropertyScopeInput) }
        return BuiltDevices(sampleRate: CA.double(aggregateID, kAudioDevicePropertyNominalSampleRate).flatMap { $0 > 0 ? $0 : nil },
                            bufferFrames: applyBufferSize(),
                            channels: min(CA.channelCount(aggregateID, scope: kAudioObjectPropertyScopeOutput), Self.maxChannels))
    }

    /// Setup queue only: when it last destroyed an aggregate device.
    private var destroyedOnQueue: Date?
    /// Read by the audio thread: 0 – write silence, leave the engine alone (stopping).
    let ioEnabledPtr: UnsafeMutablePointer<Int32> = {
        let pointer = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        return pointer
    }()

    /// Being set up (on the setup queue); see `setupQueue`.
    private(set) var isSettingUp = false
    /// Raised by every start and stop: a setup that finds it changed was overtaken – what it
    /// made is taken down again.
    private var setupGeneration = 0
    /// A start asked for while one was being set up: it follows.
    private var startAfterSetup: (output: String, capture: String?, all: Bool, before: (() -> Void)?, done: (Error?) -> Void)?
    /// Asked for while setting up (they would change what the setup queue reads): applied after.
    var capturesAfterSetup: [String]?
    var exclusionsAfterSetup: Set<String>?

    /// Starts audio: sets it up on the setup queue and calls `done` on the main thread (nil:
    /// it runs). `before` runs first, on the setup queue (other blocking Core Audio work).
    /// A start while one is being set up replaces it; `stop()` meanwhile cancels it.
    /// `captureUID`: the device whose output is captured; `nil` for the system output.
    /// `captureAll`: everything that plays, on every device.
    func start(outputDeviceUID: String, captureUID: String? = nil, captureAll: Bool = false,
               before: (() -> Void)? = nil, done: @escaping (Error?) -> Void) {
        if isSettingUp {
            setupGeneration += 1
            startAfterSetup = (outputDeviceUID, captureUID, captureAll, before, done)
            return
        }
        stop()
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
                case .success(let value): devices = value
                case .failure(let error): return setupFailed(error, done: done)
                }
                if let rate = devices.sampleRate { sampleRate = rate }
                bufferFrames = devices.bufferFrames
                effects.setSampleRate(sampleRate)
                observeSampleRate()
                var channels = devices.channels
                // The combination: its channels as combined (placeholders for missing interfaces).
                if InterfaceCombination.isCombined(outputDeviceUID), let combination = InterfaceCombination.current, !combination.members.isEmpty {
                    channelMaps.set(outputs: combination.channelMap(inputs: false), inputs: combination.channelMap(inputs: true))
                    channels = min(channelMaps.outputCount.pointee, Self.maxChannels)
                } else {
                    channelMaps.set(outputs: [], inputs: [])
                }
                rustEngine = mc_engine_new(channels, nil, nil)
                pushToRustEngine()
                effects.attach(rustEngine)

                // Second step: the I/O (starting it can block too).
                Self.setupQueue.async { [self] in
                    let started = Result { try startIO() }
                    DispatchQueue.main.async { [self] in
                        guard generation == setupGeneration else { return setupOvertaken() }
                        if case .failure(let error) = started { return setupFailed(error, done: done) }
                        isSettingUp = false
                        isRunning = true
                        // The taps' channels arrive once audio runs: check them a moment later.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                            guard let self, self.isRunning else { return }
                            self.layoutTaps()
                            self.verifyTapLayout()
                        }
                        observeFormatChanges(outputDeviceUID: outputDeviceUID)
                        followMasterChainDevicePlayers()
                        let took = Date().timeIntervalSince(began)
                        if took > 0.2 { Log.audio.note("starting the audio took %.0f ms (off the main thread)", took * 1000) }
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
            guard let self, generation == self.setupGeneration, !self.isSettingUp else { return }
            self.start(outputDeviceUID: next.output, captureUID: next.capture, captureAll: next.all,
                       before: next.before, done: next.done)
        }
    }

    /// Main thread, audio not running (the setup failed or was overtaken): what came meanwhile,
    /// as it is.
    private func takeWhatCameDuringSetup() {
        if let apps = capturesAfterSetup { capturedApps = Array(apps.prefix(Self.maxApps)) }
        if let apps = exclusionsAfterSetup { excludedApps = apps }
        capturesAfterSetup = nil
        exclusionsAfterSetup = nil
    }

    /// Main thread, audio running: the captures and exclusions changed while it was set up.
    private func applyWhatCameDuringSetup() {
        if let apps = capturesAfterSetup {
            capturesAfterSetup = nil
            if setCapturedApps(apps) { onRestartNeeded?("captures changed while starting") }
        }
        if let apps = exclusionsAfterSetup {
            exclusionsAfterSetup = nil
            setExcludedApps(apps)
        }
    }

    /// When an aggregate device was last destroyed (see `settleTime`).
    var lastStop: Date?

    /// Core Audio tears a destroyed aggregate device down in the background; one created right
    /// after it with the same sub-devices (e.g. interface + BlackHole) can stay silent. Stops
    /// and says how long to wait before `start` (at most half a second) – the caller waits
    /// without blocking the main thread.
    func settleTime() -> TimeInterval {
        stop()
        guard let lastStop else { return 0 }
        return max(0, 0.5 - Date().timeIntervalSince(lastStop))
    }

    /// Stops audio. The blocking part – stopping the I/O, destroying the aggregate device and
    /// the taps – runs on the setup queue: stopping the I/O waits for Core Audio's I/O thread,
    /// which can hang for seconds (e.g. while macOS asks for permission to record audio), and
    /// the main thread must not wait for it. The audio thread leaves the engine alone at once;
    /// a start right after comes behind the teardown (the queue is serial).
    /// `waiting`: until it is done (quitting).
    func stop(waiting: Bool = false) {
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
        let listeners = self.listeners
        self.listeners.removeAll()
        let aggregate = aggregateID
        let procID = ioProcID
        let engine = rustEngine
        let tap = tapID
        let appTapIDs = appTaps.map(\.id).filter { $0 != kAudioObjectUnknown }
        if aggregate != kAudioObjectUnknown { lastStop = Date() }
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
            // The I/O has stopped: nothing uses the shared engine any more.
            if let engine { mc_engine_free(engine) }
            if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
            for id in appTapIDs { AudioHardwareDestroyProcessTap(id) }
        }
        if waiting {
            Self.setupQueue.sync(execute: teardown)
        } else {
            Self.setupQueue.async(execute: teardown)
        }
    }

    // MARK: - Setup

    var tapUUID = UUID()

    /// The device whose output is captured (for watching its format).
    var capturedUID: String?

    /// The device the main tap taps (`nil`: all of the Mac's output).
    var tappedDeviceUID: String?

    /// Applications (bundle IDs) rules leave out of the stereo mix: they play as without
    /// MasterChain. Live.
    var excludedApps: Set<String> = []

    /// Capturing every interface (a global tap), not one device.
    var capturesAll = false
    /// Capturing every interface: the processes' devices change without the process list
    /// changing (a tab sent to a MasterChain device) – checked every two seconds.
    var exclusionTimer: Timer?

    /// Places kept free for captures that get a tap of their own later.
    static let freeCapturePlaces = 6

    /// Spare taps, made with the aggregate: dormant taps of no application, for applications
    /// started (or first playing) later – a capture of one, or its dormant tap when it starts,
    /// takes a spare over instead of changing the aggregate's tap list. More would cost a little
    /// for each (Core Audio mixes every tap), for dropouts that are rare anyway.
    static let spareTaps = 3
    /// The target of a spare tap (in `dormantTargets`).
    static let spareTarget = "spare"

    /// An application started while audio runs: its dormant tap a moment later (its helper
    /// processes come one by one; one change of the aggregate for all of them).
    var pendingDormantTaps: DispatchWorkItem?

    /// The result of the last check (`verifyTapLayout`); nil before one.
    var tapLayoutVerified: Bool?

    /// Diagnosis: the aggregate's input channels (the device's, the main tap's, the captures'),
    /// and per capture whether it has a tap, its channels and where they are.
    struct CaptureInfo: Identifiable {
        let key: String
        let tapped: Bool
        /// For a device capture: whether an application plays to the device now.
        let deviceRunning: Bool?
        let channels: Int
        /// Its first channel among the captures' (-1: none).
        let first: Int
        var id: String { key }
    }

    // MARK: - Buffer size

    /// The I/O buffer as it runs (frames).
    var bufferFrames: UInt32 = 0

    // MARK: - Format changes and overloads

    /// Property listeners added by `observeFormatChanges`, removed again in `stop()`. The ones
    /// on the interface must be: unlike the tap and aggregate, it outlives a stop.
    var listeners: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    /// When the audio thread missed its deadline, during the first minute after a start.
    var overloads: [Date] = []
    var startedAt = Date()

    // MARK: - Real-time rendering

    /// Returns pointer + stride for a channel, counted across all buffers.
    @inline(__always)
    static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int) -> SourceChannel? {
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
    static func outputChannel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int)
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

    /// The captured applications as the audio thread sees them (see `appCountPtr`).
    struct AppChannels {
        let count: UnsafeMutablePointer<Int>
        let taps: UnsafeMutablePointer<Int>
        let slots: UnsafeMutablePointer<Int>
        let widths: UnsafeMutablePointer<Int>
        let deviceInputs: UnsafeMutablePointer<Int>
        /// Their channel descriptions for the engine (left and right each).
        let inputs: UnsafeMutablePointer<McInput>
    }

    /// One I/O cycle through the shared engine: it gets the channels where Core Audio has them.
    /// The aggregate's input channels: the device's inputs, the main tap's channels, then the
    /// captures' taps (two channels per application, a device stream's channels).
    static func render(engine: OpaquePointer,
                               input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               tapChannels: Int,
                               apps: AppChannels,
                               inputs: UnsafeMutablePointer<McInput>,
                               outputs: UnsafeMutablePointer<McOutput>,
                               maps: ChannelMaps) {
        func described(_ channel: SourceChannel?) -> McInput {
            guard let channel else { return McInput(data: nil, stride: 1, frames: 0) }
            return McInput(data: channel.data, stride: channel.stride, frames: channel.frames)
        }

        var allInputChannels = 0
        for buffer in input { allInputChannels += Int(buffer.mNumberChannels) }
        // The applications' taps come last.
        // The interface's inputs, then the main tap's channels, then the captures' – counted from
        // the start, so a tap list changed live (its channels arriving a moment later) only
        // leaves the captures silent for a moment, never shifts the main tap.
        let inputChannels = min(apps.deviceInputs.pointee + tapChannels, allInputChannels)
        let appChannels = allInputChannels - inputChannels
        let appCount = min(apps.count.pointee, maxApps)
        for app in 0..<appCount {
            let first = apps.slots[app]
            let width = apps.widths[app]
            if first >= 0, width > 0, first + width <= appChannels {
                // Left and right: its first two channels (a mono one for both).
                apps.inputs[2 * app] = described(Self.channel(input, inputChannels + first))
                apps.inputs[2 * app + 1] = described(Self.channel(input, inputChannels + first + min(width - 1, 1)))
            } else {
                apps.inputs[2 * app] = McInput(data: nil, stride: 1, frames: 0)
                apps.inputs[2 * app + 1] = McInput(data: nil, stride: 1, frames: 0)
            }
        }
        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels, tapChannels: tapChannels)
        let left = described(indices.flatMap { Self.channel(input, $0.left) })
        let right = described(indices.flatMap { Self.channel(input, $0.right) })
        var deviceInputs = min(Mixer.deviceInputCount(totalInputChannels: inputChannels, tapChannels: tapChannels), maxChannels)
        let inputCount = maps.inputCount.pointee
        if maps.outputCount.pointee > 0 {
            // The combination: its inputs in its numbering (a missing interface's are silent).
            let physical = deviceInputs
            deviceInputs = min(inputCount, maxChannels)
            for i in 0..<deviceInputs {
                let p = maps.inputs[i]
                inputs[i] = p >= 0 && p < physical ? described(Self.channel(input, p)) : McInput(data: nil, stride: 1, frames: 0)
            }
        } else {
            for i in 0..<deviceInputs { inputs[i] = described(Self.channel(input, i)) }
        }

        var outputChannels = 0
        for buffer in output { outputChannels += Int(buffer.mNumberChannels) }
        var frames = 0
        let mapped = maps.outputCount.pointee
        let count = min(mapped > 0 ? mapped : outputChannels, maxChannels)
        for c in 0..<count {
            let p = mapped > 0 ? maps.outputs[c] : c
            if p >= 0, let channel = outputChannel(output, p) {
                outputs[c] = McOutput(data: channel.data, stride: channel.stride, frames: channel.frames)
                frames = max(frames, channel.frames)
            } else {
                outputs[c] = McOutput(data: nil, stride: 1, frames: 0)
            }
        }
        if mapped > 0 {
            // A missing interface's channels: written into a buffer nobody plays.
            for c in 0..<count where outputs[c].data == nil {
                outputs[c] = McOutput(data: maps.discard, stride: 1, frames: min(frames, ChannelMaps.discardFrames))
            }
        }
        mc_engine_process(engine, left, right, inputs, deviceInputs, apps.inputs, appCount, outputs, count, frames)
    }
}

/// MasterChain's combination of interfaces as the audio thread sees it (see `channelMaps`):
/// allocated once; changed only while no audio runs.
final class ChannelMaps: @unchecked Sendable {
    static let discardFrames = 8192
    let outputs = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    let inputs = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    let outputCount = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let inputCount = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// Where a missing interface's outputs go.
    let discard = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMaps.discardFrames)

    init() {
        outputs.initialize(repeating: -1, count: StereoRouter.maxChannels)
        inputs.initialize(repeating: -1, count: StereoRouter.maxChannels)
        outputCount.initialize(to: 0)
        inputCount.initialize(to: 0)
        discard.initialize(repeating: 0, count: ChannelMaps.discardFrames)
    }

    func set(outputs newOutputs: [Int], inputs newInputs: [Int]) {
        for i in 0..<StereoRouter.maxChannels {
            outputs[i] = i < newOutputs.count ? newOutputs[i] : -1
            inputs[i] = i < newInputs.count ? newInputs[i] : -1
        }
        outputCount.pointee = min(newOutputs.count, StereoRouter.maxChannels)
        inputCount.pointee = min(newInputs.count, StereoRouter.maxChannels)
    }

    func free() {
        outputs.deallocate()
        inputs.deallocate()
        outputCount.deallocate()
        inputCount.deallocate()
        discard.deallocate()
    }
}
