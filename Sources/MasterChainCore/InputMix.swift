import Foundation
import MasterChainRust

/// An input mix: running applications (captured on their own, taken out of the Mac's normal
/// output) and inputs of the interface, mixed with their own levels. Each source has an
/// effect chain (`SourceChain`): by default one shared by all mixes it is in – it runs once –
/// or one of its own in a mix (`MixSource.chain`). A mix plays on
/// output pairs of the interface directly, or as a source in the routing ("Mix 1 L/R"),
/// through a pair's chain like the Mac's stereo mix.
///
/// What is worked out of it (channels, lanes, gains, where it plays) comes from the Rust
/// foundation (`masterchain_core::mixer`) once per change and is kept in `facts`; changes that
/// follow rules go there too (`MixerCore.edited`). Here: the values, and reading them.
public struct InputMix: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var sources: [MixSource] {
        // A source's level changing (a fader drag) changes nothing worked out of the mix.
        didSet { if sources.map(\.shape) != oldValue.map(\.shape) { stale() } }
    }
    /// Volume after the chain, in dB.
    public var volumeDB: Double { didSet { staleGains() } }
    public var muted: Bool { didSet { staleGains() } }
    /// Soloed: while one mix is, only the soloed mixes play (the stereo mix plays on).
    public var solo: Bool
    /// Balance of the whole mix, -1 (left) … 1 (right).
    public var pan: Double
    /// Per channel of the mix (0: left, 1: right, …): the output channels it plays on, added to
    /// what they play, before their pairs' chains (like the Mac's mix).
    public var outputs: [[Int]] = [] { didSet { stale() } }
    /// The mixes it plays into (nested, like a bus): after its fader, before their chains.
    public var intoMixes: [UUID] = [] { didSet { stale() } }
    /// Where its sides go in those mixes (mix ID → bits; missing: as they are): see `RouteBit`.
    public var intoRoutes: [String: Int] = [:] { didSet { stale() } }
    /// Into those mixes beyond its first two channels' four points: per mix ID, per channel of
    /// it (as text), the channels there it plays on (missing: none; see `linkChannels`).
    public var intoChannels: [String: [String: [Int]]] = [:] { didSet { stale() } }
    /// Its chains work on each of its channels alone (else on each pair of them).
    public var chainsPerChannel = false { didSet { stale() } }
    /// A stereo output: its multichannel sources come in as two channels (each by its
    /// `stereoPair`), the mix stays at two.
    public var stereo = false { didSet { stale() } }

    /// What the Rust foundation worked out of it (after every change).
    public struct Facts: Codable, Equatable, Sendable {
        public var channels = 2
        public var lanes = 1
        public var playsStereo = true
        public var gain: Float = 1
        /// Per channel: its lane and side.
        public var places: [[Int]] = [[0, 0], [0, 1]]
        public var channelNames: [String] = ["L", "R"]
        public var outputPairs: [Int] = []
        /// Per output pair (as text): its points there.
        public var pairRoutes: [String: Int] = [:]
        /// Per mix it plays into (ID): its points there, and per channel the channels there.
        public var routesInto: [String: Int] = [:]
        public var targets: [String: [[Int]]] = [:]
    }

    /// What is worked out of it: see `Facts`. Asked of the Rust foundation when first read
    /// after a change (copies made along the way, e.g. for the engine, never ask).
    /// All of it but its and its sources' levels: what the engine runs of it otherwise. The same
    /// for two mixes that differ only in levels (a fader drag).
    public struct EngineShape: Equatable, Sendable {
        var id: UUID
        var sources: [MixSource.Shape]
        var outputs: [[Int]]
        var intoMixes: [UUID]
        var intoRoutes: [String: Int]
        var intoChannels: [String: [String: [Int]]]
        var chainsPerChannel: Bool
        var stereo: Bool
    }

    /// Its sources' shapes: what the engine's source list and captures depend on.
    var sourcesShape: [MixSource.Shape] {
        sources.map(\.shape)
    }

    public var engineShape: EngineShape {
        EngineShape(id: id, sources: sources.map(\.shape), outputs: outputs, intoMixes: intoMixes, intoRoutes: intoRoutes,
                    intoChannels: intoChannels, chainsPerChannel: chainsPerChannel, stereo: stereo)
    }

    /// The levels of mixes as the engine takes them on a fader drag (`mc_mixer_push_levels`).
    public static func levels(of mixes: [InputMix]) -> [Double] {
        mixes.flatMap { mix in
            [mix.volumeDB, mix.muted ? 1 : 0, mix.solo ? 1 : 0, mix.pan, Double(mix.sources.count)] + mix.sources.flatMap(\.levels)
        }
    }

    /// A level changing (a fader drag) leaves the rest as it is: only its gain is asked anew.
    public var facts: Facts {
        var facts = factsBox.value { MixerCore.facts(of: self) ?? Facts() }
        facts.gain = gainBox.value { MixerCore.facts(of: self)?.gain ?? 1 }
        return facts
    }

    private var factsBox = FactsBox<Facts>()
    private var gainBox = FactsBox<Float>()

    /// A value changed: its facts are asked anew when next read.
    private mutating func stale() {
        factsBox = FactsBox()
        gainBox = FactsBox()
    }

    /// Its level or mute changed: its gain is asked anew when next read.
    private mutating func staleGains() {
        gainBox = FactsBox()
    }

    /// A change by the Rust foundation's rules (`masterchain_core::mixer::edit`).
    private mutating func edit(_ operation: String, _ arguments: [String: Any]) {
        if let edited = MixerCore.edited(self, operation, arguments) {
            self = edited
        }
    }
    /// Built with multichannel support (`MULTICHANNEL`); without, every mix plays as stereo.
    #if MULTICHANNEL
        public static let multichannel = true
    #else
        public static let multichannel = false
    #endif
    /// Plays as stereo: chosen so, or no multichannel support built in.
    public var playsStereo: Bool {
        facts.playsStereo
    }

    /// Its channels: as many as its widest source has, or the highest one a strip plays on
    /// (at least two).
    public var channels: Int {
        facts.channels
    }

    /// The engine runs it as stereo lanes: one per pair of its channels, or per channel
    /// (`chainsPerChannel`), each through the same chains.
    public var lanes: Int {
        facts.lanes
    }

    /// A channel's name in a mix of so many: the speakers of 5.1 and 7.1 (as macOS orders
    /// them), L/R for stereo, numbers otherwise.
    public static func channelName(_ channel: Int, of channels: Int) -> String {
        MixerCore.tables.name(channel, of: channels)
    }

    /// The channels of another mix (of `count`) one of its channels plays on.
    public func targets(ofChannel channel: Int, intoMix target: UUID, of count: Int) -> [Int] {
        let list = facts.targets[target.uuidString] ?? []
        return channel < list.count ? list[channel].filter { $0 < count } : []
    }

    /// Into another mix (of `count` channels) with linked channels: its channels from 3 on onto
    /// the same ones there, as left and right go together.
    public mutating func linkChannels(intoMix target: UUID, of count: Int) {
        edit("linkChannels", ["target": target.uuidString, "count": count])
    }

    /// Lets one of its channels play on a channel of another mix (of `count`), or not.
    public mutating func setTarget(_ to: Int, ofChannel channel: Int, intoMix target: UUID, of count: Int, _ on: Bool) {
        edit("setTarget", ["to": to, "channel": channel, "target": target.uuidString, "count": count, "on": on])
    }

    /// Where one of its channels is in its lanes: the lane, and the lane's side (0: left, 1:
    /// right – a channel alone in its lane keeps its side, so a stereo source needs no crossing).
    public func place(ofChannel channel: Int) -> (lane: Int, side: Int) {
        channel < facts.places.count && facts.places[channel].count == 2 ? (facts.places[channel][0], facts.places[channel][1]) : (0, 0)
    }

    /// Its points into another mix (0: not into it).
    public func routes(intoMix target: UUID) -> Int {
        facts.routesInto[target.uuidString] ?? 0
    }

    /// Sets its points into another mix (0: not into it any more, unless channels beyond the
    /// first two play there).
    public mutating func setRoutes(intoMix target: UUID, _ bits: Int) {
        edit("setRoutesIntoMix", ["target": target.uuidString, "bits": bits])
    }

    /// The four points of a mix on a pair: its left or right side to the pair's left or right.
    public enum RouteBit {
        public static let leftToLeft = 1
        public static let leftToRight = 2
        public static let rightToLeft = 4
        public static let rightToRight = 8
        /// As it is: left to left, right to right.
        public static let straight = leftToLeft | rightToRight
        /// Swapped: its right on the pair's left and back.
        public static let swapped = leftToRight | rightToLeft
    }

    public static let volumeRange: ClosedRange<Double> = -60 ... 12
    /// The most sources per mix and mixes (as the engine runs them).
    public static let maxSources = 32
    public static let maxMixes = 16

    public init(id: UUID = UUID(), name: String, sources: [MixSource] = [], volumeDB: Double = 0, muted: Bool = false,
                solo: Bool = false, pan: Double = 0, outputPairs: [Int] = [])
    {
        self.id = id
        self.name = name
        self.sources = sources
        self.volumeDB = volumeDB
        self.muted = muted
        self.solo = solo
        self.pan = pan
        if !outputPairs.isEmpty {
            self.outputPairs = outputPairs
        }
    }

    /// The output pairs (0 = 1/2) it plays on; set: new ones as they are (left to left, right
    /// to right), ones left out off.
    public var outputPairs: [Int] {
        get { facts.outputPairs }
        set { edit("setOutputPairs", ["pairs": newValue]) }
    }

    /// The output channels one of its channels plays on.
    public func outputs(ofChannel channel: Int) -> [Int] {
        outputs.indices.contains(channel) ? outputs[channel] : []
    }

    /// Lets one of its channels play on an output channel or not.
    public mutating func setOutput(_ output: Int, ofChannel channel: Int, _ on: Bool) {
        edit("setOutput", ["output": output, "channel": channel, "on": on])
    }

    /// Whether one of its sources is soloed (the mix then plays only those).
    public var hasSoloedSource: Bool {
        sources.contains(where: \.solo)
    }

    /// Its gain among mixes where some are soloed (`soloAmongMixes`): silent unless it is one.
    public func gain(soloAmongMixes: Bool) -> Float {
        soloAmongMixes && !solo ? 0 : gain
    }

    /// Linear gain of the whole mix.
    public var gain: Float {
        facts.gain
    }

    /// Its left and right side's points on a pair (0: it doesn't play there).
    public func routes(onPair pair: Int) -> Int {
        facts.pairRoutes[String(pair)] ?? 0
    }

    /// Sets its left and right side's points on a pair (0: off the pair; its other channels
    /// keep theirs).
    public mutating func setRoutes(_ bits: Int, onPair pair: Int) {
        edit("setRoutesOnPair", ["bits": bits, "pair": pair])
    }

    /// Fields added later are optional when decoding.
    private enum CodingKeys: String, CodingKey {
        case id, name, sources, volumeDB, muted, solo, pan, outputs, intoMixes, intoRoutes, intoChannels, chainsPerChannel, stereo
        /// Read only: what the Rust foundation sends along (`Facts`).
        case facts
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(sources, forKey: .sources)
        try c.encode(volumeDB, forKey: .volumeDB)
        try c.encode(muted, forKey: .muted)
        try c.encode(solo, forKey: .solo)
        try c.encode(pan, forKey: .pan)
        try c.encode(outputs, forKey: .outputs)
        if chainsPerChannel {
            try c.encode(chainsPerChannel, forKey: .chainsPerChannel)
        }
        if stereo {
            try c.encode(stereo, forKey: .stereo)
        }
        if !intoMixes.isEmpty {
            try c.encode(intoMixes, forKey: .intoMixes)
        }
        if !intoRoutes.isEmpty {
            try c.encode(intoRoutes, forKey: .intoRoutes)
        }
        if !intoChannels.isEmpty {
            try c.encode(intoChannels, forKey: .intoChannels)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        sources = try c.decodeIfPresent([MixSource].self, forKey: .sources) ?? []
        volumeDB = try c.decodeIfPresent(Double.self, forKey: .volumeDB) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        solo = try c.decodeIfPresent(Bool.self, forKey: .solo) ?? false
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        intoMixes = try c.decodeIfPresent([UUID].self, forKey: .intoMixes) ?? []
        intoRoutes = try c.decodeIfPresent([String: Int].self, forKey: .intoRoutes) ?? [:]
        intoChannels = try c.decodeIfPresent([String: [String: [Int]]].self, forKey: .intoChannels) ?? [:]
        outputs = try c.decodeIfPresent([[Int]].self, forKey: .outputs) ?? []
        chainsPerChannel = try c.decodeIfPresent(Bool.self, forKey: .chainsPerChannel) ?? false
        stereo = try c.decodeIfPresent(Bool.self, forKey: .stereo) ?? false
        let facts = try c.decodeIfPresent(Facts.self, forKey: .facts)
        factsBox = FactsBox(facts)
        gainBox = FactsBox(facts?.gain)
    }
}

/// A source of an input mix.
public struct MixSource: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: Codable, Equatable, Hashable, Sendable {
        /// A running application, by bundle ID (with its helper processes); `name` for display.
        case app(bundleID: String, name: String)
        /// An input channel of the interface (0-based), mono.
        case input(channel: Int)
        /// Two input channels of the interface, from `firstChannel` on (0-based), stereo.
        case inputPair(firstChannel: Int)
        /// Whatever plays to an audio device (by UID), e.g. a MasterChain device a browser tab
        /// or an app's output setting is sent to; muted there, it plays through its mixes.
        case device(uid: String, name: String)
        /// Everything else: what plays in no mix of its own (applications that aren't sources
        /// anywhere, system sounds) – in the main mix.
        case others

        /// What identifies the source across mixes (its effect chain is stored under it).
        public var key: String {
            switch self {
            case let .app(bundleID, _): "app:\(bundleID)"
            case let .input(channel): "input:\(channel)"
            case let .inputPair(first): "inputs:\(first)"
            case let .device(uid, _): "device:\(uid)"
            case .others: "others"
            }
        }

        public var isStereo: Bool {
            if case .input = self {
                return false
            }
            return true
        }
    }

    public var id: UUID
    public var kind: Kind
    /// Level in dB.
    public var gainDB: Double { didSet { staleGains() } }
    /// -1 (left) … 1 (right); for stereo sources the balance.
    public var pan: Double { didSet { staleGains() } }
    public var muted: Bool { didSet { staleGains() } }
    /// Soloed in its mix: while one source of a mix is, the mix plays only its soloed ones.
    public var solo: Bool
    /// The effect chain it runs through: `nil` the source's shared one (`kind.key`), otherwise
    /// another chain of the same source (`Kind.key` + "#" + an ID) – of this mix alone, or
    /// shared with other mixes that chose it. Each chain runs once.
    public var chain: String?
    /// Its fader linked with the same source's in other mixes (those linked too): moving one
    /// moves them all.
    public var linkedGain: Bool
    /// How many channels it has (an application's as its tap last had them; 0: not known yet,
    /// as its kind has: an input one, the others two).
    public var channels: Int = 0 { didSet { stale() } }
    /// The channels chosen for it (nil: as its tap has them) – a device of 16 channels an
    /// application plays 6 to, say.
    public var chosenChannels: Int? { didSet { stale() } }
    /// Per strip (channel): its level in dB after the source's (missing: 0), and the muted ones.
    public var stripGains: [Double] = [] { didSet { staleGains() } }
    public var mutedStrips: [Int] = [] { didSet { staleGains() } }
    /// Its strips' faders as one group (moving one sets all to its level), and their mutes.
    public var linksStripFaders = false
    public var linksStripMutes = false
    /// In a stereo mix (`InputMix.stereo`): the first of the two channels played (on left and
    /// right; 0 = channels 1 + 2, 2 = 3 + 4, …); nil: all mixed down.
    public var stereoPair: Int? { didSet { stale() } }
    /// In a multichannel mix too as two channels (mixed down, or `stereoPair`): one strip.
    public var intoStereo = false { didSet { stale() } }
    /// Its two channels upmixed to L, R, C and LFE (four strips; in a stereo mix L and R with
    /// the LFE on both).
    public var upmix = false { didSet { stale() } }

    /// What the Rust foundation worked out of it (after every change).
    public struct Facts: Codable, Equatable, Sendable {
        public var strips = 1
        public var stereoPairStart: Int?
        /// Linear gains to the mix's left and right (level, balance, mute).
        public var gains: [Float] = [1, 1]
        /// Per strip: its linear gain.
        public var stripGains: [Float] = [1]
    }

    /// What is worked out of it: see `Facts`. Asked of the Rust foundation when first read
    /// after a change.
    /// A level changing (a fader drag) leaves the rest as it is: only its gains are asked anew.
    public var facts: Facts {
        var facts = factsBox.value { MixerCore.facts(of: self) ?? Facts() }
        let gains = gainsBox.value { MixerCore.facts(of: self) ?? facts }
        facts.gains = gains.gains
        facts.stripGains = gains.stripGains
        return facts
    }

    private var factsBox = FactsBox<Facts>()
    private var gainsBox = FactsBox<Facts>()

    /// A value changed: its facts are asked anew when next read.
    private mutating func stale() {
        factsBox = FactsBox()
        gainsBox = FactsBox()
    }

    /// Its level, balance or mutes changed: its gains are asked anew when next read.
    private mutating func staleGains() {
        gainsBox = FactsBox()
    }

    /// A change by the Rust foundation's rules (`masterchain_core::mixer::edit_source`).
    private mutating func edit(_ operation: String, _ arguments: [String: Any]) {
        if let edited = MixerCore.edited(self, operation, arguments) {
            self = edited
        }
    }

    /// Its levels, for `InputMix.levels`.
    var levels: [Double] {
        [gainDB, pan, muted ? 1 : 0, solo ? 1 : 0, Double(stripGains.count)] + stripGains
            + [Double(mutedStrips.count)] + mutedStrips.map(Double.init)
    }

    /// What the mix's facts depend on of it (not its levels).
    public struct Shape: Equatable, Sendable {
        var id: UUID
        var key: String
        var chain: String?
        var channels: Int
        var chosenChannels: Int?
        var playedChannels: Int
        var stripTargets: [Int]
        var stereoPair: Int?
        var intoStereo: Bool
        var upmix: Bool
    }

    var shape: Shape {
        Shape(id: id, key: kind.key, chain: chain, channels: channels, chosenChannels: chosenChannels,
              playedChannels: playedChannels, stripTargets: stripTargets, stereoPair: stereoPair, intoStereo: intoStereo, upmix: upmix)
    }

    /// The two channels played in a stereo mix (nil: all mixed down), within its channels.
    public var stereoPairStart: Int? {
        facts.stereoPairStart
    }

    /// A strip's level in dB.
    public func stripGainDB(_ strip: Int) -> Double {
        strip < stripGains.count ? stripGains[strip] : 0
    }

    /// Sets a strip's level in dB.
    /// Linked faders: all strips (as many as there are).
    public mutating func setStripGainDB(_ strip: Int, _ db: Double) {
        edit("setStripGainDB", ["strip": strip, "db": db])
    }

    /// Mutes a strip or turns it on again – linked mutes: all strips with it.
    public mutating func toggleStripMute(_ strip: Int) {
        edit("toggleStripMute", ["strip": strip])
    }

    /// A strip's linear gain (its level and mute; the source's own comes on top).
    public func stripGain(_ strip: Int) -> Float {
        strip < facts.stripGains.count ? facts.stripGains[strip] : 1
    }

    /// One of its strips as a source of its own (for its meter: its chain, its level).
    public func strip(_ strip: Int) -> MixSource {
        var copy = self
        copy.chain = stripKey(strip)
        copy.gainDB = gainDB + stripGainDB(strip)
        copy.muted = muted || mutedStrips.contains(strip)
        copy.pan = 0
        return copy
    }

    /// How many of its channels played sound so far (the highest one's number).
    public var playedChannels: Int = 0 { didSet { stale() } }
    /// Per strip: the channel of the mix it plays on (missing: its own number).
    public var stripTargets: [Int] = [] { didSet { stale() } }

    /// Its strips: one per channel when it has more than two (each with a chain of its own,
    /// `stripKey`), else one. Not chosen: as many as play – a stereo or mono application on a
    /// device of 16 channels is one stereo strip, 5.1 six strips.
    public var strips: Int {
        facts.strips
    }

    /// A channel's share of left and right when its source of `count` channels is mixed down
    /// to stereo: L and R as they are, the center (5 channels or more) on both at -3 dB, the
    /// LFE (6 or more) left out, the others to their side at -3 dB.
    public static func downmixGains(ofChannel channel: Int, of count: Int) -> (left: Float, right: Float) {
        MixerCore.tables.downmix(channel, of: count)
    }

    /// Strips shown of a source without a choice, unless more channels play.
    public static let shownStrips = 6

    /// The mix channel a strip plays on.
    public func stripTarget(_ strip: Int) -> Int {
        strip < stripTargets.count ? stripTargets[strip] : strip
    }

    /// Lets a strip play on a mix channel.
    public mutating func setStripTarget(_ strip: Int, _ channel: Int) {
        edit("setStripTarget", ["strip": strip, "channel": channel])
    }

    /// The most channels taken of a source (as the engine takes them of an application).
    public static let maxChannels = 16

    /// The chain key of one of its strips: the first runs through its chain, the others
    /// through their own ("…/2", "…/3").
    public func stripKey(_ strip: Int) -> String {
        strip == 0 ? chainKey : "\(chainKey)/\(strip + 1)"
    }

    public static let gainRange: ClosedRange<Double> = -60 ... 12

    public init(id: UUID = UUID(), kind: Kind, gainDB: Double = 0, pan: Double = 0, muted: Bool = false,
                solo: Bool = false, chain: String? = nil, linkedGain: Bool = false)
    {
        self.id = id
        self.kind = kind
        self.gainDB = gainDB
        self.pan = pan
        self.muted = muted
        self.solo = solo
        self.chain = chain
        self.linkedGain = linkedGain
    }

    /// Fields added later are optional when decoding.
    private enum CodingKeys: String, CodingKey {
        case id, kind, gainDB, pan, muted, solo, chain, linkedGain, channels, chosenChannels, stripGains, mutedStrips, playedChannels, stripTargets, linksStripFaders, linksStripMutes, stereoPair, intoStereo, upmix
    }

    /// Read only: what the Rust foundation sends along (`Facts`).
    private enum FactsKey: String, CodingKey {
        case facts
    }

    /// Read only (saved before stereoPair): only the first two channels.
    private enum LegacyKeys: String, CodingKey {
        case firstTwoOnly
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        gainDB = try c.decodeIfPresent(Double.self, forKey: .gainDB) ?? 0
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        solo = try c.decodeIfPresent(Bool.self, forKey: .solo) ?? false
        chain = try c.decodeIfPresent(String.self, forKey: .chain)
        linkedGain = try c.decodeIfPresent(Bool.self, forKey: .linkedGain) ?? false
        channels = try c.decodeIfPresent(Int.self, forKey: .channels) ?? 0
        chosenChannels = try c.decodeIfPresent(Int.self, forKey: .chosenChannels)
        stripGains = try c.decodeIfPresent([Double].self, forKey: .stripGains) ?? []
        mutedStrips = try c.decodeIfPresent([Int].self, forKey: .mutedStrips) ?? []
        playedChannels = try c.decodeIfPresent(Int.self, forKey: .playedChannels) ?? 0
        stripTargets = try c.decodeIfPresent([Int].self, forKey: .stripTargets) ?? []
        linksStripFaders = try c.decodeIfPresent(Bool.self, forKey: .linksStripFaders) ?? false
        linksStripMutes = try c.decodeIfPresent(Bool.self, forKey: .linksStripMutes) ?? false
        stereoPair = try c.decodeIfPresent(Int.self, forKey: .stereoPair)
        intoStereo = try c.decodeIfPresent(Bool.self, forKey: .intoStereo) ?? false
        upmix = try c.decodeIfPresent(Bool.self, forKey: .upmix) ?? false
        if stereoPair == nil, try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .firstTwoOnly) == true {
            stereoPair = 0
        }
        let facts = try decoder.container(keyedBy: FactsKey.self).decodeIfPresent(Facts.self, forKey: .facts)
        factsBox = FactsBox(facts)
        gainsBox = FactsBox(facts)
    }

    /// Its gains in a mix where some sources are soloed (`soloInMix`): silent unless it is one.
    public func channelGains(soloInMix: Bool) -> (left: Float, right: Float) {
        soloInMix && !solo ? (0, 0) : channelGains
    }

    /// The key of the effect chain it runs through (`SourceChain.key`).
    public var chainKey: String {
        chain ?? kind.key
    }

    /// A new key for another chain of this source.
    public static func newChainKey(for kind: Kind) -> String {
        "\(kind.key)#\(UUID().uuidString)"
    }

    /// Linear gains to the mix's left and right: the level, and the pan as a balance (the
    /// middle leaves both sides at the level, turning to one side lowers the other).
    public var channelGains: (left: Float, right: Float) {
        facts.gains.count == 2 ? (facts.gains[0], facts.gains[1]) : (0, 0)
    }

    /// The application's bundle ID, if this is one.
    public var bundleID: String? {
        if case let .app(id, _) = kind {
            return id
        }
        return nil
    }
}

/// The effect chain of a mix source (an application, an input), whichever mixes it is in.
public struct SourceChain: Codable, Equatable, Sendable {
    /// `MixSource.Kind.key`.
    public var key: String
    /// EQ settings by `eqProfileID`, like a pair's chain.
    public var effects: [EffectSlot]
    /// The whole chain bypassed (its effects stay loaded).
    public var bypassed: Bool
    /// Automatic gain compensation for the whole chain (as for an output pair's chain).
    public var autoGain: Bool

    public init(key: String, effects: [EffectSlot] = [], bypassed: Bool = false, autoGain: Bool = false) {
        self.key = key
        self.effects = effects
        self.bypassed = bypassed
        self.autoGain = autoGain
    }

    private enum CodingKeys: String, CodingKey {
        case key, effects, bypassed, autoGain
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        effects = try c.decodeIfPresent([EffectSlot].self, forKey: .effects) ?? []
        bypassed = try c.decodeIfPresent(Bool.self, forKey: .bypassed) ?? false
        autoGain = try c.decodeIfPresent(Bool.self, forKey: .autoGain) ?? false
    }
}

/// Mixes and their sources' chains, as saved.
public struct InputMixSetup: Codable, Equatable, Sendable {
    public var mixes: [InputMix]
    /// Also of sources no mix takes right now (they get their chain back when added again).
    public var chains: [SourceChain]

    public init(mixes: [InputMix] = [], chains: [SourceChain] = []) {
        self.mixes = mixes
        self.chains = chains
    }
}

public enum InputMixStorage {
    public static func encode(_ setup: InputMixSetup) -> Data? {
        try? JSONEncoder().encode(setup)
    }

    public static func decode(_ data: Data?) -> InputMixSetup {
        guard let data else { return InputMixSetup() }
        var setup = (try? JSONDecoder().decode(InputMixSetup.self, from: data)) ?? InputMixSetup()
        setup.mixes = Array(setup.mixes.prefix(InputMix.maxMixes))
        return setup
    }

    /// The most mix sources (all mixes together, strips counted; the engine's limit).
    public static let maxSources = 64

    /// A source as the engine runs it: one source (or one channel of it, a strip) through one
    /// chain.
    public struct Source: Decodable, Equatable, Sendable {
        public var kind: MixSource.Kind
        public var chainKey: String
        /// The channel of a strip (nil: the whole source).
        public var channel: Int? = nil
        /// `channel` is a part of its upmix (0 L, 1 R, 2 C, 3 LFE).
        public var upmix: Bool? = nil
        /// The whole source's chain key: its input gain and polarity are for all its strips.
        public var sourceKey: String? = nil

        public init(kind: MixSource.Kind, chainKey: String, channel: Int? = nil) {
            self.kind = kind
            self.chainKey = chainKey
            self.channel = channel
        }
    }

    /// The sources of all mixes with their chains, each chain once, in order of first use:
    /// the engine runs each once; its index here is its index in the engine. (Asked often by
    /// the views: the last answer is kept while the mixes stay the same.)
    public static func sources(_ mixes: [InputMix]) -> [Source] {
        lastSources.answer(for: mixes.map(\.sourcesShape)) { MixerCore.call("sources", mixes: mixes) ?? [] }
    }

    /// Kept by what the answer depends on (not the levels: a fader drag asks again and again).
    private static let lastSources = LastAnswer<[[MixSource.Shape]], [Source]>()

    /// What all mixes capture on their own (each once, in order of first use): applications and
    /// devices, by `MixSource.Kind.key`. Their index here is the engine's application index.
    public static func captures(_ mixes: [InputMix]) -> [String] {
        lastCaptures.answer(for: mixes.map(\.sourcesShape)) { MixerCore.call("captures", mixes: mixes) ?? [] }
    }

    private static let lastCaptures = LastAnswer<[[MixSource.Shape]], [String]>()

    /// The applications all mixes take (each once, in order of first use): the ones captured
    /// on their own.
    public static func capturedApps(_ mixes: [InputMix]) -> [String] {
        lastApps.answer(for: mixes.map(\.sourcesShape)) { MixerCore.call("capturedApps", mixes: mixes) ?? [] }
    }

    private static let lastApps = LastAnswer<[[MixSource.Shape]], [String]>()

    /// Whether a process (its bundle ID) belongs to an application: the app itself or one of
    /// its helpers (bundle IDs below the app's, e.g. com.google.Chrome.helper).
    public static func process(_ processBundleID: String, belongsTo appBundleID: String) -> Bool {
        processBundleID == appBundleID || processBundleID.hasPrefix(appBundleID + ".")
    }
}

public extension [InputMix] {
    /// Whether `mix` playing into `target` would close a circle (`target` plays into `mix`,
    /// directly or through others), or is the mix itself.
    func wouldNest(_ mix: UUID, into target: UUID) -> Bool {
        MixerCore.call("wouldNest", mixes: self, ["mix": mix.uuidString, "target": target.uuidString]) ?? true
    }

    /// The mixes' indices in the order they are worked out: a mix after every mix that plays
    /// into it.
    var nestingOrder: [Int] {
        MixerCore.call("nestingOrder", mixes: self) ?? [Int](indices)
    }
}

/// The last answer to a question, kept while it is asked of the same value (thread-safe).
final class LastAnswer<Question: Equatable & Sendable, Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (Question, Answer)?

    func answer(for question: Question, _ work: () -> Answer) -> Answer {
        lock.lock()
        if let last, last.0 == question {
            lock.unlock()
            return last.1
        }
        lock.unlock()
        let answer = work()
        lock.lock()
        last = (question, answer)
        lock.unlock()
        return answer
    }
}

/// Facts worked out of a value, once, when first read: shared by its copies until one of them
/// changes (and gets a new box). Left out of comparisons – they follow from the values.
final class FactsBox<Facts: Sendable>: Equatable, @unchecked Sendable {
    private let lock = NSLock()
    private var facts: Facts?

    init(_ facts: Facts? = nil) {
        self.facts = facts
    }

    func value(_ work: () -> Facts) -> Facts {
        lock.lock()
        defer { lock.unlock() }
        if let facts { return facts }
        let made = work()
        facts = made
        return made
    }

    static func == (_: FactsBox, _: FactsBox) -> Bool {
        true
    }
}
