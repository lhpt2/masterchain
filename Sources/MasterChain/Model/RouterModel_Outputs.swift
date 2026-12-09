import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    // MARK: Volume

    var pairCount: Int {
        Volume.pairCount(channelCount: channelCount)
    }

    /// Pairs with at least one output that isn't Off. Pairs that are completely off are hidden
    /// in the menu, the effects window and the rack (their settings are kept).
    var activePairs: [Int] {
        // Routed, or an input mix plays on it.
        let routed = (0 ..< pairCount).map { pair in
            source(for: 2 * pair) != .off || source(for: 2 * pair + 1) != .off || !mixes(onPair: pair).isEmpty
        }
        return (0 ..< pairCount).filter { routed[$0] }
    }

    /// The pairs with an effect chain shown (the active ones).
    var chainPairs: [Int] {
        activePairs
    }

    /// "1/2", "3/4", …; a mix source's chain by the source's name.
    /// The names an output pair's channels have (your own, Settings → Audio, or the
    /// interface's), shortened where they share a beginning ("Monitor L", "Monitor R": "Monitor
    /// L/R"); nil while they are only numbered.
    func outputPairName(_ pair: Int) -> String? {
        let names = selectedDevice?.channelNames ?? []
        let channels = [pair * 2, pair * 2 + 1].filter { $0 < names.count }
        // The lists say "3: Monitor L" (or "Output 3" without a name): the name alone.
        func nameOf(_ channel: Int) -> String? {
            let name = names[channel], number = "\(channel + 1): "
            if name.hasPrefix(number) {
                return String(name.dropFirst(number.count))
            }
            return name == String(localized: "Output \(channel + 1)") ? nil : name
        }
        guard channels.contains(where: { nameOf($0) != nil }) else { return nil }
        let given = channels.map { nameOf($0) ?? String($0 + 1) }
        guard given.count == 2 else { return given.first }
        let common = given[0].commonPrefix(with: given[1])
        // Cut where a word ends, so "Main L" / "Main R" keeps "Main " and not "Main L"'s half.
        if let space = common.lastIndex(of: " "), common.distance(from: common.startIndex, to: space) >= 2 {
            let prefix = String(common[...space])
            return prefix + given.map { String($0.dropFirst(prefix.count)) }.joined(separator: "/")
        }
        return given.joined(separator: " / ")
    }

    /// An output pair as the mixer names it: its channels' names if they have any, else its
    /// numbers ("Outputs 1/2").
    func outputPairTitle(_ pair: Int) -> String {
        numberedPairName(pair) ?? String(localized: "Outputs \(pairLabel(pair))")
    }

    /// An output pair's name with its numbers before it ("3/4 Monitor"), if it has a name.
    func numberedPairName(_ pair: Int) -> String? {
        outputPairName(pair).map { "\(Volume.pairLabel(pair: pair, channelCount: channelCount)) \($0)" }
    }

    /// A chain's label as shown: an output pair with its numbers and name ("3/4 Monitor"), any
    /// other chain (a mix, a source, a post-fader chain) by its own label.
    func entityLabel(_ index: Int) -> String {
        index < pairCount ? numberedPairLabel(index) : pairLabel(index)
    }

    /// An output pair's numbers, with its name after them where it has one ("3/4 Monitor").
    func numberedPairLabel(_ pair: Int) -> String {
        numberedPairName(pair) ?? Volume.pairLabel(pair: pair, channelCount: channelCount)
    }

    func pairLabel(_ pair: Int) -> String {
        if let output = self.pair(ofPostChain: pair) {
            return String(localized: "\(numberedPairLabel(output)) post-fader")
        }
        if let mix = mix(ofPostChain: pair) {
            return String(localized: "\(displayName(ofMix: mix.id)) post-fader")
        }
        if let mix = mix(ofChain: pair) {
            return displayName(ofMix: mix.id)
        }
        if let index = sourceIndex(ofChain: pair) {
            let source = mixSources[index]
            let name = sourceName(source.kind)
            // A chain of its own: with the mixes it is in.
            return source.chainKey == source.kind.key ? name : "\(name) (\(mixNames(using: source.chainKey)))"
        }
        return Volume.pairLabel(pair: pair, channelCount: channelCount)
    }

    func volume(for pair: Int) -> PairVolume {
        pair < pairVolumes.count ? pairVolumes[pair] : PairVolume()
    }

    func updateVolume(for pair: Int, _ change: (inout PairVolume) -> Void) {
        ensureRoutes()
        guard pair < pairVolumes.count else { return }
        change(&pairVolumes[pair])
    }

    func loadVolumes() {
        let saved: Data? = stored(Keys.volumes)
        pairVolumes = Volume.decode(saved, pairCount: pairCount)
    }

    // MARK: Volume keys

    func openAccessibilitySettings() {
        MediaKeyTap.requestAccessibilityPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func updateMediaKeyTap(prompt: Bool) {
        permissionTimer?.invalidate()
        permissionTimer = nil

        guard volumeKeysEnabled else {
            mediaKeyTap?.stop()
            mediaKeyTap = nil
            audioState.needsAccessibilityPermission = false
            return
        }

        let tap = mediaKeyTap ?? MediaKeyTap { [weak self] key, isDown, fine in
            self?.handleVolumeKey(key, isDown: isDown, fine: fine) ?? false
        }
        mediaKeyTap = tap
        if tap.start() {
            audioState.needsAccessibilityPermission = false
            return
        }

        // No Accessibility permission yet: ask once, then retry until it is granted.
        audioState.needsAccessibilityPermission = true
        if prompt {
            MediaKeyTap.requestAccessibilityPermission()
        }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.volumeKeysEnabled, MediaKeyTap.hasAccessibilityPermission else { return }
                self.updateMediaKeyTap(prompt: false)
            }
        }
    }

    /// Returns whether the key was handled (and should not change the system volume).
    func handleVolumeKey(_ key: VolumeKey, isDown: Bool, fine: Bool) -> Bool {
        // Outputs nothing is routed to stay as they are (unless set otherwise in Settings).
        var following = pairVolumes
        if !audioState.volumeKeysChangeIdleOutputs {
            for pair in following.indices where !pairReceivesAudio(pair) {
                following[pair].followsVolumeKeys = false
            }
        }
        // Only take over the keys while MasterChain plays and at least one pair follows them.
        guard audioState.isRunning, Volume.summary(following) != nil else { return false }
        guard isDown else { return true }

        let changed = Volume.apply(key, fine: fine, to: following)
        pairVolumes = changed.indices.map { pair in
            var volume = changed[pair]
            volume.followsVolumeKeys = pairVolumes[pair].followsVolumeKeys
            return volume
        }
        if let summary = Volume.summary(changed) {
            let labels = changed.indices.filter { changed[$0].followsVolumeKeys }.map(pairLabel)
            hud.show(level: summary.level, muted: summary.muted, label: labels.joined(separator: " · "))
        }
        return true
    }

    /// The I/O buffer as it runs (frames; 0 while stopped).
    var runningBufferFrames: Int {
        audioState.isRunning ? Int(router.bufferFrames) : 0
    }

    /// The plugins with a latency of their own (frames at the current rate), most first.
    var latentPlugins: [(id: UUID, frames: Int)] {
        audioState.appliedLatencies.filter { $0.value > 0 }.map { (id: $0.key, frames: $0.value) }.sorted { $0.frames > $1.frames }
    }

    /// The latency of the longest chain's plugins together (frames).
    var longestChainLatency: Int {
        let chains = pairEffects + sourceChains.map(\.effects)
        return chains.map { chain in chain.filter { !$0.bypassed }.reduce(0) { $0 + (audioState.appliedLatencies[$1.id] ?? 0) } }.max() ?? 0
    }

    /// Settings → Audio: the clock interface to this rate – audio stopped, the rate set, set
    /// up anew once the interface runs at it (or followed live, if so set).
    func setClockSampleRate(_ rate: Double, deviceID: AudioObjectID) {
        guard CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) != rate else { return }
        guard audioState.isRunning, audioState.sampleRateRestarts else {
            CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
            return
        }
        holdStartSilence()
        router.stop()
        CA.setDouble(deviceID, kAudioDevicePropertyNominalSampleRate, rate)
        // Started again once the interface is at the rate (at most two seconds).
        var tries = 0
        func startWhenReady() {
            tries += 1
            if CA.double(deviceID, kAudioDevicePropertyNominalSampleRate) == rate || tries >= 20 {
                start()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { startWhenReady() } }
            }
        }
        startWhenReady()
    }

    /// Whether anything is routed to a pair: one of its channels plays something, or a mix
    /// plays on it.
    func pairReceivesAudio(_ pair: Int) -> Bool {
        let channels = [2 * pair, 2 * pair + 1].filter { $0 < routes.count }
        return channels.contains { routes[$0] != .off } || !mixes(onPair: pair).isEmpty
    }

    // MARK: Presets

    /// Where the mixes that play everything else play (the other mixes stay where they are).
    func apply(_ preset: RoutingPreset) {
        for id in everythingElseMixes {
            updateMix(id) { mix in
                for pair in 0 ..< pairCount {
                    mix.setRoutes(preset.routes(onPair: pair), onPair: pair)
                }
            }
        }
    }

    var channelCount: Int {
        min(selectedDevice?.outputChannels ?? 0, StereoRouter.maxChannels)
    }

    /// The selected interface's output channels MasterChain plays on.
    var outputChannelCount: Int {
        channelCount
    }

    /// Swaps what a pair's two channels play (L ↔ R; also two inputs).
    func swapChannels(ofPair pair: Int) {
        let left = 2 * pair
        let right = left + 1
        guard right < channelCount else { return }
        // Each plays what the other did (stereo mix L/R, mono, inputs).
        let a = source(for: left)
        let b = source(for: right)
        setSource(b, for: left)
        setSource(a, for: right)
        // The mixes' points: what went to the pair's left goes to its right, and back.
        for index in mixes(onPair: pair) {
            let bits = inputMixes[index].routes(onPair: pair)
            typealias Bit = InputMix.RouteBit
            var swapped = 0
            if bits & Bit.leftToLeft != 0 {
                swapped |= Bit.leftToRight
            }
            if bits & Bit.leftToRight != 0 {
                swapped |= Bit.leftToLeft
            }
            if bits & Bit.rightToLeft != 0 {
                swapped |= Bit.rightToRight
            }
            if bits & Bit.rightToRight != 0 {
                swapped |= Bit.rightToLeft
            }
            setMixRoutes(index, onPair: pair, swapped)
        }
    }

    func loadRoutes() {
        let saved: [Int]? = stored(Keys.routes)
        routes = RoutingStorage.decode(saved, channelCount: channelCount)
    }

    func toggleRunning() {
        audioState.isRunning || audioState.isStarting ? stop() : start()
    }

    /// Mutes the other applications while audio is set up – only once the permissions it needs
    /// are granted: their dialogs would otherwise come up while the Mac is silent (and the
    /// silencing tap itself would ask for the recording permission first).
    func holdStartSilence() {
        guard defaults.bool(forKey: Keys.audioCaptureGranted),
              !usesInputs || InputAccess.isGranted else { return }
        StartSilencer.hold()
    }

    func start() {
        audioState.errorMessage = nil
        // Nothing plays past MasterChain while it sets up (released in `started`).
        if selectedDevice != nil {
            holdStartSilence()
        }
        guard selectedDevice != nil else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            audioState.phase = audioState.phase.setupEnded(running: audioState.isRunning)
            catchUpOnDeviceList()
            return
        }
        // Right after a stop, Core Audio still needs a moment: wait for it without blocking
        // the interface (the menu bar stays responsive).
        pendingStart?.cancel()
        let wait = router.settleTime()
        guard wait > 0 else { return startNow() }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.startNow() } }
        pendingStart = item
        audioState.phase = audioState.phase.waitingToSetUp
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func startNow() {
        pendingStart = nil
        guard let device = selectedDevice else { return }
        audioState.combinationPresentAtStart = InterfaceCombination.current?.presentUIDs ?? []
        audioState.phase = audioState.phase.settingUp
        let uid = device.uid
        // Set up off the main thread (Core Audio can take its time): the menu bar stays
        // responsive meanwhile and shows that audio is starting.
        router.start(outputDeviceUID: uid, captureUID: captureDevice?.uid, captureAll: capturesAllDevices, before: {
            // The MasterChain devices back where they wait while MasterChain runs (handed to the
            // stereo mix's device when it quit).
            MasterChainDevices.takeBack(playingOn: StereoRouter.subDevices(of: uid)?.main ?? uid)
        }) { [weak self] error in
            MainActor.assumeIsolated { self?.started(error) }
        }
    }

    /// The router is done setting up (`error` nil: audio runs).
    private func started(_ error: Error?) {
        defer { catchUpOnDeviceList() }
        // Running (its tap has the applications), or not trying again: they may play.
        let retries = selectedDevice != nil && defaults.bool(forKey: Keys.running) && audioState.startRetries < 3
        if error == nil || !retries {
            StartSilencer.release()
        }
        if let error {
            audioState.phase = .stopped
            audioState.errorMessage = error.localizedDescription
            retryFailedStart()
            return
        }
        audioState.startRetries = 0
        audioState.capturing = captureKey
        audioState.phase = .running
        defaults.set(true, forKey: Keys.audioCaptureGranted)
        pushEffects() // filters depend on the device's sample rate
        defaults.set(true, forKey: Keys.running)
        measureLatencies()
        applyOutputDelays()
        applyOutputGains()
        applyNewOutputDefaultChains()
        checkSystemOutput()
        checkInputAccess()
    }

    func scheduleRestart(reason: String) {
        if reason == "overloads" {
            let now = Date()
            overloadRestarts = overloadRestarts.filter { now.timeIntervalSince($0) < 300 }
            guard overloadRestarts.count < 2 else { return }
            overloadRestarts.append(now)
        }
        restartLater.schedule { [weak self] in
            guard let self, audioState.isRunning else { return }
            Log.model.note("restarting audio (%@)", reason)
            start()
        }
    }

    func stop() {
        restartLater.cancel()
        pendingStart?.cancel()
        pendingStart = nil
        router.stop()
        StartSilencer.release()
        audioState.phase = .stopped
        defaults.set(false, forKey: Keys.running)
    }

    func refreshDevices() {
        let previousCount = selectedDevice?.outputChannels
        syncInterfaceCombination()
        var devices = CA.outputDevices()
        // The combination is there even when none of its interfaces is (its channels are
        // placeholders then): MasterChain keeps playing on it.
        if let combination = InterfaceCombination.current, !combination.members.isEmpty,
           !devices.contains(where: { InterfaceCombination.isCombined($0.uid) })
        {
            devices.append(OutputDevice(id: AudioObjectID(kAudioObjectUnknown), uid: InterfaceCombination.uid,
                                        name: InterfaceCombination.name,
                                        channelNames: ChannelNaming.apply(combination.channelNames(inputs: false), device: InterfaceCombination.uid, inputs: false),
                                        inputNames: ChannelNaming.apply(combination.channelNames(inputs: true), device: InterfaceCombination.uid, inputs: true)))
        }
        // Set only when changed: every setting redraws the whole interface.
        if devices != audioState.devices {
            audioState.devices = devices
        }
        if let count = selectedDevice?.outputChannels, count != previousCount || routes.count != count {
            loadRoutes()
            loadVolumes()
            loadEffects()
        }
    }

    func observeDeviceList() {
        var addr = CA.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in
            Task { @MainActor in self?.deviceListChanged() }
        }
        // The tap listens to the system output device; follow it when it changes.
        var output = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(CA.system, &output, .main) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkSystemOutput()
                // Only while following the system output; a chosen device stays.
                if self.audioState.isRunning, self.captureDevice == nil {
                    self.start()
                }
            }
        }
        checkSystemOutput()
    }

    /// A change of the device list that came while starting: now.
    func catchUpOnDeviceList() {
        guard deviceListChangedWhileStarting, !audioState.isStarting, audioState.launched else { return }
        deviceListChangedWhileStarting = false
        deviceListChanged()
    }

    func checkSystemOutput() {
        let systemOutput = CA.defaultOutputDeviceUID()
        if audioState.systemOutputUID != systemOutput {
            audioState.systemOutputUID = systemOutput
        }
        let sub = systemOutput.flatMap { CA.aggregateSubDevices(ofUID: $0) }
        let aggregate = sub != nil
        if audioState.systemOutputIsAggregate != aggregate {
            audioState.systemOutputIsAggregate = aggregate
        }
        let candidates = (sub?.uids ?? []).compactMap { uid -> (uid: String, name: String)? in
            guard let id = CA.deviceID(forUID: uid) else { return nil }
            return (uid, CA.string(id, kAudioObjectPropertyName) ?? uid)
        }
        let suggestion = candidates.first { !$0.name.localizedCaseInsensitiveContains("BlackHole") } ?? candidates.first
        if audioState.suggestedSystemOutput?.uid != suggestion?.uid {
            audioState.suggestedSystemOutput = suggestion
        }
    }

    /// Sets the system output to the suggested device (the listener then restarts the tap).
    func useSuggestedSystemOutput() {
        guard let suggestion = audioState.suggestedSystemOutput else { return }
        if !CA.setDefaultOutputDevice(uid: suggestion.uid) {
            audioState.errorMessage = String(localized: "The system output could not be changed. Change it in System Settings → Sound.")
        }
    }

    /// The combination of interfaces (Settings → Audio): its channels as last seen kept, its
    /// aggregate device made anew when an interface came or went.
    /// Interfaces recognized wherever they are plugged in: saved UIDs that aren't there now taken
    /// over by the same model on another USB port (unless identical interfaces are told apart by
    /// port, Settings → Audio) – the combination's members, their channel names, the fallback and
    /// the stereo mix's device.
    func rehomeDevices() {
        guard !CA.devicesByPort else { return }
        let present = CA.allDeviceUIDs()
        var claimed = Set<String>()
        var combination = InterfaceCombination.current
        // The members there under their own UID claim it first.
        for member in combination?.members ?? [] where present.contains(member.uid) {
            claimed.insert(member.uid)
        }
        for member in combination?.members ?? [] where !present.contains(member.uid) {
            guard let new = CA.presentUID(for: member.uid, among: present, claimed: claimed) else { continue }
            Log.model.note("interface %@ recognized as %@ (another USB port)", member.uid, new)
            combination?.replaceUID(member.uid, with: new)
            ChannelNaming.move(from: member.uid, to: new)
            DelayCompensation.move(from: member.uid, to: new)
            claimed.insert(new)
        }
        if let combination, combination != InterfaceCombination.current {
            InterfaceCombination.current = combination
        }
        for key in [Keys.fallbackDevice, Keys.capture] {
            guard let saved = defaults.string(forKey: key), !saved.isEmpty, !present.contains(saved),
                  let new = CA.presentUID(for: saved, among: present, claimed: []) else { continue }
            defaults.set(new, forKey: key)
            if key == Keys.capture {
                audioState.captureUID = new
            }
        }
        let selected = selectedUID
        if !selected.isEmpty, !InterfaceCombination.isCombined(selected), !present.contains(selected),
           let new = CA.presentUID(for: selected, among: present, claimed: claimed)
        {
            selectedUID = new
            ChannelNaming.move(from: selected, to: new)
            DelayCompensation.move(from: selected, to: new)
        }
    }

    func syncInterfaceCombination() {
        rehomeDevices()
        guard var combination = InterfaceCombination.current, !combination.members.isEmpty else { return }
        let before = combination
        _ = combination.adoptNamesByNumber()
        combination.refreshMembers(from: CA.outputDevices().filter { !InterfaceCombination.isCombined($0.uid) })
        if combination != before {
            InterfaceCombination.current = combination
        }
        if !combination.deviceIsCurrent, let error = combination.apply() {
            audioState.errorMessage = error
        }
    }

    /// MasterChain plays on outputs of its own – the channel list of the combination (Settings →
    /// Audio), with interfaces behind them. The first time: the default output's interface
    /// behind them, its channels the outputs.
    func setUpOwnOutputs() {
        if InterfaceCombination.current?.members.isEmpty ?? true {
            var combination = InterfaceCombination()
            // An interface with several outputs (else the default output).
            let interfaces = audioState.devices.filter { !InterfaceCombination.isCombined($0.uid) }
            if let device = interfaces.first(where: { $0.outputChannels >= 4 })
                ?? interfaces.first(where: { $0.uid == CA.defaultOutputDeviceUID() }) ?? interfaces.first
            {
                combination.members = [.init(uid: device.uid, name: device.name,
                                             outputNames: device.channelNames, inputNames: device.inputNames)]
                combination.outputChannels = InterfaceCombination.inOrder(combination.members, inputs: false)
                combination.inputChannels = InterfaceCombination.inOrder(combination.members, inputs: true)
            }
            // One interface: no extra device for other applications.
            combination.publishesDevice = false
            InterfaceCombination.current = combination
        }
        guard selectedUID != InterfaceCombination.uid else { return }
        selectedUID = InterfaceCombination.uid
        defaults.set(InterfaceCombination.uid, forKey: Keys.device)
        refreshDevices()
    }

    /// Your name for one of MasterChain's channels (0-based `number`; empty: the interface
    /// channel's name again). Taken at once – no new audio setup – into the combination in use
    /// and the one being edited.
    func renameCombinedChannel(_ number: Int, inputs: Bool, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let value: String? = trimmed.isEmpty ? nil : trimmed
        func renamed(_ combination: InterfaceCombination, like reference: InterfaceCombination.Channel?) -> InterfaceCombination? {
            var list = combination.channels(inputs: inputs)
            guard number < list.count else { return nil }
            // In the other list: only where the same interface channel is at that number.
            if let reference, list[number].device != reference.device || list[number].index != reference.index {
                return nil
            }
            list[number].name = value
            var changed = combination
            if inputs {
                changed.inputChannels = list
            } else {
                changed.outputChannels = list
            }
            return changed
        }
        let edited = audioState.editedInterfaceCombination
        let current = InterfaceCombination.current
        let reference = (edited ?? current).flatMap { number < $0.channels(inputs: inputs).count ? $0.channels(inputs: inputs)[number] : nil }
        if let edited, let changed = renamed(edited, like: nil) {
            audioState.editedInterfaceCombination = changed
        }
        if let current, let changed = renamed(current, like: edited == nil ? nil : reference) {
            InterfaceCombination.current = changed
        }
        refreshDevices()
    }

    var interfaceCombinationEdited: Bool {
        audioState.editedInterfaceCombination.map { $0 != (InterfaceCombination.current ?? InterfaceCombination()) } ?? false
    }

    func applyEditedInterfaceCombination() {
        guard let edited = audioState.editedInterfaceCombination, interfaceCombinationEdited else { return }
        setInterfaceCombination(edited.members.isEmpty ? nil : edited)
        audioState.editedInterfaceCombination = nil
    }

    /// Settings → Audio: the combination changed – kept, its device made anew, played on.
    func setInterfaceCombination(_ combination: InterfaceCombination?) {
        // Playing on it: the applications silent from now on – remaking the device already
        // takes MasterChain's output away (released once audio has started again).
        let restarts = audioState.isRunning && InterfaceCombination.isCombined(selectedUID)
        if restarts {
            holdStartSilence()
        }
        InterfaceCombination.current = combination
        if let combination, !combination.members.isEmpty {
            if let error = combination.apply() {
                audioState.errorMessage = error
            }
        } else {
            InterfaceCombination.destroyDevice()
        }
        refreshDevices()
        // Inputs that would feed back now (or no longer): the mixes as the engine runs them.
        mixesChanged()
        if audioState.isRunning, InterfaceCombination.isCombined(selectedUID) {
            start()
        } else if restarts {
            StartSilencer.release()
        }
    }

    func deviceListChanged() {
        // While audio is set up (or Core Audio is first contacted at launch): afterwards, once.
        // The setup itself changes the device list (its aggregate device), and reading the
        // list now would wait for Core Audio on the main thread – the menu wouldn't open – or
        // even start the setup anew.
        if audioState.isStarting || !audioState.launched {
            deviceListChangedWhileStarting = true
            return
        }
        let before = audioState.devices
        refreshDevices()
        // Playing on the combination: an interface of it came or went – audio set up anew (the
        // channels stay where they are, the missing ones placeholders), and said so.
        if audioState.isRunning, InterfaceCombination.isCombined(selectedUID) {
            let present = InterfaceCombination.current?.presentUIDs ?? []
            if present != audioState.combinationPresentAtStart {
                noteCombinationChange(present: present)
                start()
                return
            }
        }
        // The interface gone: on the fallback (Settings → Audio); back: on it again.
        if followInterfaceAvailability(before: before) {
            return
        }
        // Interface unplugged → stop cleanly; plugged back in → resume automatically.
        if audioState.isRunning, selectedDevice == nil {
            router.stop()
            audioState.phase = .stopped
            audioState.errorMessage = String(localized: "Output device was disconnected – MasterChain plays again as soon as it is back. A fallback interface can stand in meanwhile (Settings → Audio).")
        } else if !audioState.isRunning, selectedDevice != nil, defaults.bool(forKey: Keys.running) {
            start()
        } else if audioState.isRunning, audioState.capturing != captureKey {
            // The chosen capture device was unplugged (system output now) or is back.
            start()
        }
    }
}
