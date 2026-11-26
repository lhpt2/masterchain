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

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    // Values read live from the real-time thread (no locks, no allocations).
    /// Linear gain per output channel (index = channel - 1).
    private let gainsPtr = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels)
    /// Source per output channel (index = channel - 1), raw `ChannelSource` values.
    private let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    /// Number of channels the tap delivers (L/R are its first two).
    private let tapChannelsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    static let maxChannels = 128
    /// Most applications captured on their own (the engine's limit).
    static let maxApps = Int(MC_MAX_APPS)

    /// Audio thread: how many captures the engine knows (`capturedApps`), how many channels
    /// their taps have in the aggregate (after the main tap's), and per capture the first of
    /// its channels among them (-1: no tap) and how many it has (1: mono, both sides).
    private let appCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    private let appTapCountPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    private let appTapSlotsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    private let appTapWidthsPtr = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxApps)
    /// The interface's own input channels in the aggregate (they come first): where the taps'
    /// channels start, also while captures are added or removed live.
    private let deviceInputsPtr = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// MasterChain's combination of interfaces: per channel the aggregate's channel, -1 for a
    /// missing interface's placeholder (outputs, then inputs); the counts (0: no map).
    private let channelMaps = ChannelMaps()
    private let rustApps = UnsafeMutablePointer<McInput>.allocate(capacity: 2 * StereoRouter.maxApps)

    /// What the input mixes capture on their own, by `MixSource.Kind.key`: applications
    /// ("app:…") and what plays to a device ("device:…", e.g. a browser tab sent to a
    /// MasterChain device); their index is the engine's application index. Changing them takes
    /// a restart (`setCapturedApps`).
    private(set) var capturedApps: [String] = []
    /// Per capture: its tap (unknown: none could be made, e.g. not running when started), the
    /// process objects it taps (applications) and its channels.
    private var appTaps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)] = []

    /// The bundle ID of an application capture ("app:…"), the UID of a device capture.
    /// The bundle ID of an application capture: "app:…" (muted elsewhere, plays through its
    /// mixes), or "listen:…" (only listened to, for its meter: it plays on as before).
    private static func captureApp(_ key: String) -> String? {
        if key.hasPrefix("app:") { return String(key.dropFirst(4)) }
        if key.hasPrefix("listen:") { return String(key.dropFirst(7)) }
        return nil
    }

    private static func isListening(_ key: String) -> Bool { key.hasPrefix("listen:") }

    /// The processes the captures take away from the stereo mix (not the ones only listened to).
    private var mutedCaptureProcesses: [[AudioObjectID]] {
        // Not the dormant taps (no capture: an empty key) either.
        zip(capturedApps, appTaps).filter { !$0.0.isEmpty && !Self.isListening($0.0) }.map(\.1.processes)
    }
    private static func captureDevice(_ key: String) -> String? { key.hasPrefix("device:") ? String(key.dropFirst(7)) : nil }
    /// The processes the main tap leaves out (ourselves and the captured applications).
    private var mainTapExcluded: [AudioObjectID] = []
    /// The input mixes, for the engine (index = mix), and the stereo mix's own sources.
    private var mixes: [InputMix] = []
    private var mainMix = InputMix(name: "")
    /// The Mac's mix (applications in no input mix): linear gain before the routing, balance.
    private var mainGain: Float = 1
    private var mainBalance: (left: Float, right: Float) = (1, 1)

    /// The stereo mix's balance (-1 … 1), live.
    func setMainPan(_ pan: Double) {
        mainBalance = InputMix.balanceGains(pan)
        if let rustEngine { mc_engine_set_balance(rustEngine, -1 /* SIZE_MAX: the stereo mix */, mainBalance.left, mainBalance.right) }
    }

    /// Effect chain per output pair (runs after routing, before volume).
    let effects = EffectEngine()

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

    /// The shared engine (Rust, as on Linux): routing, effect chains, volume.
    /// Made and freed only while no I/O runs.
    private var rustEngine: OpaquePointer?
    // Its channel descriptions per I/O cycle, allocated once (nothing is allocated on the
    // audio thread).
    private let rustInputs = UnsafeMutablePointer<McInput>.allocate(capacity: StereoRouter.maxChannels)
    private let rustOutputs = UnsafeMutablePointer<McOutput>.allocate(capacity: StereoRouter.maxChannels)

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
        stop()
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
    private func pushToRustEngine() {
        guard let rustEngine else { return }
        mc_engine_set_routes(rustEngine, routesPtr, Self.maxChannels)
        mc_engine_set_gains(rustEngine, gainsPtr, Self.maxChannels)
        pushMixes()
    }

    /// The input mixes and their sources to the engine (all its places: unused ones off).
    private func pushMixes() {
        guard let rustEngine else { return }
        let sources = InputMixStorage.sources(mixes + [mainMix])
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
        mc_engine_set_main_gain(rustEngine, mainGain)
        mc_engine_set_balance(rustEngine, -1 /* SIZE_MAX: the stereo mix */, mainBalance.left, mainBalance.right)
        let index = Dictionary(sources.enumerated().map { ($1.chainKey, $0) }, uniquingKeysWith: { first, _ in first })
        for mixIndex in 0...Int(MC_MAX_MIXES) {
            let isMain = mixIndex == Int(MC_MAIN_MIX)
            guard isMain || mixIndex < mixes.count else {
                mc_engine_set_mix(rustEngine, mixIndex, false, 0, 0, nil, 0)
                continue
            }
            let mix = isMain ? mainMix : mixes[mixIndex]
            let soloInMix = mix.hasSoloedSource
            let entries: [McMixSource] = mix.sources.prefix(InputMix.maxSources).compactMap { source -> McMixSource? in
                guard let k = index[source.chainKey] else { return nil }
                let gains = source.channelGains(soloInMix: soloInMix)
                return McMixSource(source: UInt32(k), gain_left: gains.left, gain_right: gains.right)
            }
            if !isMain {
                let balance = InputMix.balanceGains(mix.pan)
                mc_engine_set_balance(rustEngine, mixIndex, balance.left, balance.right)
            }
            if isMain {
                // Its gain is the stereo mix's own (set with setMainGain); never on pairs itself.
                mc_engine_set_mix(rustEngine, mixIndex, !entries.isEmpty, 1, 0, entries, entries.count)
            } else {
                mc_engine_set_mix(rustEngine, mixIndex, true, mix.gain(soloAmongMixes: mixes.contains(where: \.solo)),
                                  mix.outputPairMask, entries, entries.count)
                mc_engine_set_mix_routes(rustEngine, mixIndex, mix.routeMask(InputMix.RouteBit.leftToLeft),
                                         mix.routeMask(InputMix.RouteBit.leftToRight), mix.routeMask(InputMix.RouteBit.rightToLeft),
                                         mix.routeMask(InputMix.RouteBit.rightToRight))
            }
        }
    }

    /// The input mixes (can be changed live; their applications are set with
    /// `setCapturedApps`).
    func setMixes(_ mixes: [InputMix], main: InputMix) {
        self.mixes = Array(mixes.prefix(Int(MC_MAX_MIXES)))
        mainMix = main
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
                NSLog("MasterChain: the tap of %@ could not take the device made anew", uid)
                return false
            }
            appTaps[index].channels = channels
            retapped += 1
        }
        if retapped > 0 {
            layoutTaps()
            NSLog("MasterChain: %ld taps of %@ took the device made anew (live)", retapped, uid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.isRunning else { return }
                self.layoutTaps()
                self.verifyTapLayout()
            }
        }
        return true
    }

    /// Mix sources' input gains (linear, by chain key: before their chains), live.
    private var sourceInputGains: [String: Float] = [:]

    func setSourceInputGains(_ gains: [String: Float]) {
        guard gains != sourceInputGains else { return }
        sourceInputGains = gains
        pushMixes()
    }

    /// The Mac's mix's gain (volume, mute), live.
    func setMainGain(_ gain: Float) {
        mainGain = max(0, gain)
        if let rustEngine { mc_engine_set_main_gain(rustEngine, mainGain) }
    }

    /// Main thread: the Mac's mix's peaks (left, right, linear) since the last call.
    func takeMainMeters() -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_main_meters(rustEngine, &left, &right)
        return (left, right)
    }

    /// Main thread: a capture's peaks as captured (by its key) since the last call.
    func takeCaptureMeters(_ key: String) -> (left: Float, right: Float) {
        guard let rustEngine, let index = capturedApps.firstIndex(of: key) else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_app_meters(rustEngine, index, &left, &right)
        return (left, right)
    }

    /// Main thread: a mix source's peaks after its chain (left, right, linear) since the last
    /// call (index in `InputMixStorage.sources`).
    func takeSourceMeters(_ index: Int) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_source_meters(rustEngine, index, &left, &right)
        return (left, right)
    }

    /// Main thread: every output channel's peak (after its volume, linear) since the last call.
    func takeChannelMeters() -> [Float] {
        guard let rustEngine else { return [] }
        var peaks = [Float](repeating: 0, count: Self.maxChannels)
        let n = peaks.withUnsafeMutableBufferPointer { mc_engine_take_channel_meters(rustEngine, $0.baseAddress, $0.count) }
        return Array(peaks.prefix(n))
    }

    /// Main thread: an input mix's peaks (left, right, linear) since the last call.
    func takeMixMeters(_ index: Int) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_mix_meters(rustEngine, index, &left, &right)
        return (left, right)
    }

    /// What the input mixes capture on their own (`MixSource.Kind.key`s of applications and
    /// devices). Returns whether audio must be started anew for them to be captured (it is
    /// running and they changed).
    func setCapturedApps(_ apps: [String]) -> Bool {
        let apps = Array(apps.prefix(Self.maxApps))
        // The same ones in another order (a source moved to another mix): the taps stay as
        // they are (the engine finds each by its key).
        guard Set(apps) != Set(capturedApps.filter { !$0.isEmpty }) else { return false }
        if isRunning, updateCapturesLive(apps) {
            pushMixes()
            return false
        }
        // Only applications listened to for their meters changed, and Core Audio didn't take it
        // live: no meters for them rather than setting audio up anew.
        let real = { (keys: [String]) in Set(keys.filter { !$0.isEmpty && !Self.isListening($0) }) }
        if isRunning, real(apps) == real(capturedApps) { return false }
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
    /// - A new capture of the same application or device (e.g. an application moved from the
    ///   stereo mix, where it was only listened to, into a mix – or back) takes over that tap:
    ///   only its description changes (muted or not, its processes).
    /// - Only a capture with nothing to take over gets a new tap (the tap list changes).
    /// A removed capture keeps its place, so the others keep their engine index.
    /// Returns false if Core Audio didn't take it (then audio is set up anew).
    private func updateCapturesLive(_ wanted: [String]) -> Bool {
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
                NSLog("MasterChain: the tap of %@ could not be taken over or set dormant", key)
                for id in added { AudioHardwareDestroyProcessTap(id) }
                return false
            }
            taps[index].processes = description.processes
            taps[index].channels = CA.tapChannelCount(taps[index].id) ?? taps[index].channels
        }
        if !added.isEmpty || !removed.isEmpty {
            guard setTapList(taps) else {
                for id in added { AudioHardwareDestroyProcessTap(id) }
                NSLog("MasterChain: the aggregate didn't take the new tap list; audio is set up anew")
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
        NSLog("MasterChain: captures changed live (%ld new taps, %ld taken over, %ld dormant, %ld removed; tap list %@)",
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
    private var dormantTargets: [Int: String] = [:]

    /// What a capture taps: the application (whether captured or only listened to) or device.
    private static func target(_ key: String) -> String {
        if let bundleID = captureApp(key) { return "app:" + bundleID }
        return key
    }

    /// The description of a capture's tap (kept: its UUID): muted elsewhere when captured, not
    /// muted when only listened to or dormant. Nil if there is nothing to tap now.
    private func description(for key: String, tap: (id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int),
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
                                       listening: dormant || Self.isListening(key)), tapped)
    }

    /// Sets the aggregate's tap list live: the stereo mix tap first, then the captures' (in
    /// their order).
    private func setTapList(_ taps: [(id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)]) -> Bool {
        let uids = ([tapUUID] + taps.filter { $0.id != kAudioObjectUnknown && $0.channels > 0 }.map(\.uuid)).map(\.uuidString)
        var list = uids as CFArray
        var address = CA.address(kAudioAggregateDevicePropertyTapList)
        let status = withUnsafeMutablePointer(to: &list) {
            AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(MemoryLayout<CFArray>.size), $0)
        }
        NSLog("MasterChain: tap list set live (%ld taps): %d", uids.count, status)
        return status == noErr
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

    /// `captureUID`: the device whose output is captured; `nil` for the system output.
    /// `captureAll`: everything that plays, on every device.
    func start(outputDeviceUID: String, captureUID: String? = nil, captureAll: Bool = false) throws {
        stop()
        // Core Audio tears a destroyed aggregate device down in the background; one created
        // right after it with the same sub-devices (e.g. interface + BlackHole) can stay
        // silent. So after a recent stop, wait a moment (at most half a second).
        if let lastStop {
            let wait = 0.5 - Date().timeIntervalSince(lastStop)
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        do {
            // Every device: a global stereo tap (no device of its own to follow).
            capturesAll = captureAll
            try createTap(deviceUID: captureAll ? nil : (captureUID ?? CA.defaultOutputDeviceUID()))
            capturedUID = captureAll ? nil : (captureUID ?? CA.defaultOutputDeviceUID())
            try createAggregate(outputDeviceUID: outputDeviceUID)
            // The interface's own inputs (of each sub-device of a chosen aggregate).
            let interfaces = Self.subDevices(of: outputDeviceUID)?.uids ?? [outputDeviceUID]
            deviceInputsPtr.pointee = interfaces.compactMap { CA.deviceID(forUID: $0) }
                .reduce(0) { $0 + CA.channelCount($1, scope: kAudioObjectPropertyScopeInput) }
            readSampleRate()
            effects.setSampleRate(sampleRate)
            observeSampleRate()
            applyBufferSize()
            var channels = min(CA.channelCount(aggregateID, scope: kAudioObjectPropertyScopeOutput), Self.maxChannels)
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
            try startIO()
            // The taps' channels arrive once audio runs: check them a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.isRunning else { return }
                self.layoutTaps()
                self.verifyTapLayout()
            }
            observeFormatChanges(outputDeviceUID: outputDeviceUID)
            followMasterChainDevicePlayers()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    /// When an aggregate device was last destroyed (see `start`).
    private var lastStop: Date?

    func stop() {
        pendingDormantTaps?.cancel()
        pendingDormantTaps = nil
        exclusionTimer?.invalidate()
        exclusionTimer = nil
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
        effects.attach(nil)
        if let rustEngine { mc_engine_free(rustEngine) }
        rustEngine = nil

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        destroyAppTaps()
        isRunning = false
    }

    // MARK: - Setup

    private var tapUUID = UUID()

    /// The device whose output is captured (for watching its format).
    private var capturedUID: String?

    /// The device the main tap taps (`nil`: all of the Mac's output).
    private var tappedDeviceUID: String?

    private func mainTapDescription(excluding exclude: [AudioObjectID]) -> CATapDescription {
        let description: CATapDescription
        if let outputUID = tappedDeviceUID {
            // Tap the system output device's first stream as it is. A stereo mixdown would
            // average a multichannel device's channels – on a 4-channel interface (apps playing
            // on 1/2, 3/4 empty) that halves the level (-6 dB).
            description = CATapDescription(excludingProcesses: exclude, deviceUID: outputUID, stream: 0)
        } else {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        }
        description.uuid = tapUUID
        description.name = "MasterChain Tap"
        description.isPrivate = true
        // Mute the apps' original output while we are tapping –
        // we play the signal ourselves (on all routed channels).
        description.muteBehavior = .mutedWhenTapped
        return description
    }

    /// A captured application's tap: a stereo mixdown of its processes, muted elsewhere.
    /// Only what it plays to the captured output (`deviceUID`, the system output): what it sends
    /// elsewhere – e.g. browser tabs sent to a MasterChain device – isn't taken (or muted) here.
    /// `listening`: not muted (only for its meter).
    private static func appTapDescription(_ processes: [AudioObjectID], uuid: UUID, bundleID: String,
                                          deviceUID: String?, listening: Bool = false) -> CATapDescription {
        let description = deviceUID.map { CATapDescription(processes: processes, deviceUID: $0, stream: 0) }
            ?? CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = uuid
        description.name = "MasterChain Tap (\(bundleID))"
        description.isPrivate = true
        description.muteBehavior = listening ? .unmuted : .mutedWhenTapped
        return description
    }

    /// The processes the main tap leaves out: ourselves and the captured applications'.
    private func excludedProcesses(_ appProcesses: [[AudioObjectID]]) -> [AudioObjectID] {
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        // And the applications rules leave out of the stereo mix.
        let processes = excludedApps.isEmpty ? [] : CA.audioProcesses()
        let ruled = excludedApps.flatMap { CA.processObjects(ofApp: $0, in: processes) }
        return own + Array(Set(appProcesses.flatMap { $0 } + onMasterChainDevices() + ruled)).sorted()
    }

    /// Applications (bundle IDs) rules leave out of the stereo mix: they play as without
    /// MasterChain. Live.
    private var excludedApps: Set<String> = []

    func setExcludedApps(_ apps: Set<String>) {
        guard apps != excludedApps else { return }
        excludedApps = apps
        refreshExclusions()
    }

    /// The stereo mix's tap leaves out what it should now (live).
    private func refreshExclusions() {
        guard isRunning, tapID != kAudioObjectUnknown else { return }
        let excluded = excludedProcesses(mutedCaptureProcesses)
        if excluded != mainTapExcluded, Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
            mainTapExcluded = excluded
        }
    }

    /// Capturing every interface: the processes that play only to MasterChain devices (a
    /// browser's tab sent to one, an app set to one) – their devices are captured on their own,
    /// the global tap would take them a second time. A process that plays elsewhere too stays in
    /// it (the global tap can only leave out whole processes): what it sends to a MasterChain
    /// device is then in the stereo mix too (the mixer says so, see
    /// `MasterChainDevices.alsoPlayingElsewhere`).
    private func onMasterChainDevices() -> [AudioObjectID] {
        guard capturesAll else { return [] }
        return CA.audioProcessInfos().filter { process in
            !process.outputDevices.isEmpty && process.outputDevices.allSatisfy { $0.hasPrefix(MasterChainDevices.uidPrefix) }
        }.map(\.object)
    }

    /// Capturing every interface (a global tap), not one device.
    private var capturesAll = false
    /// Capturing every interface: the processes' devices change without the process list
    /// changing (a tab sent to a MasterChain device) – checked every two seconds.
    private var exclusionTimer: Timer?

    private func followMasterChainDevicePlayers() {
        exclusionTimer?.invalidate()
        exclusionTimer = nil
        guard capturesAll else { return }
        exclusionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.isRunning, self.tapID != kAudioObjectUnknown else { return }
            let excluded = self.excludedProcesses(self.mutedCaptureProcesses)
            if excluded != self.mainTapExcluded, Self.update(tap: self.tapID, self.mainTapDescription(excluding: excluded)) {
                self.mainTapExcluded = excluded
            }
        }
    }

    private func createTap(deviceUID: String?) throws {
        tappedDeviceUID = deviceUID
        createAppTaps()
        tapUUID = UUID()
        mainTapExcluded = excludedProcesses(mutedCaptureProcesses)
        let description = mainTapDescription(excluding: mainTapExcluded)
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), String(localized: "Create process tap"))
        tapID = id
        tapChannelsPtr.pointee = CA.tapChannelCount(id) ?? 2
    }

    /// One tap per capture: an application's processes (those that can't be tapped now get
    /// none: audio is set up anew once they play, see `followAppProcesses`), or whatever plays
    /// to a device (muted there: it plays through its mixes only).
    private func createAppTaps() {
        let processes = CA.audioProcesses()
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        // Set up anew: no dormant taps, the free places closed (the engine finds each capture by
        // its key).
        capturedApps.removeAll { $0.isEmpty }
        dormantTargets = [:]
        appTaps = capturedApps.map { key in makeTap(for: key, processes: processes, own: own) }
        addDormantTaps(processes: processes, own: own)
        layoutTaps()
        for (key, tap) in zip(capturedApps, appTaps) {
            NSLog("MasterChain: capture %@: tap %u, %ld channels", key, tap.id, tap.channels)
        }
    }

    /// Places kept free for captures that get a tap of their own later.
    private static let freeCapturePlaces = 6

    /// Spare taps, made with the aggregate: dormant taps of no application, for applications
    /// started (or first playing) later – a capture of one, or its dormant tap when it starts,
    /// takes a spare over instead of changing the aggregate's tap list. More would cost a little
    /// for each (Core Audio mixes every tap), for dropouts that are rare anyway.
    private static let spareTaps = 3
    /// The target of a spare tap (in `dormantTargets`).
    private static let spareTarget = "spare"

    private var spareCount: Int { dormantTargets.values.filter { $0 == Self.spareTarget }.count }

    /// What could get a dormant tap now: the running applications that use audio and the
    /// MasterChain devices, without a tap (captured or dormant).
    private func dormantCandidates(processes: [(object: AudioObjectID, bundleID: String)]) -> [String] {
        let ownBundle = Bundle.main.bundleIdentifier
        let captured = Set(capturedApps.filter { !$0.isEmpty }.map(Self.target)).union(dormantTargets.values)
        var targets: [String] = []
        // Applications with a window (their helpers belong to them) that Core Audio knows.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, bundleID != ownBundle,
                  !CA.processObjects(ofApp: bundleID, in: processes).isEmpty else { continue }
            let target = "app:" + bundleID
            if !captured.contains(target), !targets.contains(target) { targets.append(target) }
        }
        // MasterChain devices: a tab or an app's output may be sent there any time.
        for device in MasterChainDevices.usable() {
            let target = "device:" + device.uid
            if !captured.contains(target) { targets.append(target) }
        }
        return targets
    }

    /// Makes dormant taps for these (as many as there is room for), at the end of the captures'
    /// places; returns the new taps' IDs.
    @discardableResult
    private func makeDormantTaps(_ targets: [String], processes: [(object: AudioObjectID, bundleID: String)],
                                 own: [AudioObjectID]) -> [AudioObjectID] {
        let room = max(0, Self.maxApps - capturedApps.count - Self.freeCapturePlaces)
        var made: [AudioObjectID] = []
        for target in targets.prefix(room) {
            let uuid = UUID()
            guard let tapDescription = description(for: target, tap: (id: AudioObjectID(kAudioObjectUnknown), uuid: uuid, processes: [], channels: 0),
                                                   dormant: true, processes: processes, own: own) else { continue }
            var id = AudioObjectID(kAudioObjectUnknown)
            guard AudioHardwareCreateProcessTap(tapDescription.description, &id) == noErr, id != kAudioObjectUnknown else { continue }
            let channels = CA.tapChannelCount(id) ?? 2
            capturedApps.append("")
            appTaps.append((id: id, uuid: uuid, processes: tapDescription.processes, channels: channels))
            dormantTargets[appTaps.count - 1] = target
            made.append(id)
        }
        return made
    }

    /// Dormant taps, made with the aggregate: one for every running application that uses audio
    /// and every MasterChain device, not captured now – a capture of one of them later takes its
    /// tap over, and the aggregate (and what plays through it) isn't reconfigured even then.
    private func addDormantTaps(processes: [(object: AudioObjectID, bundleID: String)], own: [AudioObjectID]) {
        makeDormantTaps(dormantCandidates(processes: processes) + Array(repeating: Self.spareTarget, count: Self.spareTaps),
                        processes: processes, own: own)
        if !dormantTargets.isEmpty {
            NSLog("MasterChain: %ld dormant taps (%ld spare) made with the aggregate (later captures change nothing)",
                  dormantTargets.count, spareCount)
        }
    }

    /// An application started while audio runs: its dormant tap a moment later (its helper
    /// processes come one by one; one change of the aggregate for all of them).
    private var pendingDormantTaps: DispatchWorkItem?

    private func scheduleDormantTapsForNewApps() {
        pendingDormantTaps?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.addDormantTapsForNewApps() }
        pendingDormantTaps = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// The applications that started since audio was set up (and use audio) get their dormant
    /// tap now – the aggregate changes once, when the application starts, not later when it is
    /// first captured.
    private func addDormantTapsForNewApps() {
        guard isRunning, aggregateID != kAudioObjectUnknown, tapID != kAudioObjectUnknown else { return }
        let processes = CA.audioProcesses()
        let candidates = dormantCandidates(processes: processes)
        guard !candidates.isEmpty else { return }
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        // First the spare taps: they take applications over (the tap list stays).
        var remaining: [String] = []
        var spared = 0
        for target in candidates {
            guard target.hasPrefix("app:"),
                  let index = dormantTargets.first(where: { $0.value == Self.spareTarget && capturedApps[$0.key].isEmpty })?.key,
                  let description = description(for: target, tap: appTaps[index], dormant: true, processes: processes, own: own),
                  Self.update(tap: appTaps[index].id, description.description),
                  CA.tapDescription(appTaps[index].id)?.muteBehavior == .unmuted else {
                remaining.append(target)
                continue
            }
            appTaps[index].processes = description.processes
            appTaps[index].channels = CA.tapChannelCount(appTaps[index].id) ?? appTaps[index].channels
            dormantTargets[index] = target
            spared += 1
        }
        if spared > 0 {
            layoutTaps()
            NSLog("MasterChain: %ld applications started meanwhile took spare taps (tap list unchanged)", spared)
        }
        guard !remaining.isEmpty else { return }
        let saved = (capturedApps, appTaps, dormantTargets)
        // The tap list changes anyway: the spare taps are made up again too.
        let made = makeDormantTaps(remaining + Array(repeating: Self.spareTarget, count: max(0, Self.spareTaps - spareCount)),
                                   processes: processes, own: own)
        guard !made.isEmpty else { return }
        guard setTapList(appTaps) else {
            // Core Audio didn't take it: as before (the application gets a tap when captured).
            for id in made { AudioHardwareDestroyProcessTap(id) }
            (capturedApps, appTaps, dormantTargets) = saved
            return
        }
        layoutTaps()
        NSLog("MasterChain: %ld dormant taps for applications started meanwhile", made.count)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isRunning else { return }
            self.layoutTaps()
            self.verifyTapLayout()
        }
    }

    /// A capture's tap: an application's processes, or whatever plays to a device (muted there:
    /// it plays through its mixes only). Unknown ID if it can't be made (e.g. the application
    /// doesn't play yet; an empty key: a free place).
    private func makeTap(for key: String, processes: [(object: AudioObjectID, bundleID: String)],
                         own: [AudioObjectID]) -> (id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int) {
        let uuid = UUID()
        var id = AudioObjectID(kAudioObjectUnknown)
        if key.isEmpty { return (id: id, uuid: uuid, processes: [], channels: 0) }
        if let deviceUID = Self.captureDevice(key) {
            if CA.deviceID(forUID: deviceUID) != nil {
                let description = CATapDescription(excludingProcesses: own, deviceUID: deviceUID, stream: 0)
                description.uuid = uuid
                description.name = "MasterChain Tap (\(deviceUID))"
                description.isPrivate = true
                description.muteBehavior = .mutedWhenTapped
                if AudioHardwareCreateProcessTap(description, &id) != noErr { id = AudioObjectID(kAudioObjectUnknown) }
            }
            let channels = id == kAudioObjectUnknown ? 0 : (CA.tapChannelCount(id) ?? 2)
            return (id: id, uuid: uuid, processes: [], channels: channels)
        }
        let bundleID = Self.captureApp(key) ?? key
        let objects = CA.processObjects(ofApp: bundleID, in: processes)
        if !objects.isEmpty {
            let description = Self.appTapDescription(objects, uuid: uuid, bundleID: bundleID, deviceUID: tappedDeviceUID,
                                                     listening: Self.isListening(key))
            if AudioHardwareCreateProcessTap(description, &id) != noErr { id = AudioObjectID(kAudioObjectUnknown) }
        }
        // A device's stream may have more channels than two (its first two are left/right).
        let channels = id == kAudioObjectUnknown ? 0 : (CA.tapChannelCount(id) ?? 2)
        return (id: id, uuid: uuid, processes: id == kAudioObjectUnknown ? [] : objects, channels: channels)
    }

    /// Where each capture's channels are among the taps' (in the aggregate's tap list, after
    /// the main tap), for the audio thread.
    /// In the order the aggregate reports its taps (read back when it is running): their
    /// channels come in that order after the main tap's.
    private func layoutTaps() {
        let active = (0..<appTaps.count).filter { appTaps[$0].id != kAudioObjectUnknown && appTaps[$0].channels > 0 }
        let reported = aggregateTapOrder()
        // The captures by the aggregate's order; ones it doesn't report (yet) in ours, after them.
        let ordered = active.sorted { a, b in
            let ia = reported.firstIndex(of: appTaps[a].uuid.uuidString) ?? Int.max
            let ib = reported.firstIndex(of: appTaps[b].uuid.uuidString) ?? Int.max
            return ia != ib ? ia < ib : a < b
        }
        if !reported.isEmpty, ordered != active {
            NSLog("MasterChain: the aggregate lists the taps in another order than they were given; following it")
        }
        for app in 0..<Self.maxApps {
            appTapSlotsPtr[app] = -1
            appTapWidthsPtr[app] = 0
        }
        var offset = 0
        for app in ordered where app < Self.maxApps {
            appTapSlotsPtr[app] = offset
            appTapWidthsPtr[app] = appTaps[app].channels
            offset += appTaps[app].channels
        }
        appTapCountPtr.pointee = offset
        appCountPtr.pointee = appTaps.count
    }

    /// The UIDs of the aggregate's taps in its own order (empty if it can't tell), the main
    /// tap's included.
    private func aggregateTapOrder() -> [String] {
        guard aggregateID != kAudioObjectUnknown else { return [] }
        var address = CA.address(kAudioAggregateDevicePropertyTapList)
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        var value: Unmanaged<CFArray>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value, let uids = value.takeRetainedValue() as? [String] else { return [] }
        return uids
    }

    /// Checks what the aggregate delivers against what the IOProc expects: its input streams'
    /// channels end with the main tap's, then the captures' in their order. Logged (the
    /// diagnosis shows it too).
    @discardableResult
    func verifyTapLayout() -> Bool {
        guard aggregateID != kAudioObjectUnknown else { return false }
        let streams = CA.streamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput)
        var expected = [tapChannelsPtr.pointee]
        let order = (0..<min(appTaps.count, Self.maxApps)).filter { appTapSlotsPtr[$0] >= 0 }.sorted { appTapSlotsPtr[$0] < appTapSlotsPtr[$1] }
        expected += order.map { appTaps[$0].channels }
        let fits = streams.count >= expected.count && Array(streams.suffix(expected.count)) == expected
            && streams.dropLast(expected.count).reduce(0, +) == deviceInputsPtr.pointee
        NSLog("MasterChain: input streams %@, expected the interface's %ld channels then %@: %@",
              streams.description, deviceInputsPtr.pointee, expected.description, fits ? "as expected" : "DIFFERENT")
        tapLayoutVerified = fits
        return fits
    }

    /// The result of the last check (`verifyTapLayout`); nil before one.
    private(set) var tapLayoutVerified: Bool?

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

    func captureDiagnosis() -> (inputChannels: Int, mainTapChannels: Int, captureChannels: Int, captures: [CaptureInfo],
                                layoutVerified: Bool?) {
        let inputs = aggregateID == kAudioObjectUnknown ? 0 : CA.channelCount(aggregateID, scope: kAudioObjectPropertyScopeInput)
        let captures = zip(capturedApps, appTaps).enumerated().map { index, pair in
            CaptureInfo(key: pair.0.isEmpty ? dormantTargets[index].map { $0 == Self.spareTarget ? "(spare)" : "(dormant) " + $0 } ?? "(free)" : pair.0,
                        tapped: pair.1.id != kAudioObjectUnknown,
                        deviceRunning: Self.captureDevice(pair.0).flatMap { CA.deviceID(forUID: $0) }
                            .map { CA.uint32($0, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0 },
                        channels: pair.1.channels,
                        first: index < Self.maxApps ? appTapSlotsPtr[index] : -1)
        }
        return (inputs, tapChannelsPtr.pointee, appTapCountPtr.pointee, captures, tapLayoutVerified)
    }

    private func destroyAppTaps() {
        for tap in appTaps where tap.id != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap.id) }
        appTaps = []
        dormantTargets = [:]
        appTapCountPtr.pointee = 0
        appCountPtr.pointee = 0
    }

    /// Sets a tap's description anew (its processes change live).
    private static func update(tap: AudioObjectID, _ description: CATapDescription) -> Bool {
        var address = CA.address(kAudioTapPropertyDescription)
        var value = description
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        } == noErr
    }

    /// Applications started or quit (or opened helpers): their taps and the main tap's
    /// exclusions follow live; an application that had no tap and now plays takes a restart.
    private func followAppProcesses() {
        guard isRunning, !appTaps.isEmpty else { return }
        let processes = CA.audioProcesses()
        var restart = false
        for (index, key) in capturedApps.enumerated() where index < appTaps.count {
            // Device captures don't follow processes.
            guard let bundleID = Self.captureApp(key) else { continue }
            let objects = CA.processObjects(ofApp: bundleID, in: processes)
            let tap = appTaps[index]
            if tap.id == kAudioObjectUnknown {
                if !objects.isEmpty {
                    NSLog("MasterChain: %@ plays now (it had no tap)", bundleID)
                    // Its tap now, live (a restart if Core Audio doesn't take it).
                    let own = CA.processObject(for: getpid()).map { [$0] } ?? []
                    let made = makeTap(for: key, processes: processes, own: own)
                    var taps = appTaps
                    taps[index] = made
                    if made.id != kAudioObjectUnknown, setTapList(taps) {
                        appTaps = taps
                        layoutTaps()
                    } else {
                        if made.id != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(made.id) }
                        restart = true
                    }
                }
                continue
            }
            guard objects != tap.processes else { continue }
            if Self.update(tap: tap.id, Self.appTapDescription(objects, uuid: tap.uuid, bundleID: bundleID, deviceUID: tappedDeviceUID,
                                                               listening: Self.isListening(key))) {
                NSLog("MasterChain: %@ now has %ld audio processes (tap updated)", bundleID, objects.count)
                appTaps[index].processes = objects
            } else {
                NSLog("MasterChain: the tap of %@ could not follow its processes", bundleID)
                restart = true
            }
        }
        let excluded = excludedProcesses(mutedCaptureProcesses)
        if excluded != mainTapExcluded {
            if Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
                mainTapExcluded = excluded
            } else {
                NSLog("MasterChain: the main tap could not follow the captured processes")
                restart = true
            }
        }
        if restart { onRestartNeeded?("applications of the input mixes") }
    }

    /// The interfaces MasterChain plays on for an output device: an aggregate's sub-devices,
    /// the combination's interfaces that are there – or, none of them there, the system output
    /// only for its clock (every channel of the combination is a placeholder then) – or nil for
    /// an ordinary device.
    static func subDevices(of uid: String) -> (uids: [String], main: String)? {
        if InterfaceCombination.isCombined(uid), let combination = InterfaceCombination.current, !combination.members.isEmpty {
            var uids = combination.presentUIDs
            if uids.isEmpty {
                let fallback = CA.defaultOutputDeviceUID().flatMap { candidate -> String? in
                    guard !InterfaceCombination.isCombined(candidate), CA.aggregateSubDevices(ofUID: candidate) == nil,
                          !candidate.hasPrefix(MasterChainDevices.uidPrefix) else { return nil }
                    return candidate
                } ?? CA.outputDevices().first { !InterfaceCombination.isCombined($0.uid) && CA.aggregateSubDevices(ofUID: $0.uid) == nil }?.uid
                guard let fallback else { return nil }
                uids = [fallback]
            }
            let main = combination.clockUID.flatMap { uids.contains($0) ? $0 : nil } ?? uids[0]
            return (uids, main)
        }
        return CA.aggregateSubDevices(ofUID: uid)
    }

    private func createAggregate(outputDeviceUID: String) throws {
        // An aggregate device can't contain another one: if the chosen device is an aggregate
        // (e.g. interface + BlackHole), use its sub-devices directly, in the same order (so the
        // channels stay the same), with its clock device as main and drift compensation for
        // the others.
        let subDevices: [[String: Any]]
        let main: String
        if let aggregate = Self.subDevices(of: outputDeviceUID) {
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
            // The main tap first, then the applications' (the IOProc finds their channels in
            // this order, after the device's inputs).
            kAudioAggregateDeviceTapListKey: ([tapUUID] + appTaps.filter { $0.id != kAudioObjectUnknown && $0.channels > 0 }.map(\.uuid)).map {
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: $0.uuidString] as [String: Any]
            },
        ]

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), String(localized: "Create aggregate device"))
        aggregateID = id
    }

    private func startIO() throws {
        let tapChannelsPtr = self.tapChannelsPtr
        guard let rustEngine = self.rustEngine else {
            throw CoreAudioError(operation: String(localized: "Start audio"), status: -1)
        }
        let rustInputs = self.rustInputs
        let rustOutputs = self.rustOutputs
        let maps = self.channelMaps
        let apps = AppChannels(count: appCountPtr, taps: appTapCountPtr, slots: appTapSlotsPtr, widths: appTapWidthsPtr,
                               deviceInputs: deviceInputsPtr, inputs: rustApps)

        var procID: AudioDeviceIOProcID?
        // No dispatch queue: the block then runs on Core Audio's own real-time I/O thread. On a
        // queue it would wait for an ordinary thread, which misses deadlines when the Mac is
        // busy (e.g. right after login).
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            Self.render(engine: rustEngine, input: input, output: output, tapChannels: tapChannelsPtr.pointee,
                        apps: apps, inputs: rustInputs, outputs: rustOutputs, maps: maps)
        }, String(localized: "Create IOProc"))
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), String(localized: "Start audio"))
    }

    // MARK: - Buffer size

    /// The I/O buffer as it runs (frames).
    private(set) var bufferFrames: UInt32 = 0

    /// Real-time mode (Settings → Audio): the small buffer chosen there – low latency, more work
    /// per second for the Mac. Otherwise the device's own.
    private func applyBufferSize() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: GraphicsLoad.realtimeKey) {
            let wanted = UInt32(clamping: max(defaults.integer(forKey: "realtimeBufferFrames"), 0))
            let frames = wanted > 0 ? wanted : 128
            let range = CA.bufferFrameRange(aggregateID) ?? frames...frames
            CA.setUInt32(aggregateID, kAudioDevicePropertyBufferFrameSize, min(max(frames, range.lowerBound), range.upperBound))
        }
        bufferFrames = CA.uint32(aggregateID, kAudioDevicePropertyBufferFrameSize)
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

    /// The interface plays at another sample rate: the aggregate device follows it (it usually
    /// does on its own; else it is set), then the engine and plugins (`observeSampleRate`). If
    /// the aggregate isn't at the new rate a moment later, audio is set up anew.
    private func followInterfaceRate(_ rate: Double, of uid: String, aggregate: AudioObjectID,
                                     restart: @escaping (String) -> Void) {
        guard aggregateID == aggregate else { return }
        NSLog("MasterChain: %@ now plays at %.0f Hz; following live", uid, rate)
        if CA.double(aggregate, kAudioDevicePropertyNominalSampleRate) != rate {
            CA.setDouble(aggregate, kAudioDevicePropertyNominalSampleRate, rate)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isRunning, self.aggregateID == aggregate else { return }
            guard CA.double(aggregate, kAudioDevicePropertyNominalSampleRate) == rate else {
                NSLog("MasterChain: the aggregate device didn't take %.0f Hz", rate)
                restart("sample rate of \(uid)")
                return
            }
            // Missed by the aggregate's own listener (it was at the rate already): now.
            if self.sampleRate != rate {
                self.readSampleRate()
                self.effects.setSampleRate(self.sampleRate)
                self.onSampleRateChange?(self.sampleRate)
            }
            // The taps' channels may have moved meanwhile.
            self.layoutTaps()
            self.verifyTapLayout()
            NSLog("MasterChain: now at %.0f Hz (live)", rate)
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
        let interfaces = Self.subDevices(of: outputDeviceUID)?.uids ?? [outputDeviceUID]
        var watched = Set(interfaces)
        if let captured = capturedUID { watched.insert(captured) } // the tapped one
        for uid in watched {
            guard let device = CA.deviceID(forUID: uid) else { continue }
            var rate = CA.double(device, kAudioDevicePropertyNominalSampleRate)
            let isInterface = interfaces.contains(uid)
            listen(device, kAudioDevicePropertyNominalSampleRate) { [weak self] in
                let now = CA.double(device, kAudioDevicePropertyNominalSampleRate)
                guard now != rate else { return }
                rate = now
                // The interface's rate: followed live (the aggregate takes it, the engine and
                // plugins follow). Only a device that is only tapped, or a rate the aggregate
                // doesn't take, sets audio up anew.
                guard isInterface, let now, now > 0, let self else {
                    restart("sample rate of \(uid)")
                    return
                }
                // Set to set audio up anew on a rate change (the safer way): so be it.
                if UserDefaults.standard.object(forKey: "sampleRateRestarts") as? Bool ?? true {
                    restart("sample rate of \(uid)")
                    return
                }
                self.followInterfaceRate(now, of: uid, aggregate: aggregate, restart: restart)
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
        // Applications starting or quitting: the input mixes' taps follow, and an application
        // that starts gets its dormant tap.
        listen(CA.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
            guard let self, self.aggregateID == aggregate else { return }
            if !self.appTaps.isEmpty { self.followAppProcesses() }
            // A left-out application that started (or opened a helper): out of the stereo mix too.
            if !self.excludedApps.isEmpty { self.refreshExclusions() }
            self.scheduleDormantTapsForNewApps()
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

    /// The captured applications as the audio thread sees them (see `appCountPtr`).
    private struct AppChannels {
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
    private static func render(engine: OpaquePointer,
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
