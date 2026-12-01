import AppKit
import Carbon.HIToolbox
@preconcurrency import AudioToolbox
import AVFoundation
import CoreAudio
import CryptoKit
import Foundation
import Observation
import MasterChainCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension RouterModel {

    /// The chain index ("pair") of mix source `index` (in `mixSources`).
    func sourceChain(_ index: Int) -> Int { Self.sourceChainBase + index }

    /// The chain index of a mix's source.
    func sourceChain(of source: MixSource) -> Int? {
        mixSources.firstIndex { $0.chainKey == source.chainKey }.map { sourceChain($0) }
    }

    /// The chains a source in a mix can run through: its shared one, the other chains of the
    /// same source (by the mixes that use them), and a new one of its own.
    func chainChoices(for source: MixSource) -> [(key: String?, title: String)] {
        let own = Set(engineMixes.flatMap(\.sources).filter { $0.kind.key == source.kind.key && $0.chain != nil }.compactMap(\.chain))
        let others = own.sorted().map { key -> (key: String?, title: String) in
            (key, String(localized: "Chain of \(mixNames(using: key))"))
        }
        return [(nil, String(localized: "Shared chain"))] + others
    }

    /// The mixes whose sources run through a chain, by name.
    func mixNames(using chainKey: String) -> String {
        let names = inputMixes.enumerated().filter { $0.element.sources.contains { $0.chainKey == chainKey } }
            .map { mixName($0.offset) }
        return names.joined(separator: ", ")
    }

    /// Lets a source in a mix run through another chain (`nil`: the shared one; `newOwn`: a
    /// new, empty one for this mix).
    func setChain(_ key: String?, newOwn: Bool = false, for source: UUID, in mix: UUID) {
        updateSource(source, in: mix) { source in
            source.chain = newOwn ? MixSource.newChainKey(for: source.kind) : key
        }
    }

    /// The mix source whose chain this is, if it is one.
    func sourceIndex(ofChain pair: Int) -> Int? {
        let index = pair - Self.sourceChainBase
        return index >= 0 && index < mixSources.count ? index : nil
    }

    /// The key of a mix's chain among `sourceChains` (where it is kept, like a source's).
    static func mixChainKey(_ mixID: UUID) -> String { "mix:" + mixID.uuidString }

    /// The chain index of a mix.
    func mixChain(of mixID: UUID) -> Int? {
        return inputMixes.firstIndex { $0.id == mixID }.map { Self.mixChainBase + $0 }
    }

    /// The mix whose chain this is, if it is one.
    func mix(ofChain index: Int) -> InputMix? {
        let m = index - Self.mixChainBase
        return m >= 0 && m < inputMixes.count && m < EffectEngine.maxMixes ? inputMixes[m] : nil
    }

    /// The chain indices of all mixes.
    var mixChainIndices: [Int] {
        (0..<min(inputMixes.count, EffectEngine.maxMixes)).map { Self.mixChainBase + $0 }
    }

    /// The key a chain is kept under in `sourceChains`: a mix source's, or a mix's.
    func chainKey(ofChain index: Int) -> String? {
        if let source = sourceIndex(ofChain: index) { return mixSources[source].chainKey }
        return mix(ofChain: index).map { Self.mixChainKey($0.id) }
    }

    func sourceChainEntry(_ key: String) -> SourceChain {
        sourceChains.first { $0.key == key } ?? SourceChain(key: key)
    }

    func updateSourceChain(_ key: String, _ change: (inout SourceChain) -> Void) {
        if let index = sourceChains.firstIndex(where: { $0.key == key }) {
            change(&sourceChains[index])
        } else {
            var chain = SourceChain(key: key)
            change(&chain)
            sourceChains.append(chain)
        }
    }

    /// The chains the effects window offers: the pairs', then the mix sources'.
    var editorPairs: [Int] {
        chainPairs + mixSources.indices.map { sourceChain($0) } + mixChainIndices
    }

    /// A mix source's name: the application's, or the input's.
    func sourceName(_ kind: MixSource.Kind) -> String {
        let names = inputNames
        func input(_ channel: Int) -> String {
            channel < names.count ? names[channel] : String(localized: "Input \(channel + 1)")
        }
        switch kind {
        case .app(_, let name): return name
        case .input(let channel): return input(channel)
        case .inputPair(let first): return "\(input(first)) + \(input(first + 1))"
        case .device(_, let name): return name
        case .others: return String(localized: "Everything else")
        }
    }

    // MARK: Routing of the mixes (menu bar and mixer show the same)

    /// The input mixes (indices) that play on a pair.
    func mixes(onPair pair: Int) -> [Int] {
        inputMixes.indices.filter { inputMixes[$0].outputPairs.contains(pair) }
    }

    /// Lets an input mix play on a pair (through the pair's chain, with what it plays) or not.
    func setMix(_ index: Int, onPair pair: Int, _ on: Bool) {
        guard index < inputMixes.count else { return }
        updateMix(inputMixes[index].id) { $0.setPlaying(onPair: pair, on) }
    }

    /// An input mix's points on a pair (see `InputMix.RouteBit`; 0: off the pair).
    func setMixRoutes(_ index: Int, onPair pair: Int, _ bits: Int) {
        guard index < inputMixes.count else { return }
        updateMix(inputMixes[index].id) { $0.setRoutes(bits, onPair: pair) }
    }

    /// A mix's name (as in the routing).
    func mixName(_ index: Int) -> String {
        guard index < inputMixes.count else { return String(localized: "Mix \(index + 1)") }
        return displayName(ofMix: inputMixes[index].id)
    }

    /// The mixes in the mixer's order.
    var mixerOrder: [UUID] { inputMixes.map(\.id) }

    /// A mix's name: its own, or "Mix n" by its place in the mixer.
    func displayName(ofMix id: UUID) -> String {
        let mix = inputMixes.first { $0.id == id }
        let name = mix?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        return String(localized: "Mix \((mixerOrder.firstIndex(of: id) ?? 0) + 1)")
    }


    /// The mixes in a new order.
    func setMixerOrder(_ ids: [UUID]) {
        let mixes = inputMixes.ordered(ids)
        if mixes.map(\.id) != inputMixes.map(\.id) { inputMixes = mixes }
    }

    /// The mix new applications go to (the stereo mix when the one chosen is gone).
    /// The mix docked on the mixer's left, if it is there.
    var dockedMix: UUID? {
        mixerState.dockedMixID.flatMap { id in inputMixes.contains { $0.id == id } ? id : nil }
    }

    /// The mixes applications that start playing (without a rule) arrive in, in the mixer's
    /// order – one at least (the stored choice, else the first mix).
    var newAppMixes: [UUID] {
        let chosen = Set(mixerState.newAppMixIDs)
        let valid = inputMixes.map(\.id).filter { chosen.contains($0) }
        return valid.isEmpty ? inputMixes.first.map { [$0.id] } ?? [] : valid
    }

    func isNewAppMix(_ id: UUID) -> Bool { newAppMixes.contains(id) }

    /// What "Everything else" is (its tooltips).
    static var everythingElseHelp: String {
        String(localized: "Everything else: what plays in no mix of its own – system sounds and alerts, background processes, applications without a strip in any mix (not the ones a rule leaves out of MasterChain). It plays in every mix it is routed to (input matrix), as it is.")
    }

    /// New applications into a mix too, or not any more (not out of the last one).
    func setNewAppMix(_ id: UUID, _ on: Bool) {
        var ids = Set(newAppMixes)
        if on { ids.insert(id) } else {
            guard ids.count > 1 else { return }
            ids.remove(id)
        }
        mixerState.newAppMixIDs = inputMixes.map(\.id).filter { ids.contains($0) }
    }

    /// The mixes that play everything else (what plays in no mix of its own, as it is: no strip,
    /// unity gain) – one at least; "Everything else" can be routed into several (input matrix, a
    /// mix's menu). Where new applications arrive is chosen apart (`newAppMixes`).
    var everythingElseMixes: [UUID] {
        inputMixes.filter { $0.sources.contains { $0.kind == .others } }.map(\.id)
    }

    func playsEverythingElse(_ id: UUID) -> Bool {
        inputMixes.first { $0.id == id }?.sources.contains { $0.kind == .others } ?? false
    }

    /// Everything else into a mix, or out of it (not out of the last one).
    func setPlaysEverythingElse(_ id: UUID, _ on: Bool) {
        if on {
            guard !playsEverythingElse(id) else { return }
            updateMix(id) { $0.sources.insert(MixSource(kind: .others), at: 0) }
        } else {
            guard playsEverythingElse(id), everythingElseMixes.count > 1 else { return }
            updateMix(id) { $0.sources.removeAll { $0.kind == .others } }
        }
        ensureEverythingElse()
    }

    /// There is always a mix, and everything else plays in one at least.
    func ensureEverythingElse() {
        guard mixerState.mixesLoaded, !mixerState.ensuringEverythingElse else { return }
        mixerState.ensuringEverythingElse = true
        defer { mixerState.ensuringEverythingElse = false }
        // The first one plays on all outputs.
        if inputMixes.isEmpty { inputMixes = [InputMix(name: "", outputPairs: Array(0..<pairCount))] }
        if everythingElseMixes.isEmpty {
            if let first = inputMixes.first?.id { updateMix(first) { $0.sources.insert(MixSource(kind: .others), at: 0) } }
        }
    }

    func launchKey(_ bundleID: String) -> String {
        let pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.processIdentifier ?? 0
        return "default:\(bundleID)#\(pid)"
    }


    /// Applications that started playing (in no mix, without a rule) go to every mix chosen for
    /// them – once per launch (taken out there, they play where everything else plays).
    func routeNewApps() {
        let targets = newAppMixes
        guard !targets.isEmpty else { return }
        let ruled = Set(appRules.filter(\.enabled).map(\.bundleID))
        for source in appsInNoMix() {
            guard case .app(let bundleID, let name) = source.kind, !ruled.contains(bundleID) else { continue }
            let launch = launchKey(bundleID)
            guard !appliedRuleLaunches.contains(launch) else { continue }
            appliedRuleLaunches.insert(launch)
            for target in targets { addSource(.app(bundleID: bundleID, name: name), to: target) }
        }
    }

    /// Every change of a mix goes through here (names without spaces at their ends).
    func updateMix(_ id: UUID, _ change: (inout InputMix) -> Void) {
        guard let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        var mix = inputMixes[index]
        change(&mix)
        mix.sources = Array(mix.sources.prefix(InputMix.maxSources))
        inputMixes[index] = mix
    }

    @discardableResult
    func addMix() -> UUID? {
        guard inputMixes.count < InputMix.maxMixes else { return nil }
        // No name of its own: "Mix n" by its place in the mixer.
        let mix = InputMix(name: "")
        inputMixes.append(mix)
        return mix.id
    }

    func removeMix(_ id: UUID) {
        // The last mix stays (there is always a mix).
        guard inputMixes.count > 1, let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        // Routes that played this mix go off; later mixes move up one place.
        let shifted = routes.removingMix(at: index)
        if shifted != routes { routes = shifted }
        // The sources' chains stay (for when a source is added again).
        inputMixes.remove(at: index)
    }

    func addSource(_ kind: MixSource.Kind, to mix: UUID) {
        // A loopback device's input MasterChain also plays on: it would feed back into itself.
        refreshFeedbackInputs()
        // (The matrix and the add menu don't offer it; this keeps URL commands and the like out.)
        if Self.source(kind, uses: feedbackInputs) {
            Log.model.note("not adding %@: it would feed back", kind.key)
            return
        }
        if kind == .others { return setPlaysEverythingElse(mix, true) }
        updateMix(mix) { $0.add(MixSource(kind: kind)) }
        if case .app = kind { return }
        checkInputAccess()
    }

    /// The mixes a source (by `MixSource.Kind.key`) is in.
    func mixes(containing key: String) -> [UUID] {
        inputMixes.filter { $0.sources.contains { $0.kind.key == key } }.map(\.id)
    }

    /// A source also in another mix: a strip of its own there (its level, pan, mute), the same
    /// effect chain (it runs once). It stays where it is.
    func copySource(_ source: MixSource, to target: UUID) {
        guard source.kind != .others else { return }
        var copy = source
        copy.id = UUID()
        copy.solo = false
        updateMix(target) { $0.add(copy) }
    }

    /// Links a source's fader with the same source's linked faders in other mixes (or unlinks
    /// it). Linked, it takes their level.
    func setGainLinked(_ linked: Bool, source: UUID, in mix: UUID) {
        let key = inputMixes.first { $0.id == mix }?.sources.first { $0.id == source }?.kind.key
        let level = key.flatMap { inputMixes.linkedGain(for: $0, except: source) }
        updateSource(source, in: mix) { source in
            source.linkedGain = linked
            if linked, let level { source.gainDB = level }
        }
    }

    func updateSource(_ source: UUID, in mix: UUID, _ change: (inout MixSource) -> Void) {
        var changed: MixSource?
        var before: MixSource?
        updateMix(mix) { mix in
            guard let index = mix.sources.firstIndex(where: { $0.id == source }) else { return }
            before = mix.sources[index]
            change(&mix.sources[index])
            changed = mix.sources[index]
        }
        // A linked fader moves the same source's linked faders in the other mixes.
        if let changed, let before, changed.linkedGain, changed.gainDB != before.gainDB {
            let followed = inputMixes.followingLinkedGain(of: changed, in: mix)
            if followed != inputMixes { inputMixes = followed }
        }
    }

    /// The applications playing now that are in no mix (they play in "Everything else"), each
    /// with an ID that stays the same per application.
    func appsInNoMix() -> [MixSource] {
        // Playing to the output that is captured (not only to a MasterChain device, as a browser
        // whose tabs all play there). (Capturing every interface: wherever they play.)
        let captured: String? = capturesAllDevices ? nil : (captureDevice?.uid ?? CA.defaultOutputDeviceUID())
        let playing = CA.audioProcessInfos().filter { process in
            process.playing && (process.outputDevices.isEmpty || captured.map { process.outputDevices.contains($0) } ?? true)
        }.map(\.bundleID)
        let inMixes = Set(InputMixStorage.capturedApps(inputMixes))
        return runningApps().filter { app in
            !inMixes.contains(app.bundleID) && playing.contains { InputMixStorage.process($0, belongsTo: app.bundleID) }
        }
        .map { app in MixSource(id: Self.stableID(app.bundleID), kind: .app(bundleID: app.bundleID, name: app.name)) }
    }

    /// Whether a source is a MasterChain (or other) device nothing plays to now – no other
    /// application does output on it (the mixer hides its strip then).
    func isIdleDevice(_ kind: MixSource.Kind) -> Bool {
        guard case .device(let uid, _) = kind else { return false }
        let now = Date()
        if now.timeIntervalSince(processesRead.time) > 1 {
            processesRead = (now, CA.audioProcessInfos().filter(\.playing))
        }
        let own = getpid()
        if processesRead.processes.contains(where: { $0.pid != own && $0.outputDevices.contains(uid) }) { return false }
        // Core Audio doesn't always name the device a process plays to (an aggregate's sub-device
        // instead): what MasterChain hears on it counts too, for a few seconds.
        let peaks = router.takeCaptureMeters("device:\(uid)")
        if max(peaks.left, peaks.right) > 0.0001 { deviceLastHeard[uid] = now }
        return now.timeIntervalSince(deviceLastHeard[uid] ?? .distantPast) > 5
    }

    /// An ID derived from a text (the same every time).
    static func stableID(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Opens the effect chain of a mix's source in the effects window.
    func openSourceChain(_ source: MixSource, in mix: UUID) {
        if let chain = sourceChain(of: source) { showEffectsEditor(pair: chain) }
    }

    func removeSource(_ source: UUID, from mix: UUID) {
        // Everything else: out of a mix only while another one plays it.
        if inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == source })?.kind == .others {
            return setPlaysEverythingElse(mix, false)
        }
        updateMix(mix) { $0.sources.removeAll { $0.id == source } }
    }

    /// Moves a source from one mix to another (with its level, pan and chain). Into a mix that has
    /// it already: only taken out of the first.
    func moveSource(_ source: UUID, from mix: UUID, to target: UUID) {
        let mixes = inputMixes.moving(source: source, from: mix, to: target)
        if mixes != inputMixes { changeMixes { inputMixes = mixes } }
    }

    /// A drop in the mixer: on a mix (`target`), or on the stereo mix (nil). Returns whether it
    /// did something.
    @discardableResult
    func dropInMixer(_ items: [String], on target: UUID?) -> Bool {
        let target = target ?? everythingElseMixes.first ?? inputMixes.first?.id ?? UUID()
        // A mix dragged by its strip's top: before the mix it is dropped on.
        if let item = items.first(where: { $0.hasPrefix(Self.mixDragPrefix) }),
           let moved = UUID(uuidString: String(item.dropFirst(Self.mixDragPrefix.count))) {
            moveMix(moved, before: target)
            return true
        }
        // ⌘ held while dropping: the source gets a strip there as well (it stays where it was).
        let duplicates = NSEvent.modifierFlags.contains(.command)
        var done = false
        for item in items {
            switch MixerDrag(item) {
            case .source(let mix, let source):
                guard mix != target else { continue }
                if duplicates, let found = inputMixes.first(where: { $0.id == mix })?.sources.first(where: { $0.id == source }) {
                    copySource(found, to: target)
                } else {
                    moveSource(source, from: mix, to: target)
                }
                done = true
            case .app(let bundleID, let name):
                addSource(.app(bundleID: bundleID, name: name), to: target)
                done = true
            case nil:
                continue
            }
        }
        return done
    }

    /// An input mix's meter levels (left, right; linear), for the meters (called per frame).
    func mixMeters(_ index: Int) -> (left: Float, right: Float) {
        falling(router.takeMixMeters(index), key: "mix-\(index)")
    }

    /// A mix's source's level after its chain (left, right; linear), for the meters. Sources
    /// sharing a chain share it: read by one meter per mix (`mix`), each falling on its own.
    func sourceMeters(_ source: MixSource, in mix: UUID) -> (left: Float, right: Float) {
        guard let index = mixSources.firstIndex(where: { $0.chainKey == source.chainKey }) else { return (0, 0) }
        // The engine's peaks reset when read: meters of other mixes in the same frame reuse them.
        let key = source.chainKey
        let now = Date()
        let peaks: (left: Float, right: Float)
        if let cached = sourcePeaks[key], now.timeIntervalSince(cached.time) < 0.02 {
            peaks = (cached.left, cached.right)
        } else {
            peaks = router.takeSourceMeters(index)
            sourcePeaks[key] = (peaks.left, peaks.right, now)
        }
        return falling(peaks, key: "source-\(mix)-\(key)")
    }

    /// An output pair's meter levels (left, right; linear, after its volume), for the meters.
    /// An output pair's RMS level (left, right; linear).
    func outputRMS(_ pair: Int) -> (left: Float, right: Float) {
        let rms = router.channelRMS()
        let left = 2 * pair < rms.count ? rms[2 * pair] : 0
        let right = 2 * pair + 1 < rms.count ? rms[2 * pair + 1] : left
        return (left, right)
    }

    func outputMeters(_ pair: Int) -> (left: Float, right: Float) {
        let now = Date()
        if now.timeIntervalSince(channelPeaks.time) > 0.015 {
            channelPeaks = (router.takeChannelMeters(), now)
        }
        let peaks = channelPeaks.peaks
        let left = 2 * pair < peaks.count ? peaks[2 * pair] : 0
        let right = 2 * pair + 1 < peaks.count ? peaks[2 * pair + 1] : left
        return falling((left, right), key: "out-\(pair)")
    }

    /// A mix one place to the left (-1) or right (+1) in the mixer (and in every list of mixes);
    /// the stereo mix too.
    func moveMix(_ id: UUID, by step: Int) {
        if let ids = inputMixes.order(moving: id, by: step) { setMixerOrder(ids) }
    }

    /// A mix put before another one (nil: at the end).
    func moveMix(_ id: UUID, before other: UUID?) {
        if let ids = inputMixes.order(moving: id, before: other) { setMixerOrder(ids) }
    }

    func falling(_ peaks: (left: Float, right: Float), key: String) -> (left: Float, right: Float) {
        let now = Date()
        let last = mixMeterLevels[key] ?? (0, 0, now)
        let fall = Float(pow(10, -20 * min(now.timeIntervalSince(last.time), 1) / 20))
        let levels = (left: max(peaks.left, last.left * fall), right: max(peaks.right, last.right * fall))
        mixMeterLevels[key] = (levels.left, levels.right, now)
        return levels
    }

    /// Applications that are running now and can be added to a mix (regular apps, not
    /// MasterChain), by name.
    func runningApps() -> [(bundleID: String, name: String)] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func isAppRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// The application's icon (also when it isn't running).
    func appIcon(_ bundleID: String) -> NSImage? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let icon = app.icon { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Makes the MasterChain audioState.devices other applications (browser tabs) can play to, on the
    /// selected interface.
    func createMasterChainDevices() {
        guard let interface = selectedDevice?.uid else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            return
        }
        // The interface behind MasterChain's outputs (their clock interface).
        let hardware = StereoRouter.subDevices(of: interface)?.main ?? interface
        if let error = MasterChainDevices.create(on: hardware) { audioState.errorMessage = error }
        refreshDevices()
    }

    /// Removes the MasterChain audioState.devices and makes them anew on the selected interface (same
    /// UIDs and names): for a device that misbehaves. Applications playing to them stop.
    func recreateMasterChainDevices() {
        MasterChainDevices.remove()
        createMasterChainDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains(where: { $0.hasPrefix("device:") }) {
            scheduleRestart(reason: "MasterChain devices made anew")
        }
    }

    /// Adds a MasterChain device to the standard ones (Tab 5, 6, …), on the selected interface.
    func addMasterChainDevice() {
        guard let interface = selectedDevice?.uid else {
            audioState.errorMessage = String(localized: "Please select an output device.")
            return
        }
        if let error = MasterChainDevices.add(on: StereoRouter.subDevices(of: interface)?.main ?? interface) { audioState.errorMessage = error }
        refreshDevices()
    }

    /// Removes an added MasterChain device. Mixes keep its source (silent until a device with
    /// that UID is there again).
    func removeMasterChainDevice(_ uid: String) {
        MasterChainDevices.removeAdded(uid)
        refreshDevices()
        if audioState.isRunning, InputMixStorage.captures(engineMixes).contains("device:\(uid)") {
            scheduleRestart(reason: "MasterChain device removed")
        }
    }

    /// Renames a MasterChain device (empty: its default name); the mixes' sources follow.
    func renameMasterChainDevice(_ uid: String, to name: String) {
        let result = MasterChainDevices.rename(uid, to: name)
        if let error = result.error { audioState.errorMessage = error }
        let newName = MasterChainDevices.existing().first { $0.uid == uid }?.name ?? name
        func renamed(_ mix: InputMix) -> InputMix {
            var mix = mix
            for index in mix.sources.indices {
                if case .device(let deviceUID, _) = mix.sources[index].kind, deviceUID == uid {
                    mix.sources[index].kind = .device(uid: uid, name: newName)
                }
            }
            return mix
        }
        inputMixes = inputMixes.map(renamed)
        refreshDevices()
        // Renamed in place: nothing else changes. Made anew (another device for Core Audio,
        // the same UID): its taps take it again live – audio is set up anew only if Core Audio
        // doesn't take that.
        if result.madeAnew, audioState.isRunning, !router.retapDevice(uid) {
            scheduleRestart(reason: "MasterChain device renamed")
        }
    }

    /// Diagnosis: a capture's level after its chain (left, right; linear).
    func captureLevel(_ key: String) -> (Float, Float) {
        guard let source = mixSources.first(where: { $0.kind.key == key }) else { return (0, 0) }
        let probe = MixSource(kind: source.kind, chain: source.chainKey == source.kind.key ? nil : source.chainKey)
        let levels = sourceMeters(probe, in: Self.diagnosisMix)
        return (levels.left, levels.right)
    }

    /// Diagnosis of the captures (see `StereoRouter.captureDiagnosis`).
    func captureDiagnosis() -> (inputChannels: Int, mainTapChannels: Int, captureChannels: Int, captures: [StereoRouter.CaptureInfo],
                                layoutVerified: Bool?) {
        router.captureDiagnosis()
    }

    /// A fader's height in a panel of this height at this share (at least 120 points).
    static func mixerFaderHeight(panel: CGFloat, share: Double) -> CGFloat {
        let share = min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
        // Low panels (the overview's mixer) get short faders rather than strips cut at the bottom.
        return max(40, panel * CGFloat(share) - faderControlsHeight)
    }

    /// The share that gives a fader this height in a panel of this height.
    static func mixerFaderShare(height: CGFloat, panel: CGFloat) -> Double {
        guard panel > 0 else { return defaultMixerFaderShare }
        let share = Double((height + faderControlsHeight) / panel)
        return min(max(share, mixerFaderShareRange.lowerBound), mixerFaderShareRange.upperBound)
    }

    /// A strip's width: the one it was given, or `default`.
    func mixerStripWidth(_ key: String, default width: CGFloat) -> CGFloat {
        mixerState.mixerStripWidths[key].map { CGFloat($0) } ?? width
    }

    /// A strip's width (nil: its usual one).
    func setMixerStripWidth(_ width: Double?, for key: String) {
        mixerState.mixerStripWidths[key] = width
    }

    func resetMixerStripWidths() {
        mixerState.mixerStripWidths = [:]
    }

    /// An effect whose latency changed since: its dry signal follows at once – after a chain
    /// rebuild when it had none before (the delay line is made then).
    func followLatencies() {
        guard audioState.isRunning else { return }
        // Only effects that are blended with their dry signal: at 100 % wet the latency
        // doesn't matter (and a change of dry/wet sets the chains up anew anyway).
        let blended = Set((pairEffects + sourceChains.map(\.effects)).flatMap { $0 }.filter { $0.wet < 1 && !$0.bypassed }.map(\.id))
        guard !blended.isEmpty else { return }
        let rate = router.sampleRate
        var rebuild = false
        for (id, node) in effectState.effectNodes where blended.contains(id) {
            let latency = node.latencyFrames(sampleRate: rate)
            let before = audioState.appliedLatencies[id] ?? 0
            guard latency != before else { continue }
            node.setLatency(latency)
            audioState.appliedLatencies[id] = latency
            if before == 0, latency > 0 { rebuild = true }
        }
        if rebuild { pushEffects() }
    }

    /// Every plugin view in the mixer shown again.
    func resetMixerViews() {
        mixerState.mixerHiddenViews = []
    }

    /// Whether an effect's small view is shown in a mixer strip (it is unless hidden there).
    func showsMixerView(_ slotID: UUID, in strip: UUID) -> Bool {
        !mixerState.mixerHiddenViews.contains("\(strip.uuidString)/\(slotID.uuidString)")
    }

    func setShowsMixerView(_ shown: Bool, _ slotID: UUID, in strip: UUID) {
        let key = "\(strip.uuidString)/\(slotID.uuidString)"
        if shown { mixerState.mixerHiddenViews.remove(key) } else { mixerState.mixerHiddenViews.insert(key) }
    }

    /// Whether an effect has a small view for the mixer: the EQ's curve, a JSFX plugin's
    /// graphics, an Audio Unit's interface (not with "Reduce graphics load").
    func hasMixerView(_ slot: EffectSlot) -> Bool {
        switch slot.kind {
        case .eq(let profileID): return eqProfile(profileID) != nil
        case .jsfx:
            #if JSFX_GRAPHICS
            return jsfxInfo(slot.id)?.hasGraphics == true
            #else
            return false
            #endif
        case .audioUnit:
            #if AUDIO_UNITS
            return audioUnit(slot.id) != nil && !viewState.reduceGraphics
            #else
            return false
            #endif
        case .clap:
            return clapHasWindow(slot.id) && !viewState.reduceGraphics
        }
    }

    /// Columns of plugins with their graphics on top, the mixer below.
    func showOverview() {
        overviewWindow.show(model: self)
    }

    /// The overview as an overlay over everything (like Spotlight), or hidden again.
    func toggleOverviewOverlay() {
        overviewWindow.toggleOverlay(model: self)
    }

    func updateOverviewHotKey() {
        overviewHotKey?.unregister()
        overviewHotKey = nil
        guard overviewHotKeyEnabled else { return }
        overviewHotKey = GlobalHotKey(keyCode: overviewShortcut.keyCode, modifiers: overviewShortcut.carbonModifiers) { [weak self] in
            self?.toggleOverviewOverlay()
        }
    }

    func showRules() {
        showMixer(.rules)
    }

    /// The mixer window, showing `tab` (else what it showed last).
    /// The mixer window, showing `tab` (each view's button opens its own).
    func showMixer(_ tab: MixerTab = .mixer) {
        mixerState.mixerTab = tab
        mixerState.mixerFitRequest += 1
        mixerWindow.show(model: self)
    }

    /// All settings in one window, by category.
    func showSettings() {
        settingsWindow.show(model: self)
    }

    /// The routing as a matrix (as in REAPER): sources down, output channels across.
    func showRoutingMatrix() {
        showMixer(.matrix)
    }

    /// The audio flow as a graph: sources → mixes → outputs, to reroute by dragging.
    func showGraph() {
        showMixer(.graph)
    }

    /// Current input and output peak levels (linear) of a running effect.
    func meterLevels(_ slotID: UUID) -> (input: Float, output: Float)? {
        guard let node = effectState.effectNodes[slotID] else { return nil }
        return (node.inputPeak, node.outputPeak)
    }
}

// MARK: Gain stages (a strip's tooltip)

extension RouterModel {
    /// What a chain's gain staging adds (each effect's input and output gain, the automatic gain
    /// while on; not what the plugins themselves do), in dB; 0 while it is bypassed.
    func chainGainDB(_ index: Int) -> Double {
        guard !isChainBypassed(index) else { return 0 }
        var db = 0.0
        for slot in chain(for: index) where !slot.bypassed { db += slot.inputGain + slot.outputGain }
        if isAutoGainOn(index) { db += autoGainDB(index) }
        return db
    }

    /// A source's gain stages in a mix, and their sum: "In +0.0 · FX −1.5 · Fader −6.0 · Mix
    /// −3.0 = −10.5 dB".
    func gainStages(of source: MixSource, in mix: InputMix) -> String {
        var stages: [(String, Double)] = [(String(localized: "In"), sourceInputGain(source.chainKey))]
        if let chain = sourceChain(of: source) { stages.append((String(localized: "FX"), chainGainDB(chain))) }
        stages.append((String(localized: "Fader"), source.muted || source.gainDB <= MixSource.gainRange.lowerBound ? -.infinity : source.gainDB))
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    /// A mix's gain stages: its chain's gain staging and its fader.
    func gainStages(of mix: InputMix) -> String {
        var stages: [(String, Double)] = []
        if let chain = mixChain(of: mix.id) { stages.append((String(localized: "FX"), chainGainDB(chain))) }
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    static func gainStagesText(_ stages: [(String, Double)]) -> String {
        func db(_ value: Double) -> String { value.isFinite ? String(format: "%+.1f", value) : "−∞" }
        let total = stages.reduce(0.0) { $0 + $1.1 }
        let parts = stages.map { "\($0.0) \(db($0.1))" }.joined(separator: " · ")
        return String(localized: "Gain stages: \(parts) = \(db(total)) dB")
    }
}

