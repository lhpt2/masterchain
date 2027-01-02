import Foundation

/// Where the mixes play and what goes into them: the rules, without storing or playing.
extension InputMix {
    /// On every one of `pairCount` output pairs (its points as they are where it plays already),
    /// or – on all of them already – on none.
    public mutating func toggleOnAllPairs(_ pairCount: Int) {
        let pairs = Array(0 ..< pairCount)
        if Set(pairs).isSubset(of: outputPairs) {
            outputs = []
        } else {
            outputPairs = Array(Set(outputPairs).union(pairs)).sorted()
        }
    }

    /// Its channels from 3 on onto the output channels after the pair's (a 7.1 mix on 1/2: on
    /// 1–8), as far as there are outputs (`outputCount` channels).
    public mutating func linkChannels(onPair pair: Int, outputCount: Int) {
        for channel in 2 ..< max(2, channels) where 2 * pair + channel < outputCount {
            setOutput(2 * pair + channel, ofChannel: channel, true)
        }
    }

    /// The channels from 3 on taken off the output channels they were linked to (see above).
    public mutating func unlinkChannels(fromPair pair: Int) {
        for channel in 2 ..< max(2, outputs.count) {
            setOutput(2 * pair + channel, ofChannel: channel, false)
        }
    }

    /// On a pair, or off it (with its points there).
    public mutating func toggle(onPair pair: Int) {
        setPlaying(onPair: pair, !outputPairs.contains(pair))
    }

    /// Whether it plays everything else (what plays in no mix of its own).
    public var playsEverythingElse: Bool {
        sources.contains { $0.kind == .others }
    }

    /// Its own name, trimmed; nil if it has none (it shows as "Mix n" then).
    public var ownName: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

extension [InputMix] {
    /// The mixes (indices) that play on a pair.
    public func indices(onPair pair: Int) -> [Int] {
        indices.filter { self[$0].outputPairs.contains(pair) }
    }

    /// The mixes that play everything else.
    public var everythingElseMixes: [UUID] {
        filter(\.playsEverythingElse).map(\.id)
    }

    /// Whether everything else may go out of a mix: it plays it, and another one does too.
    public func canStopEverythingElse(_ id: UUID) -> Bool {
        first { $0.id == id }?.playsEverythingElse == true && everythingElseMixes.count > 1
    }

    /// The mix everything else has to go into so that one plays it (the first), nil: one does.
    public var everythingElseMissing: UUID? {
        everythingElseMixes.isEmpty ? first?.id : nil
    }

    /// The mixes applications that start playing (without a rule) arrive in, in the mixes'
    /// order: those of `chosen` that are there – else the first mix.
    public func newAppMixes(chosen: [UUID]) -> [UUID] {
        let chosen = Set(chosen)
        let valid = map(\.id).filter { chosen.contains($0) }
        return valid.isEmpty ? first.map { [$0.id] } ?? [] : valid
    }

    /// `current` with a mix in or out, in the mixes' order; nil when it would leave none.
    public func newAppMixes(_ current: [UUID], setting id: UUID, _ on: Bool) -> [UUID]? {
        var ids = Set(current)
        if on {
            ids.insert(id)
        } else {
            guard ids.count > 1 else { return nil }
            ids.remove(id)
        }
        return map(\.id).filter { ids.contains($0) }
    }
}

/// Applications that started playing in no mix and get routed to the new-app mixes.
public enum NewAppRouting {
    /// An application to route: its bundle ID, its name, and its launch's key (each launch once).
    public struct App: Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public var launch: String
    }

    /// Of the applications in no mix, those without a rule (`ruled`: bundle IDs) whose launch
    /// (`launchKey`) wasn't routed yet (`routed`), in order.
    public static func toRoute(_ sources: [MixSource], ruled: Set<String>, routed: Set<String>,
                               launchKey: (String) -> String) -> [App]
    {
        var seen = routed
        var apps: [App] = []
        for source in sources {
            guard case let .app(bundleID, name) = source.kind, !ruled.contains(bundleID) else { continue }
            let launch = launchKey(bundleID)
            guard seen.insert(launch).inserted else { continue }
            apps.append(App(bundleID: bundleID, name: name, launch: launch))
        }
        return apps
    }
}

extension NewItemDefaults {
    /// The menu's hidden chains (tokens: "<pair>" its chain, "p<pair>" its post-fader one) with
    /// what the defaults show for new output pairs.
    public func menuHidden(_ hidden: Set<String>, newPairs: Range<Int>) -> Set<String> {
        var hidden = hidden
        for pair in newPairs {
            for (token, shown) in [(String(pair), menuShows.shows(post: false)), ("p\(pair)", menuShows.shows(post: true))] {
                if shown { hidden.remove(token) } else { hidden.insert(token) }
            }
        }
        return hidden
    }
}
