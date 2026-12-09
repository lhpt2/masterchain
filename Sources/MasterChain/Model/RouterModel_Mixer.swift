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
    /// The chain index ("pair") of mix source `index` (in `mixSources`).
    func sourceChain(_ index: Int) -> Int {
        Self.sourceChainBase + index
    }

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
    static func mixChainKey(_ mixID: UUID) -> String {
        "mix:" + mixID.uuidString
    }

    /// The chain index of a mix.
    func mixChain(of mixID: UUID) -> Int? {
        inputMixes.firstIndex { $0.id == mixID }.map { Self.mixChainBase + $0 }
    }

    /// The mix whose chain this is, if it is one.
    func mix(ofChain index: Int) -> InputMix? {
        let m = index - Self.mixChainBase
        return m >= 0 && m < inputMixes.count && m < EffectEngine.maxMixes ? inputMixes[m] : nil
    }

    /// The chain indices of all mixes.
    var mixChainIndices: [Int] {
        (0 ..< min(inputMixes.count, EffectEngine.maxMixes)).map { Self.mixChainBase + $0 }
    }

    // MARK: Post-fader chains

    static let postChainBase = EffectEngine.postChainBase

    /// The chain index of an output pair's post-fader chain (after its volume).
    func postChain(_ pair: Int) -> Int {
        Self.postChainBase + pair
    }

    /// The output pair whose post-fader chain this is, if it is one.
    func pair(ofPostChain index: Int) -> Int? {
        let pair = index - Self.postChainBase
        return pair >= 0 && pair < min(pairCount, EffectEngine.maxPostPairs) ? pair : nil
    }

    /// The output pair whose chain this is: its own (pre-fader) or its post-fader chain.
    func outputPair(ofChain index: Int) -> Int? {
        index < pairCount ? index : pair(ofPostChain: index)
    }

    /// The post-fader chains of all output pairs.
    var postChainIndices: [Int] {
        (0 ..< min(pairCount, EffectEngine.maxPostPairs)).map { postChain($0) }
    }

    // MARK: Mixes' post-fader chains

    static let mixPostChainBase = EffectEngine.mixPostChainBase

    /// The key of a mix's post-fader chain among `sourceChains`.
    static func mixPostChainKey(_ mixID: UUID) -> String {
        "mixpost:" + mixID.uuidString
    }

    /// The chain index of a mix's post-fader chain (after its gain and balance).
    func mixPostChain(of mixID: UUID) -> Int? {
        mixChain(of: mixID).map { $0 - Self.mixChainBase + Self.mixPostChainBase }
    }

    /// The mix whose post-fader chain this is, if it is one.
    func mix(ofPostChain index: Int) -> InputMix? {
        let m = index - Self.mixPostChainBase
        return m >= 0 && m < inputMixes.count && m < EffectEngine.maxMixes ? inputMixes[m] : nil
    }

    /// The post-fader chains of all mixes.
    var mixPostChainIndices: [Int] {
        mixChainIndices.map { $0 - Self.mixChainBase + Self.mixPostChainBase }
    }

    /// The chain after the fader of an output's or a mix's chain (before it), if it has one.
    func postFaderChain(of chain: Int) -> Int? {
        if chain < pairCount {
            return postChain(chain)
        }
        return mix(ofChain: chain).flatMap { mixPostChain(of: $0.id) }
    }

    /// The chain before the fader of an output's or a mix's post-fader chain.
    func preFaderChain(of chain: Int) -> Int? {
        if let pair = pair(ofPostChain: chain) {
            return pair
        }
        return mix(ofPostChain: chain).flatMap { mixChain(of: $0.id) }
    }

    /// Every chain there is: the pairs', the mix sources', the mixes', the post-fader ones.
    var allChainIndices: [Int] {
        Array(0 ..< pairCount) + mixSources.indices.map { sourceChain($0) } + mixChainIndices + postChainIndices
            + mixPostChainIndices
    }

    /// The key a chain is kept under in `sourceChains`: a mix source's, a mix's, or a pair's
    /// post-fader chain ("post:<pair>").
    func chainKey(ofChain index: Int) -> String? {
        if let output = self.pair(ofPostChain: index) {
            return "post:\(output)"
        }
        if let mix = mix(ofPostChain: index) {
            return Self.mixPostChainKey(mix.id)
        }
        if let source = sourceIndex(ofChain: index) {
            return mixSources[source].chainKey
        }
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
        chainPairs + mixSources.indices.map { sourceChain($0) } + mixChainIndices + chainPairs.map { postChain($0) }
            + mixPostChainIndices
    }

    /// A mix source's name: the application's, or the input's.
    func sourceName(_ kind: MixSource.Kind) -> String {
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
    var mixerOrder: [UUID] {
        inputMixes.map(\.id)
    }

    /// A mix's name: its own, or "Mix n" by its place in the mixer.
    func displayName(ofMix id: UUID) -> String {
        let mix = inputMixes.first { $0.id == id }
        let name = mix?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty {
            return name
        }
        return String(localized: "Mix \((mixerOrder.firstIndex(of: id) ?? 0) + 1)")
    }

    /// The mixes in a new order.
    func setMixerOrder(_ ids: [UUID]) {
        let mixes = inputMixes.ordered(ids)
        if mixes.map(\.id) != inputMixes.map(\.id) {
            inputMixes = mixes
        }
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

    /// A saved chain (its file name) applications without a rule get in their mixes (Rules →
    /// All other applications); nil: none.
    var newAppChain: String? {
        get { defaults.string(forKey: Keys.newAppChain).flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: Keys.newAppChain) }
    }

    func isNewAppMix(_ id: UUID) -> Bool {
        newAppMixes.contains(id)
    }

    /// What "Everything else" is (its tooltips).
    static var everythingElseHelp: String {
        String(localized: "Everything else: what plays in no mix of its own – system sounds and alerts, background processes, applications without a strip in any mix (not the ones a rule leaves out of MasterChain). It plays in every mix it is routed to (input matrix), as it is.")
    }

    /// New applications into a mix too, or not any more (not out of the last one).
    func setNewAppMix(_ id: UUID, _ on: Bool) {
        var ids = Set(newAppMixes)
        if on {
            ids.insert(id)
        } else {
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
        if inputMixes.isEmpty {
            inputMixes = [InputMix(name: "", outputPairs: Array(0 ..< pairCount))]
        }
        if everythingElseMixes.isEmpty, let first = inputMixes.first?.id {
            updateMix(first) { $0.sources.insert(MixSource(kind: .others), at: 0) }
        }
    }

    func launchKey(_ bundleID: String) -> String {
        let pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.processIdentifier ?? 0
        return "default:\(bundleID)#\(pid)"
    }

    /// The saved chains new mixes and new outputs get (Rules): "mix", "pre" (an output's
    /// chain), "post" (its post-fader chain) → a saved chain's file name; "limit" → a new
    /// output's brickwall limiter ceiling (dBFS); "menuView" → how the menu bar's effects show a
    /// new output (a `MenuEffectsMode`), "menuShow" → which of its chains they show ("pre",
    /// "post", "both", "none"; missing: both).
    var defaultChains: [String: String] {
        get { defaults.dictionary(forKey: Keys.outputDefaultChains) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Keys.outputDefaultChains) }
    }

    func setDefaultChain(_ chain: String?, for key: String) {
        var chains = defaultChains
        chains[key] = chain
        defaultChains = chains
    }

    /// Output pairs seen so far (outputs from this one on are new: they get the default chains).
    private static let outputPairsSeenKey = "outputPairsSeen"

    /// Outputs that are there for the first time get the default chains for new outputs (once;
    /// at the first launch with this, the outputs there are count as seen).
    func applyNewOutputDefaultChains() {
        let count = pairCount
        guard count > 0 else { return }
        guard let seen = defaults.object(forKey: Self.outputPairsSeenKey) as? Int else {
            defaults.set(count, forKey: Self.outputPairsSeenKey)
            return
        }
        guard count > seen else { return }
        let limit = defaultChains["limit"].flatMap(Double.init)
        let menuView = defaultChains["menuView"].flatMap(MenuEffectsMode.init(rawValue:))
        let menuShow = defaultChains["menuShow"] ?? "both"
        var hidden = Set((defaults.string(forKey: Keys.menuHiddenEffectPairs) ?? "").split(separator: ",").map(String.init))
        for pair in seen ..< count {
            if let menuView {
                viewState.menuEffectsModes[String(pair)] = menuView.rawValue
                viewState.menuEffectsModes[String(postChain(pair))] = menuView.rawValue
            }
            // Shown in the menu: its chain (pre), its post-fader chain, both or neither.
            for (token, shown) in [(String(pair), menuShow == "pre" || menuShow == "both"),
                                   ("p\(pair)", menuShow == "post" || menuShow == "both")]
            {
                if shown { hidden.remove(token) } else { hidden.insert(token) }
            }
            if let limit {
                updateVolume(for: pair) { $0.limitDB = limit }
            }
            for (key, index) in [("pre", pair), ("post", postChain(pair))] {
                guard let name = defaultChains[key], let url = chainFile(named: name), chain(for: index).isEmpty else { continue }
                loadChain(url, into: index, append: false)
            }
        }
        defaults.set(hidden.sorted().joined(separator: ","), forKey: Keys.menuHiddenEffectPairs)
        defaults.set(count, forKey: Self.outputPairsSeenKey)
    }

    /// Applications that started playing (in no mix, without a rule) go to every mix chosen for
    /// them – once per launch (taken out there, they play where everything else plays).
    func routeNewApps() {
        let targets = newAppMixes
        guard !targets.isEmpty else { return }
        let ruled = Set(appRules.filter(\.enabled).map(\.bundleID))
        for source in appsInNoMix() {
            guard case let .app(bundleID, name) = source.kind, !ruled.contains(bundleID) else { continue }
            let launch = launchKey(bundleID)
            guard !appliedRuleLaunches.contains(launch) else { continue }
            appliedRuleLaunches.insert(launch)
            for target in targets {
                addSource(.app(bundleID: bundleID, name: name), to: target)
                // The chain chosen for all other applications (Rules), if its chain is empty.
                if let chain = newAppChain,
                   let added = inputMixes.first(where: { $0.id == target })?.sources.first(where: { $0.kind.key == source.kind.key }),
                   let index = sourceChain(of: added), self.chain(for: index).isEmpty,
                   let url = chainFile(named: chain)
                {
                    loadChain(url, into: index, append: false)
                }
            }
        }
    }

    /// Every change of a mix goes through here (names without spaces at their ends).
    func updateMix(_ id: UUID, _ change: (inout InputMix) -> Void) {
        guard let index = inputMixes.firstIndex(where: { $0.id == id }) else { return }
        touchMix(id)
        var mix = inputMixes[index]
        change(&mix)
        mix.sources = Array(mix.sources.prefix(InputMix.maxSources))
        let volumeChanged = mix.volumeDB != inputMixes[index].volumeDB
        inputMixes[index] = mix
        // Linked faders follow (all at the same value).
        if volumeChanged {
            for other in linkedMixes(of: id) {
                if let i = inputMixes.firstIndex(where: { $0.id == other }), inputMixes[i].volumeDB != mix.volumeDB {
                    inputMixes[i].volumeDB = mix.volumeDB
                }
            }
        }
    }

    @discardableResult
    func addMix() -> UUID? {
        guard inputMixes.count < InputMix.maxMixes else { return nil }
        // No name of its own: "Mix n" by its place in the mixer.
        let mix = InputMix(name: "")
        inputMixes.append(mix)
        // The default chain for new mixes (Rules), once its chain is there.
        if let name = defaultChains["mix"], let url = chainFile(named: name) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let index = mixChain(of: mix.id), chain(for: index).isEmpty else { return }
                loadChain(url, into: index, append: false)
            }
        }
        return mix.id
    }

    func removeMix(_ id: UUID) {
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

    func addSource(_ kind: MixSource.Kind, to mix: UUID) {
        // A loopback device's input MasterChain also plays on: it would feed back into itself.
        refreshFeedbackInputs()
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
            if linked, let level {
                source.gainDB = level
            }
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
            if followed != inputMixes {
                inputMixes = followed
            }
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
        guard case let .device(uid, _) = kind else { return false }
        let now = Date()
        if now.timeIntervalSince(processesRead.time) > 1 {
            processesRead = (now, CA.audioProcessInfos().filter(\.playing))
        }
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
    func isIdleApp(_ kind: MixSource.Kind) -> Bool {
        guard case let .app(bundleID, _) = kind else { return false }
        let now = Date()
        if now.timeIntervalSince(processesRead.time) > 1 {
            processesRead = (now, CA.audioProcessInfos().filter(\.playing))
        }
        // Playing now (its helpers too); hidden only after 5 s of silence (no flicker in pauses).
        if processesRead.processes.contains(where: { $0.bundleID == bundleID || $0.bundleID.hasPrefix(bundleID + ".") }) {
            deviceLastHeard["app:" + bundleID] = now
            return false
        }
        return now.timeIntervalSince(deviceLastHeard["app:" + bundleID] ?? .distantPast) > 5
    }

    /// An ID derived from a text (the same every time).
    static func stableID(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Opens the effect chain of a mix's source in the effects window.
    func openSourceChain(_ source: MixSource, in _: UUID) {
        if let chain = sourceChain(of: source) {
            showEffectsEditor(pair: chain)
        }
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
        if mixes != inputMixes {
            changeMixes { inputMixes = mixes }
        }
    }

    /// A drop in the mixer: on a mix (`target`), or on the stereo mix (nil). Returns whether it
    /// did something.
    @discardableResult
    func dropInMixer(_ items: [String], on target: UUID?) -> Bool {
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
    func moveMix(_ id: UUID, by step: Int) {
        if let ids = inputMixes.order(moving: id, by: step) {
            setMixerOrder(ids)
        }
    }

    /// A mix put before another one (nil: at the end).
    func moveMix(_ id: UUID, before other: UUID?) {
        if let ids = inputMixes.order(moving: id, before: other) {
            setMixerOrder(ids)
        }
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
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let icon = app.icon {
            return icon
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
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
                                layoutVerified: Bool?)
    {
        router.captureDiagnosis()
    }

    /// An effect whose latency changed since: its dry signal follows at once – after a chain
    /// rebuild when it had none before (the delay line is made then).
    func followLatencies() {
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
        for slot in chain(for: index) where !slot.bypassed {
            db += slot.inputGain + slot.outputGain
        }
        if isAutoGainOn(index) {
            db += autoGainDB(index)
        }
        return db
    }

    /// A source's gain stages in a mix, and their sum: "In +0.0 · FX −1.5 · Fader −6.0 · Mix
    /// −3.0 = −10.5 dB".
    func gainStages(of source: MixSource, in mix: InputMix) -> String {
        var stages: [(String, Double)] = [(String(localized: "In"), sourceInputGain(source.chainKey))]
        if let chain = sourceChain(of: source) {
            stages.append((String(localized: "FX"), chainGainDB(chain)))
        }
        stages.append((String(localized: "Fader"), source.muted || source.gainDB <= MixSource.gainRange.lowerBound ? -.infinity : source.gainDB))
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    /// A mix's gain stages: its chain's gain staging and its fader.
    func gainStages(of mix: InputMix) -> String {
        var stages: [(String, Double)] = []
        if let chain = mixChain(of: mix.id) {
            stages.append((String(localized: "FX"), chainGainDB(chain)))
        }
        stages.append((String(localized: "Mix"), mix.muted ? -.infinity : mix.volumeDB))
        return Self.gainStagesText(stages)
    }

    static func gainStagesText(_ stages: [(String, Double)]) -> String {
        func db(_ value: Double) -> String {
            value.isFinite ? String(format: "%+.1f", value) : "−∞"
        }
        let total = stages.reduce(0.0) { $0 + $1.1 }
        let parts = stages.map { "\($0.0) \(db($0.1))" }.joined(separator: " · ")
        return String(localized: "Gain stages: \(parts) = \(db(total)) dB")
    }
}
