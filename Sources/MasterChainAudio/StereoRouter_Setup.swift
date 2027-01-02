import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainFoundation
import MasterChainRust

extension StereoRouter {
    /// Tapping "MasterChain System" (an aggregate device: a tap on it delivers silence): the
    /// global tap instead, without the processes that play elsewhere (`onMasterChainDevices`).
    package var tapsSystemDevice: Bool {
        tappedDeviceUID == MasterChainDevices.systemUID
    }

    /// The device the applications' taps are on (nil: wherever they play).
    package var appTapDeviceUID: String? {
        tapsSystemDevice ? nil : tappedDeviceUID
    }

    /// The device an application's tap is on: one it plays to alone with more than two channels
    /// (surround to BlackHole, say – all of them taken), else `appTapDeviceUID`.
    package func appTapDevice(for processes: [AudioObjectID]) -> String? {
        Self.appTapDevice(for: processes, tapped: tappedDeviceUID, fallback: appTapDeviceUID)
    }

    /// The same of the values given (asks Core Audio only: also off the main thread).
    package static func appTapDevice(for processes: [AudioObjectID], tapped: String?, fallback: String?) -> String? {
        let devices = Set(processes.flatMap { CA.outputDevices(ofProcess: $0) })
        guard devices.count == 1, let uid = devices.first, uid != tapped, !uid.hasPrefix(MasterChainDevices.uidPrefix),
              CA.aggregateSubDevices(ofUID: uid) == nil, let id = CA.deviceID(forUID: uid),
              CA.channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 2 else { return fallback }
        return uid
    }

    package func mainTapDescription(excluding exclude: [AudioObjectID]) -> CATapDescription {
        let description = if let outputUID = tappedDeviceUID, !tapsSystemDevice {
            // Tap the system output device's first stream as it is. A stereo mixdown would
            // average a multichannel device's channels – on a 4-channel interface (apps playing
            // on 1/2, 3/4 empty) that halves the level (-6 dB).
            CATapDescription(excludingProcesses: exclude, deviceUID: outputUID, stream: 0)
        } else {
            CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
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
    package static func appTapDescription(_ processes: [AudioObjectID], uuid: UUID, bundleID: String,
                                  deviceUID: String?, listening: Bool = false) -> CATapDescription
    {
        let description = deviceUID.map { CATapDescription(processes: processes, deviceUID: $0, stream: 0) }
            ?? CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = uuid
        description.name = "MasterChain Tap (\(bundleID))"
        description.isPrivate = true
        description.muteBehavior = listening ? .unmuted : .mutedWhenTapped
        return description
    }

    /// The processes the main tap leaves out: ourselves and the captured applications'.
    package func excludedProcesses(_ appProcesses: [[AudioObjectID]]) -> [AudioObjectID] {
        Self.excludedProcesses(appProcesses, excludedApps: excludedApps, capturesAll: capturesAll, tapsSystemDevice: tapsSystemDevice)
    }

    /// The same of the values given (asks Core Audio only: also off the main thread).
    static func excludedProcesses(_ appProcesses: [[AudioObjectID]], excludedApps: Set<String>,
                                              capturesAll: Bool, tapsSystemDevice: Bool) -> [AudioObjectID]
    {
        let own = CA.processObject(for: getpid()).map { [$0] } ?? []
        // And the applications rules leave out of the stereo mix.
        let processes = excludedApps.isEmpty ? [] : CA.audioProcesses()
        let ruled = excludedApps.flatMap { CA.processObjects(ofApp: $0, in: processes) }
        let devices = onMasterChainDevices(capturesAll: capturesAll, tapsSystemDevice: tapsSystemDevice)
        return own + Array(Set(appProcesses.flatMap(\.self) + devices + ruled)).sorted()
    }

    package func setExcludedApps(_ apps: Set<String>) {
        // While setting up, the setup queue reads them: afterwards.
        if isSettingUp {
            exclusionsAfterSetup = apps
            return
        }
        guard apps != excludedApps else { return }
        excludedApps = apps
        refreshExclusions()
    }

    /// The stereo mix's tap leaves out what it should now (live).
    package func refreshExclusions() {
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
    /// On "MasterChain System": the processes that play elsewhere (not to it) – the global tap
    /// takes only what plays to it.
    package func onMasterChainDevices() -> [AudioObjectID] {
        Self.onMasterChainDevices(capturesAll: capturesAll, tapsSystemDevice: tapsSystemDevice)
    }

    static func onMasterChainDevices(capturesAll: Bool, tapsSystemDevice: Bool) -> [AudioObjectID] {
        guard capturesAll || tapsSystemDevice else { return [] }
        let system = tapsSystemDevice ? MasterChainDevices.systemDeviceUIDs() : []
        return CA.audioProcessInfos().filter { process in
            !process.outputDevices.isEmpty && (tapsSystemDevice
                ? process.outputDevices.allSatisfy { !system.contains($0) }
                : process.outputDevices.allSatisfy { $0.hasPrefix(MasterChainDevices.uidPrefix) && $0 != MasterChainDevices.systemUID })
        }.map(\.object)
    }

    package func followMasterChainDevicePlayers() {
        exclusionTimer?.invalidate()
        exclusionTimer = nil
        guard capturesAll || tapsSystemDevice else { return }
        exclusionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, isRunning, tapID != kAudioObjectUnknown, !exclusionsReading else { return }
            // Asking Core Audio about every process takes long: not on the main thread (the
            // faders would stutter every two seconds).
            exclusionsReading = true
            let (apps, excludedApps, all, system) = (mutedCaptureProcesses, self.excludedApps, capturesAll, tapsSystemDevice)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let excluded = Self.excludedProcesses(apps, excludedApps: excludedApps, capturesAll: all, tapsSystemDevice: system)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    exclusionsReading = false
                    guard isRunning, tapID != kAudioObjectUnknown else { return }
                    if excluded != mainTapExcluded, Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
                        mainTapExcluded = excluded
                    }
                }
            }
        }
    }

    package func createTap(deviceUID: String?) throws {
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
    package func createAppTaps() {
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
            Log.audio.note("capture %@: tap %u, %ld channels", key, tap.id, tap.channels)
        }
    }

    package var spareCount: Int {
        dormantTargets.values.filter { $0 == Self.spareTarget }.count
    }

    /// What could get a dormant tap now: the running applications that use audio and the
    /// MasterChain devices, without a tap (captured or dormant).
    package func dormantCandidates(processes: [(object: AudioObjectID, bundleID: String)]) -> [String] {
        let ownBundle = Bundle.main.bundleIdentifier
        let captured = Set(capturedApps.filter { !$0.isEmpty }.map(Self.target)).union(dormantTargets.values)
        var targets: [String] = []
        // Applications with a window (their helpers belong to them) that Core Audio knows.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, bundleID != ownBundle,
                  !CA.processObjects(ofApp: bundleID, in: processes).isEmpty else { continue }
            let target = "app:" + bundleID
            if !captured.contains(target), !targets.contains(target) {
                targets.append(target)
            }
        }
        // MasterChain devices: a tab or an app's output may be sent there any time.
        for device in MasterChainDevices.usable() {
            let target = "device:" + device.uid
            if !captured.contains(target) {
                targets.append(target)
            }
        }
        return targets
    }

    /// Makes dormant taps for these (as many as there is room for), at the end of the captures'
    /// places; returns the new taps' IDs.
    @discardableResult
    package func makeDormantTaps(_ targets: [String], processes: [(object: AudioObjectID, bundleID: String)],
                         own: [AudioObjectID]) -> [AudioObjectID]
    {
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
    package func addDormantTaps(processes: [(object: AudioObjectID, bundleID: String)], own: [AudioObjectID]) {
        makeDormantTaps(dormantCandidates(processes: processes) + Array(repeating: Self.spareTarget, count: Self.spareTaps),
                        processes: processes, own: own)
        if !dormantTargets.isEmpty {
            Log.audio.note("%ld dormant taps (%ld spare) made with the aggregate (later captures change nothing)",
                           dormantTargets.count, spareCount)
        }
    }

    package func scheduleDormantTapsForNewApps() {
        pendingDormantTaps?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.addDormantTapsForNewApps() }
        pendingDormantTaps = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// The applications that started since audio was set up (and use audio) get their dormant
    /// tap now – the aggregate changes once, when the application starts, not later when it is
    /// first captured.
    package func addDormantTapsForNewApps() {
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
                  CA.tapDescription(appTaps[index].id)?.muteBehavior == .unmuted
            else {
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
            Log.audio.note("%ld applications started meanwhile took spare taps (tap list unchanged)", spared)
        }
        guard !remaining.isEmpty else { return }
        let saved = (capturedApps, appTaps, dormantTargets)
        // The tap list changes anyway: the spare taps are made up again too.
        let made = makeDormantTaps(remaining + Array(repeating: Self.spareTarget, count: max(0, Self.spareTaps - spareCount)),
                                   processes: processes, own: own)
        guard !made.isEmpty else { return }
        guard setTapList(appTaps) else {
            // Core Audio didn't take it: as before (the application gets a tap when captured).
            for id in made {
                AudioHardwareDestroyProcessTap(id)
            }
            (capturedApps, appTaps, dormantTargets) = saved
            return
        }
        layoutTaps()
        Log.audio.note("%ld dormant taps for applications started meanwhile", made.count)
        relayoutTapsSoon()
    }

    /// A capture's tap: an application's processes, or whatever plays to a device (muted there:
    /// it plays through its mixes only). Unknown ID if it can't be made (e.g. the application
    /// doesn't play yet; an empty key: a free place).
    package func makeTap(for key: String, processes: [(object: AudioObjectID, bundleID: String)],
                 own: [AudioObjectID]) -> (id: AudioObjectID, uuid: UUID, processes: [AudioObjectID], channels: Int)
    {
        let uuid = UUID()
        var id = AudioObjectID(kAudioObjectUnknown)
        if key.isEmpty {
            return (id: id, uuid: uuid, processes: [], channels: 0)
        }
        if let deviceUID = Self.captureDevice(key) {
            if CA.deviceID(forUID: deviceUID) != nil {
                let description = CATapDescription(excludingProcesses: own, deviceUID: deviceUID, stream: 0)
                description.uuid = uuid
                description.name = "MasterChain Tap (\(deviceUID))"
                description.isPrivate = true
                description.muteBehavior = .mutedWhenTapped
                if AudioHardwareCreateProcessTap(description, &id) != noErr {
                    id = AudioObjectID(kAudioObjectUnknown)
                }
            }
            let channels = id == kAudioObjectUnknown ? 0 : (CA.tapChannelCount(id) ?? 2)
            return (id: id, uuid: uuid, processes: [], channels: channels)
        }
        let bundleID = Self.captureApp(key) ?? key
        let objects = CA.processObjects(ofApp: bundleID, in: processes)
        if !objects.isEmpty {
            let description = Self.appTapDescription(objects, uuid: uuid, bundleID: bundleID, deviceUID: appTapDevice(for: objects))
            if AudioHardwareCreateProcessTap(description, &id) != noErr {
                id = AudioObjectID(kAudioObjectUnknown)
            }
        }
        // A device's stream may have more channels than two (its first two are left/right).
        let channels = id == kAudioObjectUnknown ? 0 : (CA.tapChannelCount(id) ?? 2)
        return (id: id, uuid: uuid, processes: id == kAudioObjectUnknown ? [] : objects, channels: channels)
    }

    /// The taps laid out once more a moment later, and checked: their channels arrive only once
    /// audio runs (after a start, or taps added or made anew).
    package func relayoutTapsSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, isRunning else { return }
            layoutTaps()
            verifyTapLayout()
        }
    }

    /// Where each capture's channels are among the taps' (in the aggregate's tap list, after
    /// the main tap), for the audio thread.
    /// In the order the aggregate reports its taps (read back when it is running): their
    /// channels come in that order after the main tap's.
    package func layoutTaps() {
        let active = (0 ..< appTaps.count).filter { appTaps[$0].id != kAudioObjectUnknown && appTaps[$0].channels > 0 }
        let reported = aggregateTapOrder()
        // The captures by the aggregate's order; ones it doesn't report (yet) in ours, after them.
        let ordered = active.sorted { a, b in
            let ia = reported.firstIndex(of: appTaps[a].uuid.uuidString) ?? Int.max
            let ib = reported.firstIndex(of: appTaps[b].uuid.uuidString) ?? Int.max
            return ia != ib ? ia < ib : a < b
        }
        if !reported.isEmpty, ordered != active {
            Log.audio.note("the aggregate lists the taps in another order than they were given; following it")
        }
        for app in 0 ..< Self.maxApps {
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
        let channels = Dictionary(zip(capturedApps, appTaps).filter { !$0.0.isEmpty && $0.1.channels > 0 }.map { ($0.0, $0.1.channels) },
                                  uniquingKeysWith: { first, _ in first })
        DispatchQueue.main.async { [weak self] in self?.onCaptureChannels?(channels) }
    }

    /// The captures' widths as the aggregate has them now (once a second): an application that
    /// changes its format (stereo → 5.1) widens its tap, and all captures after it move – laid
    /// out anew then, or a capture would read another's channels.
    package func followTapWidths() {
        guard isRunning, !isSettingUp, aggregateID != kAudioObjectUnknown, !tapWidthsReading else { return }
        // Asked of Core Audio off the main thread (one query per capture; cheap, but the faders
        // shouldn't wait for it).
        let taps = appTaps.map(\.id)
        // The captured applications' taps: also whether each is still on the device its
        // application plays to (one that moved to a surround device gets its channels).
        let apps = zip(capturedApps, appTaps).map { key, tap in
            key.hasPrefix("app:") && tap.id != kAudioObjectUnknown && !tap.processes.isEmpty ? tap.processes : []
        }
        let (tapped, fallback) = (tappedDeviceUID, appTapDeviceUID)
        tapWidthsReading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let widths = taps.map { $0 == kAudioObjectUnknown ? nil : CA.tapChannelCount($0) }
            let moved: [String?]? = zip(taps, apps).map { tap, processes in
                // Not playing anywhere (stopped, or leaving): the tap stays as it is – changing
                // its width makes the whole aggregate reconfigure (a dropout for everything).
                guard !processes.isEmpty, processes.contains(where: { !CA.outputDevices(ofProcess: $0).isEmpty }) else { return nil }
                let wanted = Self.appTapDevice(for: processes, tapped: tapped, fallback: fallback)
                return CA.tapDescription(tap)?.deviceUID == wanted ? nil : wanted ?? ""
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                tapWidthsReading = false
                // Taps made anew meanwhile: next time.
                guard isRunning, !isSettingUp, appTaps.map(\.id) == taps else { return }
                for (app, device) in (moved ?? []).enumerated() {
                    guard let device, app < capturedApps.count, appTaps[app].processes == apps[app] else { continue }
                    let bundleID = String(capturedApps[app].dropFirst("app:".count))
                    let description = Self.appTapDescription(apps[app], uuid: appTaps[app].uuid, bundleID: bundleID,
                                                             deviceUID: device.isEmpty ? nil : device)
                    if Self.update(tap: appTaps[app].id, description) {
                        Log.audio.note("%@ plays on another device now: its tap follows", bundleID)
                    }
                }
                var changed = false
                for (app, width) in widths.enumerated() {
                    if let width, width > 0, width != appTaps[app].channels {
                        appTaps[app].channels = width
                        changed = true
                    }
                }
                if changed {
                    Log.audio.note("a capture's channels changed: taps laid out anew")
                    layoutTaps()
                    verifyTapLayout()
                }
            }
        }
    }

    /// The UIDs of the aggregate's taps in its own order (empty if it can't tell), the main
    /// tap's included.
    package func aggregateTapOrder() -> [String] {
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
    package func verifyTapLayout() -> Bool {
        guard aggregateID != kAudioObjectUnknown else { return false }
        let streams = CA.streamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput)
        var expected = [tapChannelsPtr.pointee]
        let order = (0 ..< min(appTaps.count, Self.maxApps)).filter { appTapSlotsPtr[$0] >= 0 }.sorted { appTapSlotsPtr[$0] < appTapSlotsPtr[$1] }
        expected += order.map { appTaps[$0].channels }
        let fits = streams.count >= expected.count && Array(streams.suffix(expected.count)) == expected
            && streams.dropLast(expected.count).reduce(0, +) == deviceInputsPtr.pointee
        Log.audio.note("input streams %@, expected the interface's %ld channels then %@: %@",
                       streams.description, deviceInputsPtr.pointee, expected.description, fits ? "as expected" : "DIFFERENT")
        tapLayoutVerified = fits
        return fits
    }

    package func captureDiagnosis() -> (inputChannels: Int, mainTapChannels: Int, captureChannels: Int, captures: [CaptureInfo],
                                layoutVerified: Bool?)
    {
        // While setting up, the setup queue owns these.
        if isSettingUp {
            return (0, 0, 0, [], nil)
        }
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

    /// Sets a tap's description anew (its processes change live).
    package static func update(tap: AudioObjectID, _ description: CATapDescription) -> Bool {
        var address = CA.address(kAudioTapPropertyDescription)
        var value = description
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        } == noErr
    }

    /// Applications started or quit (or opened helpers): their taps and the main tap's
    /// exclusions follow live; an application that had no tap and now plays takes a restart.
    package func followAppProcesses() {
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
                    Log.audio.note("%@ plays now (it had no tap)", bundleID)
                    // Its tap now, live (a restart if Core Audio doesn't take it).
                    let own = CA.processObject(for: getpid()).map { [$0] } ?? []
                    let made = makeTap(for: key, processes: processes, own: own)
                    var taps = appTaps
                    taps[index] = made
                    if made.id != kAudioObjectUnknown, setTapList(taps) {
                        appTaps = taps
                        layoutTaps()
                    } else {
                        if made.id != kAudioObjectUnknown {
                            AudioHardwareDestroyProcessTap(made.id)
                        }
                        restart = true
                    }
                }
                continue
            }
            guard objects != tap.processes else { continue }
            if Self.update(tap: tap.id, Self.appTapDescription(objects, uuid: tap.uuid, bundleID: bundleID, deviceUID: appTapDevice(for: objects))) {
                Log.audio.note("%@ now has %ld audio processes (tap updated)", bundleID, objects.count)
                appTaps[index].processes = objects
            } else {
                Log.audio.note("the tap of %@ could not follow its processes", bundleID)
                restart = true
            }
        }
        let excluded = excludedProcesses(mutedCaptureProcesses)
        if excluded != mainTapExcluded {
            if Self.update(tap: tapID, mainTapDescription(excluding: excluded)) {
                mainTapExcluded = excluded
            } else {
                Log.audio.note("the main tap could not follow the captured processes")
                restart = true
            }
        }
        if restart {
            onRestartNeeded?("applications of the input mixes")
        }
    }

    /// The interfaces MasterChain plays on for an output device: an aggregate's sub-devices,
    /// the combination's interfaces that are there – or, none of them there, the system output
    /// only for its clock (every channel of the combination is a placeholder then) – or nil for
    /// an ordinary device.
    /// What plays while none of the combination's interfaces is there: the fallback interface
    /// (Settings → Audio), else the system output, else any interface (not an aggregate, not a
    /// MasterChain device).
    package static func standIn() -> String? {
        let chosen = Stored.defaults.string(forKey: Keys.fallbackDevice).flatMap { uid -> String? in
            !uid.isEmpty && !InterfaceCombination.isCombined(uid) && CA.aggregateSubDevices(ofUID: uid) == nil
                && CA.deviceID(forUID: uid) != nil ? uid : nil
        }
        return chosen ?? CA.defaultOutputDeviceUID().flatMap { candidate -> String? in
            guard !InterfaceCombination.isCombined(candidate), CA.aggregateSubDevices(ofUID: candidate) == nil,
                  !candidate.hasPrefix(MasterChainDevices.uidPrefix) else { return nil }
            return candidate
        } ?? CA.outputDevices().first { !InterfaceCombination.isCombined($0.uid) && CA.aggregateSubDevices(ofUID: $0.uid) == nil }?.uid
    }

    package static func subDevices(of uid: String) -> (uids: [String], main: String)? {
        if InterfaceCombination.isCombined(uid), let combination = InterfaceCombination.current, !combination.members.isEmpty {
            var uids = combination.presentUIDs
            if uids.isEmpty {
                guard let fallback = standIn() else { return nil }
                uids = [fallback]
            }
            let main = combination.clock(among: uids)
            return (uids, main)
        }
        return CA.aggregateSubDevices(ofUID: uid)
    }

    /// The combination whose interfaces get their own streams (`Keys.ownOutputStreams`, on by default), if
    /// that is chosen (none of them there: the stand-in plays through a stream of its own).
    /// (Minimal edition: never – it always plays through the Core Audio aggregate.)
    package static func ownStreamsCombination(_ outputDeviceUID: String) -> InterfaceCombination? {
        #if MINIMAL
            _ = outputDeviceUID
            return nil
        #else
            guard Stored.bool(Keys.ownOutputStreams, true), InterfaceCombination.isCombined(outputDeviceUID),
                  let combination = InterfaceCombination.current, !combination.members.isEmpty else { return nil }
            return combination
        #endif
    }

    /// `onlyTaps`: no interface in it – the engine runs on the taps' clock, the interfaces play
    /// through their own streams.
    package func createAggregate(outputDeviceUID: String, onlyTaps: Bool = false) throws {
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
        var description: [String: Any] = [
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

        if onlyTaps {
            description[kAudioAggregateDeviceMainSubDeviceKey] = nil
            description[kAudioAggregateDeviceSubDeviceListKey] = nil
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), String(localized: "Create aggregate device"))
        aggregateID = id
    }

    package func startIO() throws {
        let tapChannelsPtr = tapChannelsPtr
        guard let rustEngine else {
            throw CoreAudioError(operation: String(localized: "Start audio"), status: -1)
        }
        let rustInputs = rustInputs
        let rustOutputs = rustOutputs
        let maps = channelMaps
        let delays = outputDelays
        let audioOutput = output
        let apps = AppChannels(count: appCountPtr, taps: appTapCountPtr, slots: appTapSlotsPtr, widths: appTapWidthsPtr,
                               deviceInputs: deviceInputsPtr, inputs: rustApps)
        let enabled = ioEnabledPtr
        let perf = perfPtr
        perf[3] = 0 // the dropouts count on (until reset by hand); the sample time starts anew
        let timebase = perf[5]
        let (numer, denom) = (max(timebase >> 32, 1), max(timebase & 0xFFFF_FFFF, 1))

        var procID: AudioDeviceIOProcID?
        // No dispatch queue: the block then runs on Core Audio's own real-time I/O thread. On a
        // queue it would wait for an ordinary thread, which misses deadlines when the Mac is
        // busy (e.g. right after login).
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { inNow, inInput, _, outOutput, outputTime in
            let began = mach_absolute_time()
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            // Stopping: silence, and the engine is left alone (it is freed once the I/O stopped).
            guard enabled.pointee != 0 else {
                for buffer in output {
                    if let data = buffer.mData {
                        memset(data, 0, Int(buffer.mDataByteSize))
                    }
                }
                return
            }
            // Own streams: the interfaces' inputs of this cycle first (the taps' length).
            if maps.ownStreams.pointee != 0, let frames = Self.channel(input, 0)?.frames {
                let frames = min(frames, ChannelMaps.discardFrames)
                for c in 0 ..< maps.inputCount.pointee {
                    memset(maps.ownInputs + c * ChannelMaps.discardFrames, 0, frames * MemoryLayout<Float>.size)
                }
                audioOutput.pull(into: maps.ownInputs, frames: frames, hostTime: mach_absolute_time())
            }
            let written = Self.render(engine: rustEngine, input: input, output: output, tapChannels: tapChannelsPtr.pointee,
                                      apps: apps, inputs: rustInputs, outputs: rustOutputs, maps: maps)
            delays.process(rustOutputs, count: written)
            maps.fold(rustOutputs, count: written, into: output)
            let engineFrames = written > 0 ? Int(rustOutputs[0].frames) : 0
            audioOutput.push(rustOutputs, count: written, frames: engineFrames, hostTime: mach_absolute_time())
            // How long it took (the load), and whether this cycle came late: the output's sample
            // time a cycle ahead of where the last one ended means cycles were dropped.
            let took = (mach_absolute_time() &- began) &* numer / denom
            if took > perf[0] {
                perf[0] = took
            }
            perf[6] &+= took
            perf[7] &+= 1
            var frames: UInt64 = 0
            if let first = output.first, first.mNumberChannels > 0 {
                frames = UInt64(Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels)))
            }
            if frames == 0 {
                frames = UInt64(engineFrames)
            }
            perf[1] = frames
            if outputTime.pointee.mFlags.contains(.sampleTimeValid) {
                let now = outputTime.pointee.mSampleTime
                let last = Double(bitPattern: perf[3])
                if perf[3] != 0, frames > 0, now > last + Double(frames) * 1.5 {
                    perf[2] &+= 1
                }
                perf[3] = (now + Double(frames)).bitPattern
            }
        }, String(localized: "Create IOProc"))
        ioProcID = procID
        enabled.pointee = 1
        try check(AudioDeviceStart(aggregateID, procID), String(localized: "Start audio"))
        audioOutput.start()
    }
}
