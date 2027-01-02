import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainAudio
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {
    /// Which chain index is whose, for the outputs, sources and mixes there are now.
    package var chainLayout: ChainLayout {
        ChainLayout(pairs: pairCount, sources: mixSources.count, mixes: inputMixes.count)
    }

    /// The chain index ("pair") of mix source `index` (in `mixSources`).
    package func sourceChain(_ index: Int) -> Int {
        chainLayout.sourceChain(index)
    }

    /// The chain index of a mix's source.
    package func sourceChain(of source: MixSource) -> Int? {
        mixSources.firstIndex { $0.chainKey == source.chainKey }.map { sourceChain($0) }
    }

    /// The chain index of a chain key among the mix sources (a source's or one of its strips').
    package func sourceChain(ofKey key: String) -> Int? {
        mixSources.firstIndex { $0.chainKey == key }.map { sourceChain($0) }
    }

    /// The chains a source in a mix can run through: its shared one, the other chains of the
    /// same source (by the mixes that use them), and a new one of its own.
    package func chainChoices(for source: MixSource) -> [(key: String?, title: String)] {
        let own = Set(engineMixes.flatMap(\.sources).filter { $0.kind.key == source.kind.key && $0.chain != nil }.compactMap(\.chain))
        let others = own.sorted().map { key -> (key: String?, title: String) in
            (key, String(localized: "Chain of \(mixNames(using: key))"))
        }
        return [(nil, String(localized: "Shared chain"))] + others
    }

    /// The mixes whose sources run through a chain, by name.
    package func mixNames(using chainKey: String) -> String {
        let names = inputMixes.enumerated().filter { $0.element.sources.contains { $0.chainKey == chainKey } }
            .map { mixName($0.offset) }
        return names.joined(separator: ", ")
    }

    /// Lets a source in a mix run through another chain (`nil`: the shared one; `newOwn`: a
    /// new, empty one for this mix).
    package func setChain(_ key: String?, newOwn: Bool = false, for source: UUID, in mix: UUID) {
        updateSource(source, in: mix) { source in
            source.chain = newOwn ? MixSource.newChainKey(for: source.kind) : key
        }
    }

    /// The mix source whose chain this is, if it is one.
    package func sourceIndex(ofChain pair: Int) -> Int? {
        chainLayout.source(ofChain: pair)
    }

    /// The key of a mix's chain among `sourceChains` (where it is kept, like a source's).
    package static func mixChainKey(_ mixID: UUID) -> String {
        InputMix.chainKey(mixID)
    }

    /// The chain index of a mix.
    package func mixChain(of mixID: UUID) -> Int? {
        inputMixes.firstIndex { $0.id == mixID }.map(chainLayout.mixChain)
    }

    /// The mix whose chain this is, if it is one.
    package func mix(ofChain index: Int) -> InputMix? {
        chainLayout.mix(ofChain: index).map { inputMixes[$0] }
    }

    /// The chain indices of all mixes.
    package var mixChainIndices: [Int] {
        chainLayout.mixChains
    }

    // MARK: Post-fader chains

    package static let postChainBase = EffectEngine.postChainBase

    /// The chain index of an output pair's post-fader chain (after its volume).
    package func postChain(_ pair: Int) -> Int {
        chainLayout.postChain(pair)
    }

    /// The output pair whose post-fader chain this is, if it is one.
    package func pair(ofPostChain index: Int) -> Int? {
        chainLayout.pair(ofPostChain: index)
    }

    /// The output pair whose chain this is: its own (pre-fader) or its post-fader chain.
    package func outputPair(ofChain index: Int) -> Int? {
        chainLayout.outputPair(ofChain: index)
    }

    /// The post-fader chains of all output pairs.
    package var postChainIndices: [Int] {
        chainLayout.postChains
    }

    // MARK: Mixes' post-fader chains

    package static let mixPostChainBase = EffectEngine.mixPostChainBase

    /// The key of a mix's post-fader chain among `sourceChains`.
    package static func mixPostChainKey(_ mixID: UUID) -> String {
        InputMix.postChainKey(mixID)
    }

    /// The chain index of a mix's post-fader chain (after its gain and balance).
    package func mixPostChain(of mixID: UUID) -> Int? {
        inputMixes.firstIndex { $0.id == mixID }.map(chainLayout.mixPostChain)
    }

    /// The mix whose post-fader chain this is, if it is one.
    package func mix(ofPostChain index: Int) -> InputMix? {
        chainLayout.mix(ofPostChain: index).map { inputMixes[$0] }
    }

    /// The post-fader chains of all mixes.
    package var mixPostChainIndices: [Int] {
        chainLayout.mixPostChains
    }

    /// The chain after the fader of an output's or a mix's chain (before it), if it has one.
    package func postFaderChain(of chain: Int) -> Int? {
        chainLayout.postFaderChain(of: chain)
    }

    /// The chain before the fader of an output's or a mix's post-fader chain.
    package func preFaderChain(of chain: Int) -> Int? {
        chainLayout.preFaderChain(of: chain)
    }

    /// Every chain there is: the pairs', the mix sources', the mixes', the post-fader ones.
    package var allChainIndices: [Int] {
        #if MINIMAL
            // Only the outputs' chains (the effects window shows them); the sources' and mixes'
            // chains of the full version – effects and gains not shown here – are ignored.
            chainLayout.all(minimal: true)
        #else
            chainLayout.all()
        #endif
    }

    /// The key a chain is kept under in `sourceChains`: a mix source's, a mix's, or a pair's
    /// post-fader chain ("post:<pair>").
    package func chainKey(ofChain index: Int) -> String? {
        if let output = self.pair(ofPostChain: index) {
            return ChainLayout.postChainKey(output)
        }
        if let mix = mix(ofPostChain: index) {
            return Self.mixPostChainKey(mix.id)
        }
        if let source = sourceIndex(ofChain: index) {
            return mixSources[source].chainKey
        }
        return mix(ofChain: index).map { Self.mixChainKey($0.id) }
    }

    package func sourceChainEntry(_ key: String) -> SourceChain {
        sourceChains.first { $0.key == key } ?? SourceChain(key: key)
    }

    package func updateSourceChain(_ key: String, _ change: (inout SourceChain) -> Void) {
        if let index = sourceChains.firstIndex(where: { $0.key == key }) {
            change(&sourceChains[index])
        } else {
            var chain = SourceChain(key: key)
            change(&chain)
            sourceChains.append(chain)
        }
    }

    /// The chains the effects window offers: the pairs', then the mix sources'.
    package var editorPairs: [Int] {
        chainPairs + mixSources.indices.map { sourceChain($0) } + mixChainIndices + chainPairs.map { postChain($0) }
            + mixPostChainIndices
    }

    /// A mix source's name: the application's, or the input's.
    package func sourceName(_ kind: MixSource.Kind) -> String {
        let names = inputNames
        func input(_ channel: Int) -> String {
            channel < names.count ? names[channel] : String(localized: "Input \(channel + 1)")
        }
        switch kind {
        case let .app(_, name): return name
        case let .input(channel): return input(channel)
        case let .inputPair(first): return "\(input(first)) + \(input(first + 1))"
        case let .device(_, name): return name
        case .others: return String(localized: "Everything else")
        }
    }

    /// Every change of a mix goes through here (names without spaces at their ends).
    package func updateMix(_ id: UUID, _ change: (inout InputMix) -> Void) {
        guard let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        touchMix(id)
        var mix = inputMixes[index]
        change(&mix)
        mix.sources = Array(mix.sources.prefix(InputMix.maxSources))
        let before = inputMixes[index]
        let volumeChanged = mix.volumeDB != before.volumeDB
        inputMixes[index] = mix
        spreadMixChange(before: before, after: mix)
        // Linked faders follow (all at the same value) – mixes and outputs.
        if volumeChanged {
            followLinks(of: id, from: before.volumeDB, db: mix.volumeDB)
        }
    }

    @discardableResult
    package func addMix() -> UUID? {
        guard inputMixes.count < InputMix.maxMixes else { return nil }
        // No name of its own: "Mix n" by its place in the mixer.
        let mix = InputMix(name: "")
        inputMixes.append(mix)
        // The default chain for new mixes (Rules), once its chain is there.
        if let name = newItemDefaults.mixChain, let url = chainFile(named: name) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let index = mixChain(of: mix.id), chain(for: index).isEmpty else { return }
                loadChain(url, into: index, append: false)
            }
        }
        return mix.id
    }

    package func removeMix(_ id: UUID) {
        // Mixes playing into it no longer do.
        for other in inputMixes where other.intoMixes.contains(id) {
            updateMix(other.id) { $0.setRoutes(intoMix: id, 0) }
        }
        // The last mix stays (there is always a mix).
        guard inputMixes.count > 1, let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        // Routes that played this mix go off; later mixes move up one place.
        let shifted = routes.removingMix(at: index)
        if shifted != routes {
            routes = shifted
        }
        // The sources' chains stay (for when a source is added again).
        inputMixes.remove(at: index)
    }

    package func addSource(_ kind: MixSource.Kind, to mix: UUID) {
        // A loopback device's input MasterChain also plays on: it would feed back into itself.
        refreshFeedbackInputs(force: true)
        // (The matrix and the add menu don't offer it; this keeps URL commands and the like out.)
        if Self.source(kind, uses: feedbackInputs) {
            Log.model.note("not adding %@: it would feed back", kind.key)
            return
        }
        if kind == .others {
            return setPlaysEverythingElse(mix, true)
        }
        updateMix(mix) { $0.add(MixSource(kind: kind)) }
        if case .app = kind {
            return
        }
        checkInputAccess()
    }

    /// The mixes a source (by `MixSource.Kind.key`) is in.
    package func mixes(containing key: String) -> [UUID] {
        inputMixes.filter { $0.sources.contains { $0.kind.key == key } }.map(\.id)
    }

    /// A source also in another mix: a strip of its own there (its level, pan, mute), the same
    /// effect chain (it runs once). It stays where it is.
    package func copySource(_ source: MixSource, to target: UUID) {
        guard source.kind != .others else { return }
        var copy = source
        copy.id = UUID()
        copy.solo = false
        updateMix(target) { $0.add(copy) }
    }

    /// Links a source's fader with the same source's linked faders in other mixes (or unlinks
    /// it). Linked, it takes their level.
    package func setGainLinked(_ linked: Bool, source: UUID, in mix: UUID) {
        let key = inputMixes.first { $0.id == mix }?.sources.first { $0.id == source }?.kind.key
        let level = key.flatMap { inputMixes.linkedGain(for: $0, except: source) }
        updateSource(source, in: mix) { source in
            source.linkedGain = linked
            if linked, let level {
                source.gainDB = level
            }
        }
    }

    // MARK: Faders dragged live

    /// Whether a fader of this strip can be dragged live (straight to the engine, the model when
    /// let go): not while other strips follow it (a fader link, several strips marked).
    private func movesAlone(_ id: UUID) -> Bool {
        mixerState.selectedStrips.count <= 1 && !mixerGroups.contains { $0.kind == .link && $0.members.contains(id) }
    }

    /// A mix's fader dragged: its volume to the engine only (the mixes as it plays them, with
    /// this one changed); false if it can't go so (then the model takes each step).
    package func liveMixVolume(_ id: UUID, _ db: Double) -> Bool {
        guard movesAlone(id) else { return false }
        var mixes = router.mixes
        guard let index = mixes.firstIndex(where: { $0.id == id }) else { return false }
        mixes[index].volumeDB = db
        router.setMixes(mixes)
        return true
    }

    /// A source's fader dragged: its level to the engine only (see `liveMixVolume`).
    package func liveSourceGain(_ source: UUID, in mix: UUID, _ db: Double) -> Bool {
        guard movesAlone(source) else { return false }
        var mixes = router.mixes
        guard let m = mixes.firstIndex(where: { $0.id == mix }),
              let s = mixes[m].sources.firstIndex(where: { $0.id == source }) else { return false }
        mixes[m].sources[s].gainDB = db
        router.setMixes(mixes)
        return true
    }

    package func updateSource(_ source: UUID, in mix: UUID, _ change: (inout MixSource) -> Void) {
        var changed: MixSource?
        var before: MixSource?
        updateMix(mix) { mix in
            guard let index = mix.sources.firstIndex(where: { $0.id == source }) else { return }
            before = mix.sources[index]
            change(&mix.sources[index])
            changed = mix.sources[index]
        }
        // A source's change touches the source, not its mix.
        if let changed { touchSource(changed) }
        if let changed, let before {
            spreadSourceChange(mix: mix, before: before, after: changed)
        }
        // A linked fader moves the same source's linked faders in the other mixes.
        if let changed, let before, changed.linkedGain, changed.gainDB != before.gainDB {
            let followed = inputMixes.followingLinkedGain(of: changed, in: mix)
            if followed != inputMixes {
                inputMixes = followed
            }
        }
        // And the strips of its fader links (mixes, outputs, other sources).
        if let changed, let before, changed.gainDB != before.gainDB {
            followLinks(of: changed.id, from: before.gainDB, db: changed.gainDB)
        }
    }

    /// The applications playing now that are in no mix (they play in "Everything else"), each
    /// with an ID that stays the same per application.
    package func appsInNoMix() -> [MixSource] {
        // Playing to the output that is captured (not only to a MasterChain device, as a browser
        // whose tabs all play there). (Capturing every interface: wherever they play.)
        let captured: String? = capturesAllDevices ? nil : (captureDevice?.uid ?? CA.defaultOutputDeviceUID())
        // "MasterChain System": its sub-devices count as it (see `systemDeviceUIDs`).
        let capturedUIDs: Set<String>? = captured.map { $0 == MasterChainDevices.systemUID ? MasterChainDevices.systemDeviceUIDs() : [$0] }
        refreshPlayingProcesses()
        let playing = processesRead.processes.filter { process in
            (process.outputDevices.isEmpty || capturedUIDs.map { !$0.isDisjoint(with: process.outputDevices) } ?? true)
        }.map(\.bundleID)
        let inMixes = Set(InputMixStorage.capturedApps(inputMixes))
        return runningApps().filter { app in
            !inMixes.contains(app.bundleID) && playing.contains { InputMixStorage.process($0, belongsTo: app.bundleID) }
        }
        .map { app in MixSource(id: Self.stableID(app.bundleID), kind: .app(bundleID: app.bundleID, name: app.name)) }
    }

    /// Whether a source is a MasterChain (or other) device nothing plays to now – no other
    /// application does output on it (the mixer hides its strip then).
    package func isIdleDevice(_ kind: MixSource.Kind) -> Bool {
        guard case let .device(uid, _) = kind else { return false }
        let now = Date()
        refreshPlayingProcesses(now)
        let own = getpid()
        if processesRead.processes.contains(where: { $0.pid != own && $0.outputDevices.contains(uid) }) {
            return false
        }
        // Core Audio doesn't always name the device a process plays to (an aggregate's sub-device
        // instead): what MasterChain hears on it counts too, for a few seconds.
        let peaks = router.takeCaptureMeters("device:\(uid)")
        if max(peaks.left, peaks.right) > 0.0001 {
            deviceLastHeard[uid] = now
        }
        return now.timeIntervalSince(deviceLastHeard[uid] ?? .distantPast) > 5
    }

    /// Whether an application source plays nothing now (no process of it outputs audio).
    /// The playing processes read anew in the background when older than a second (the first
    /// time right here: there is nothing to show yet).
    package func refreshPlayingProcesses(_ now: Date = Date()) {
        guard now.timeIntervalSince(processesRead.time) > 1, !processesReading else { return }
        if processesRead.time == .distantPast {
            processesRead = (now, CA.audioProcessInfos().filter(\.playing))
            return
        }
        processesReading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let processes = CA.audioProcessInfos().filter(\.playing)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.processesRead = (Date(), processes)
                    self?.processesReading = false
                }
            }
        }
    }

    package func isIdleApp(_ kind: MixSource.Kind) -> Bool {
        guard case let .app(bundleID, _) = kind else { return false }
        let now = Date()
        refreshPlayingProcesses(now)
        // Playing now (its helpers too); hidden only after 5 s of silence (no flicker in pauses).
        if processesRead.processes.contains(where: { $0.bundleID == bundleID || $0.bundleID.hasPrefix(bundleID + ".") }) {
            deviceLastHeard["app:" + bundleID] = now
            return false
        }
        return now.timeIntervalSince(deviceLastHeard["app:" + bundleID] ?? .distantPast) > 5
    }

    /// An ID derived from a text (the same every time).
    package static func stableID(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Opens the effect chain of a mix's source in the effects window.
    package func openSourceChain(_ source: MixSource, in _: UUID) {
        if let chain = sourceChain(of: source) {
            showEffectsEditor(pair: chain)
        }
    }

    package func removeSource(_ source: UUID, from mix: UUID) {
        // Everything else: out of a mix only while another one plays it.
        if inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == source })?.kind == .others {
            return setPlaysEverythingElse(mix, false)
        }
        updateMix(mix) { $0.sources.removeAll { $0.id == source } }
    }

    /// Moves a source from one mix to another (with its level, pan and chain). Into a mix that has
    /// it already: only taken out of the first.
    package func moveSource(_ source: UUID, from mix: UUID, to target: UUID) {
        let mixes = inputMixes.moving(source: source, from: mix, to: target)
        if mixes != inputMixes {
            changeMixes { inputMixes = mixes }
        }
    }

    /// A drop in the mixer: on a mix (`target`), or on the stereo mix (nil). Returns whether it
    /// did something.
    @discardableResult
    package func dropInMixer(_ items: [String], on target: UUID?) -> Bool {
        let target = target ?? everythingElseMixes.first ?? inputMixes.first?.id ?? UUID()
        // A mix dragged by its strip's top: before the mix it is dropped on.
        if let item = items.first(where: { $0.hasPrefix(Self.mixDragPrefix) }),
           let moved = UUID(uuidString: String(item.dropFirst(Self.mixDragPrefix.count)))
        {
            moveMix(moved, before: target)
            return true
        }
        // ⌘ held while dropping: the source gets a strip there as well (it stays where it was).
        let duplicates = NSEvent.modifierFlags.contains(.command)
        var done = false
        for item in items {
            switch MixerDrag(item) {
            case let .source(mix, source):
                guard mix != target else { continue }
                if duplicates, let found = inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == source }) {
                    copySource(found, to: target)
                } else {
                    moveSource(source, from: mix, to: target)
                }
                done = true
            case let .app(bundleID, name):
                addSource(.app(bundleID: bundleID, name: name), to: target)
                done = true
            case nil:
                continue
            }
        }
        return done
    }

    /// A mix one place to the left (-1) or right (+1) in the mixer (and in every list of mixes);
    /// the stereo mix too.
    package func moveMix(_ id: UUID, by step: Int) {
        if let ids = inputMixes.order(moving: id, by: step) {
            setMixerOrder(ids)
        }
    }

    /// A mix put before another one (nil: at the end).
    package func moveMix(_ id: UUID, before other: UUID?) {
        if let ids = inputMixes.order(moving: id, before: other) {
            setMixerOrder(ids)
        }
    }

    /// Applications that are running now and can be added to a mix (regular apps, not
    /// MasterChain, and programs without an app that use audio), by name.
    package func runningApps() -> [(bundleID: String, name: String)] {
        // Asked by the views on every redraw: read anew in the background (at most once a
        // second), the last answer meanwhile; only the very first time here and now.
        let now = Date()
        if runningAppsRead.time != .distantPast {
            if now.timeIntervalSince(runningAppsRead.time) > 1, !runningAppsReading {
                runningAppsReading = true
                let own = Bundle.main.bundleIdentifier
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let apps = Self.readRunningApps(own: own)
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated {
                            self?.runningAppsRead = (Date(), apps)
                            self?.runningAppsReading = false
                        }
                    }
                }
            }
            return runningAppsRead.apps
        }
        let apps = Self.readRunningApps(own: Bundle.main.bundleIdentifier)
        runningAppsRead = (now, apps)
        return apps
    }

    /// The running applications and programs without an app, by name (asks macOS and Core
    /// Audio: also off the main thread).
    nonisolated static func readRunningApps(own: String?) -> [(bundleID: String, name: String)] {
        var seen = Set<String>()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
        // Programs started in a terminal (mpv, …): no app, no bundle ID – by their name.
        let programs = CA.programsWithoutBundle().compactMap { id -> (bundleID: String, name: String)? in
            guard seen.insert(id).inserted else { return nil }
            return (id, String(id.dropFirst(CA.executablePrefix.count)))
        }
        return (apps + programs)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    package func isAppRunning(_ bundleID: String) -> Bool {
        if bundleID.hasPrefix(CA.executablePrefix) {
            return CA.programsWithoutBundle().contains(bundleID)
        }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// The application's icon (also when it isn't running).
    package func appIcon(_ bundleID: String) -> NSImage? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let icon = app.icon {
            return icon
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Diagnosis: a capture's level after its chain (left, right; linear).
    package func captureLevel(_ key: String) -> (Float, Float) {
        guard let source = mixSources.first(where: { $0.kind.key == key }) else { return (0, 0) }
        let probe = MixSource(kind: source.kind, chain: source.chainKey == source.kind.key ? nil : source.chainKey)
        let levels = sourceMeters(probe, in: Self.diagnosisMix)
        return (levels.left, levels.right)
    }

    /// Diagnosis of the captures (see `StereoRouter.captureDiagnosis`).
    package func captureDiagnosis() -> (inputChannels: Int, mainTapChannels: Int, captureChannels: Int, captures: [StereoRouter.CaptureInfo],
                                layoutVerified: Bool?)
    {
        router.captureDiagnosis()
    }

    /// An effect whose latency changed since: its dry signal follows at once – after a chain
    /// rebuild when it had none before (the delay line is made then).
    package func followLatencies() {
        guard audioState.isRunning else { return }
        // Only effects that are blended with their dry signal: at 100 % wet the latency
        // doesn't matter (and a change of dry/wet sets the chains up anew anyway).
        let blended = Set((pairEffects + sourceChains.map(\.effects)).flatMap(\.self).filter { $0.wet < 1 && !$0.bypassed }.map(\.id))
        guard !blended.isEmpty else { return }
        let rate = router.sampleRate
        var rebuild = false
        for (id, node) in effectState.effectNodes where blended.contains(id) {
            let latency = node.latencyFrames(sampleRate: rate)
            let before = audioState.appliedLatencies[id] ?? 0
            guard latency != before else { continue }
            node.setLatency(latency)
            audioState.appliedLatencies[id] = latency
            if before == 0, latency > 0 {
                rebuild = true
            }
        }
        if rebuild {
            pushEffects()
        }
    }

    /// Current input and output peak levels (linear) of a running effect.
    package func meterLevels(_ slotID: UUID) -> (input: Float, output: Float)? {
        guard let node = effectState.effectNodes[slotID] else { return nil }
        return (node.inputPeak, node.outputPeak)
    }
}
