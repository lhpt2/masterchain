import AppKit
@preconcurrency import AudioToolbox
import AVFoundation
import Carbon.HIToolbox
import CoreAudio
import CryptoKit
import Foundation
import MasterChainCore
import MasterChainFoundation
import Observation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Where the mixes play, their order, new applications and the defaults for new items.
extension RouterModel {
    // MARK: Routing of the mixes (menu bar and mixer show the same)

    /// The input mixes (indices) that play on a pair.
    package func mixes(onPair pair: Int) -> [Int] {
        inputMixes.indices(onPair: pair)
    }

    /// A mix on every output pair there is (its points as they are where it plays already),
    /// or – on all of them already – on none.
    package func setMixOnAllOutputs(_ id: UUID) {
        let count = pairCount
        updateMix(id) { $0.toggleOnAllPairs(count) }
    }

    /// A mix on a pair, or off it (with its points there) – the outputs menus' toggle.
    package func toggleMix(_ id: UUID, onPair pair: Int) {
        guard let mix = inputMixes.first(where: { $0.id == id }) else { return }
        setMixLinked(id, onPair: pair, !mix.outputPairs.contains(pair))
    }

    /// Lets an input mix play on a pair (through the pair's chain, with what it plays) or not.
    package func setMix(_ index: Int, onPair pair: Int, _ on: Bool) {
        guard index < inputMixes.count else { return }
        setMixLinked(inputMixes[index].id, onPair: pair, on)
    }

    /// A mix on a pair or off it – a multichannel mix with its channels from 3 on on the output
    /// channels after the pair's (unless the matrix sets single points), as into a nested mix.
    private func setMixLinked(_ id: UUID, onPair pair: Int, _ on: Bool) {
        let linked = !Stored.bool(Keys.routingMatrixSinglePoints, false)
        let count = channelCount
        updateMix(id) { mix in
            if !on, linked {
                mix.unlinkChannels(fromPair: pair)
            }
            mix.setPlaying(onPair: pair, on)
            if on, linked {
                mix.linkChannels(onPair: pair, outputCount: count)
            }
        }
    }

    /// An input mix's points on a pair (see `InputMix.RouteBit`; 0: off the pair).
    package func setMixRoutes(_ index: Int, onPair pair: Int, _ bits: Int) {
        guard index < inputMixes.count else { return }
        updateMix(inputMixes[index].id) { $0.setRoutes(bits, onPair: pair) }
    }

    /// The captures' channels as their taps have them: their sources take them (a source of
    /// more than two gets a strip per channel, its mixes as many channels).
    package func captureChannelsKnown(_ channels: [String: Int]) {
        var mixes = inputMixes
        for m in mixes.indices {
            for s in mixes[m].sources.indices {
                if let count = channels[mixes[m].sources[s].kind.key] {
                    mixes[m].sources[s].channels = count
                }
            }
        }
        if mixes != inputMixes {
            inputMixes = mixes
        }
    }

    /// Multichannel sources: as many strips as channels play (once a second). More once heard
    /// two seconds running (a click on one channel doesn't widen it); fewer after some seconds
    /// of sound on fewer, stereo again after some of silence (Settings → Mixer; pauses shorter
    /// keep them: a 5.1 film paused stays 5.1).
    /// Seconds of sound on fewer channels before a multichannel source's strips are fewer (0:
    /// never on their own).
    package static var multichannelNarrowAfter: Double {
        Stored.defaults.object(forKey: Keys.multichannelNarrowAfter) as? Double ?? 5
    }

    /// Seconds of silence before a multichannel source is stereo again (0: never).
    package static var multichannelSilentAfter: Double {
        Stored.defaults.object(forKey: Keys.multichannelSilentAfter) as? Double ?? 60
    }

    /// The upmixes' center and LFE levels and L/R full range (Settings → Mixer) to the engine.
    package func pushUpmixLevels() {
        let d = Stored.defaults
        router.upmixLevels = (d.object(forKey: Keys.upmixCenterDB) as? Double ?? 0,
                              d.object(forKey: Keys.upmixLFEDB) as? Double ?? 6,
                              d.bool(forKey: Keys.upmixFullRange))
    }

    package func followPlayedChannels() {
        router.followTapWidths()
        var mixes = inputMixes
        let now = Date()
        let narrowAfter = Self.multichannelNarrowAfter, silentAfter = Self.multichannelSilentAfter
        // Each capture read once (reading resets it), for all its strips in all mixes.
        var played: [String: Int] = [:]
        for m in mixes.indices {
            for s in mixes[m].sources.indices where mixes[m].sources[s].channels > 2 {
                let key = mixes[m].sources[s].kind.key
                if played[key] == nil {
                    let heard = 32 - router.takeCaptureChannels(key).leadingZeroBitCount
                    if heard > 0 { deviceLastHeard["sound:" + key] = now }
                    // Wider than it plays: only what was heard the second before as well.
                    let before = widthHeard[key] ?? 0
                    widthHeard[key] = heard
                    let count = heard > mixes[m].sources[s].playedChannels ? min(heard, max(before, mixes[m].sources[s].playedChannels)) : heard
                    played[key] = count
                    if count >= mixes[m].sources[s].playedChannels {
                        deviceLastHeard["wide:" + key] = now
                    }
                }
                let played = played[key] ?? 0
                let source = mixes[m].sources[s]
                // Silent a minute (often hidden as idle): back to stereo, so its mix isn't
                // wide for a source no one sees.
                if played == 0, source.playedChannels > 2, silentAfter > 0,
                   now.timeIntervalSince(deviceLastHeard["sound:" + key] ?? .distantPast) > silentAfter
                {
                    mixes[m].sources[s].playedChannels = 0
                    continue
                }
                if played > source.playedChannels {
                    mixes[m].sources[s].playedChannels = played
                } else if played > 0, played < source.playedChannels, narrowAfter > 0,
                          now.timeIntervalSince(deviceLastHeard["wide:" + key] ?? .distantPast) > narrowAfter
                {
                    mixes[m].sources[s].playedChannels = played
                }
            }
        }
        if mixes != inputMixes {
            inputMixes = mixes
        }
    }

    /// A stereo strip that became a multichannel one: its chain (now channel 1's) on channel 2
    /// as well – a copy, if channel 2 has none yet. (Back to stereo, channel 1's chain plays:
    /// it is the source's own.)
    package func inheritStereoChains(from old: [InputMix]) {
        func strips(_ source: MixSource, in mix: InputMix) -> Int {
            mix.playsStereo || source.intoStereo ? 1 : source.strips
        }
        let before = Dictionary(old.flatMap { mix in mix.sources.map { ($0.id, strips($0, in: mix)) } }, uniquingKeysWith: { a, _ in a })
        var chains = sourceChains
        for mix in inputMixes {
            for source in mix.sources where strips(source, in: mix) > 1 && before[source.id] == 1 {
                let second = source.stripKey(1)
                let stereo = sourceChainEntry(source.chainKey)
                guard !stereo.effects.isEmpty, sourceChainEntry(second).effects.isEmpty else { continue }
                let copy = ChainPreset(name: second, chain: stereo.effects, profiles: eqProfiles, window: { _ in nil }).instantiate()
                if !copy.newProfiles.isEmpty {
                    eqProfiles += copy.newProfiles
                }
                chains.removeAll { $0.key == second }
                chains.append(SourceChain(key: second, effects: copy.slots, bypassed: stereo.bypassed, autoGain: stereo.autoGain))
            }
        }
        if chains != sourceChains {
            sourceChains = chains
        }
    }

    /// Whether a mix's chains work on each of its channels alone (else on each pair).
    package func setChainsPerChannel(_ id: UUID, _ on: Bool) {
        updateMix(id) { $0.chainsPerChannel = on }
    }

    /// A mix's name (as in the routing).
    package func mixName(_ index: Int) -> String {
        guard index < inputMixes.count else { return String(localized: "Mix \(index + 1)") }
        return displayName(ofMix: inputMixes[index].id)
    }

    /// The mixes in the mixer's order.
    package var mixerOrder: [UUID] {
        inputMixes.map(\.id)
    }

    /// A mix's name: its own, or "Mix n" by its place in the mixer.
    package func displayName(ofMix id: UUID) -> String {
        if let name = inputMixes.first(where: { $0.id == id })?.ownName {
            return name
        }
        return String(localized: "Mix \((mixerOrder.firstIndex(of: id) ?? 0) + 1)")
    }

    /// The mixes in a new order.
    package func setMixerOrder(_ ids: [UUID]) {
        let mixes = inputMixes.ordered(ids)
        if mixes.map(\.id) != inputMixes.map(\.id) {
            inputMixes = mixes
        }
    }

    /// The mix new applications go to (the stereo mix when the one chosen is gone).
    /// The mix docked on the mixer's left, if it is there.
    package var dockedMix: UUID? {
        mixerState.dockedMixID.flatMap { id in inputMixes.contains { $0.id == id } ? id : nil }
    }

    /// The mixes applications that start playing (without a rule) arrive in, in the mixer's
    /// order – one at least (the stored choice, else the first mix).
    package var newAppMixes: [UUID] {
        #if MINIMAL
            // None: everything plays in the one sum.
            return []
        #else
            return inputMixes.newAppMixes(chosen: mixerState.newAppMixIDs)
        #endif
    }

    /// A saved chain (its file name) applications without a rule get in their mixes (Rules →
    /// All other applications); nil: none.
    package var newAppChain: String? {
        get { defaults.string(forKey: Keys.newAppChain).flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue ?? "", forKey: Keys.newAppChain) }
    }

    package func isNewAppMix(_ id: UUID) -> Bool {
        newAppMixes.contains(id)
    }

    /// What "Everything else" is (its tooltips).
    package static var everythingElseHelp: String {
        String(localized: "Everything else: what plays in no mix of its own – system sounds and alerts, background processes, applications without a strip in any mix (not the ones a rule leaves out of MasterChain). It plays in every mix it is routed to (input matrix), as it is.")
    }

    /// New applications into a mix too, or not any more (not out of the last one).
    package func setNewAppMix(_ id: UUID, _ on: Bool) {
        guard let ids = inputMixes.newAppMixes(newAppMixes, setting: id, on) else { return }
        mixerState.newAppMixIDs = ids
    }

    /// The mixes that play everything else (what plays in no mix of its own, as it is: no strip,
    /// unity gain) – one at least; "Everything else" can be routed into several (input matrix, a
    /// mix's menu). Where new applications arrive is chosen apart (`newAppMixes`).
    package var everythingElseMixes: [UUID] {
        inputMixes.everythingElseMixes
    }

    package func playsEverythingElse(_ id: UUID) -> Bool {
        inputMixes.first { $0.id == id }?.playsEverythingElse ?? false
    }

    /// Everything else into a mix, or out of it (not out of the last one).
    package func setPlaysEverythingElse(_ id: UUID, _ on: Bool) {
        if on {
            guard !playsEverythingElse(id) else { return }
            updateMix(id) { $0.sources.insert(MixSource(kind: .others), at: 0) }
        } else {
            guard inputMixes.canStopEverythingElse(id) else { return }
            updateMix(id) { $0.sources.removeAll { $0.kind == .others } }
        }
        ensureEverythingElse()
    }

    /// There is always a mix, and everything else plays in one at least.
    package func ensureEverythingElse() {
        guard mixerState.mixesLoaded, !mixerState.ensuringEverythingElse else { return }
        mixerState.ensuringEverythingElse = true
        defer { mixerState.ensuringEverythingElse = false }
        // The first one plays on all outputs.
        if inputMixes.isEmpty {
            inputMixes = [InputMix(name: "", outputPairs: Array(0 ..< pairCount))]
        }
        if let first = inputMixes.everythingElseMissing {
            updateMix(first) { $0.sources.insert(MixSource(kind: .others), at: 0) }
        }
    }

    package func launchKey(_ bundleID: String) -> String {
        let pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.processIdentifier ?? 0
        return "default:\(bundleID)#\(pid)"
    }

    /// What new mixes and new outputs get (Rules/Defaults).
    package var newItemDefaults: NewItemDefaults {
        get { NewItemDefaults(table: defaults.dictionary(forKey: Keys.outputDefaultChains) as? [String: String] ?? [:]) }
        set { defaults.set(newValue.table, forKey: Keys.outputDefaultChains) }
    }

    /// Outputs that are there for the first time get the default chains for new outputs (once;
    /// at the first launch with this, the outputs there are count as seen).
    package func applyNewOutputDefaultChains() {
        let count = pairCount
        guard count > 0 else { return }
        guard let seen = defaults.object(forKey: Keys.outputPairsSeen) as? Int else {
            defaults.set(count, forKey: Keys.outputPairsSeen)
            return
        }
        guard count > seen else { return }
        let new = newItemDefaults
        let hidden = Set((defaults.string(forKey: Keys.menuHiddenEffectPairs) ?? "").split(separator: ",").map(String.init))
        for pair in seen ..< count {
            if let menuView = new.menuView {
                viewState.menuEffectsModes[String(pair)] = menuView.rawValue
                viewState.menuEffectsModes[String(postChain(pair))] = menuView.rawValue
            }
            if let limit = new.limitDB {
                updateVolume(for: pair) { $0.limitDB = limit }
            }
            for (name, index) in [(new.outputChain, pair), (new.outputPostChain, postChain(pair))] {
                guard let name, let url = chainFile(named: name), chain(for: index).isEmpty else { continue }
                loadChain(url, into: index, append: false)
            }
        }
        // Shown in the menu: its chain (pre), its post-fader chain, both or neither.
        defaults.set(new.menuHidden(hidden, newPairs: seen ..< count).sorted().joined(separator: ","), forKey: Keys.menuHiddenEffectPairs)
        defaults.set(count, forKey: Keys.outputPairsSeen)
    }

    /// Applications that started playing (in no mix, without a rule) go to every mix chosen for
    /// them – once per launch (taken out there, they play where everything else plays).
    package func routeNewApps() {
        let targets = newAppMixes
        guard !targets.isEmpty else { return }
        let apps = NewAppRouting.toRoute(appsInNoMix(), ruled: Set(appRules.filter(\.enabled).map(\.bundleID)),
                                         routed: appliedRuleLaunches, launchKey: launchKey)
        for app in apps {
            appliedRuleLaunches.insert(app.launch)
            let kind = MixSource.Kind.app(bundleID: app.bundleID, name: app.name)
            for target in targets {
                addSource(kind, to: target)
                // The chain chosen for all other applications (Rules), if its chain is empty.
                if let chain = newAppChain,
                   let added = inputMixes.first(where: { $0.id == target })?.sources.first(where: { $0.kind.key == kind.key }),
                   let index = sourceChain(of: added), self.chain(for: index).isEmpty,
                   let url = chainFile(named: chain)
                {
                    loadChain(url, into: index, append: false)
                }
            }
        }
    }
}
