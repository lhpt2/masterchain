import Foundation
import MasterChainRust

/// An input mix: running applications (captured on their own, taken out of the Mac's normal
/// output) and inputs of the interface, mixed with their own levels. Each source has an
/// effect chain (`SourceChain`): by default one shared by all mixes it is in – it runs once –
/// or one of its own in a mix (`MixSource.chain`). A mix plays on
/// output pairs of the interface directly, or as a source in the routing ("Mix 1 L/R"),
/// through a pair's chain like the Mac's stereo mix.
public struct InputMix: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var sources: [MixSource]
    /// Volume after the chain, in dB.
    public var volumeDB: Double
    public var muted: Bool
    /// Soloed: while one mix is, only the soloed mixes play (the stereo mix plays on).
    public var solo: Bool
    /// Balance of the whole mix, -1 (left) … 1 (right).
    public var pan: Double
    /// Per channel of the mix (0: left, 1: right, …): the output channels it plays on, added to
    /// what they play, before their pairs' chains (like the Mac's mix).
    public var outputs: [[Int]] = []
    /// The mixes it plays into (nested, like a bus): after its fader, before their chains.
    public var intoMixes: [UUID] = []
    /// Where its sides go in those mixes (mix ID → bits; missing: as they are): see `RouteBit`.
    public var intoRoutes: [String: Int] = [:]
    /// Into those mixes beyond its first two channels' four points: per mix ID, per channel of
    /// it (as text), the channels there it plays on (missing: none; see `linkChannels`).
    public var intoChannels: [String: [String: [Int]]] = [:]
    /// Its chains work on each of its channels alone (else on each pair of them).
    public var chainsPerChannel = false
    /// A stereo output: its multichannel sources come in as two channels (each by its
    /// `stereoPair`), the mix stays at two.
    public var stereo = false
    /// Built with multichannel support (`MULTICHANNEL`); without, every mix plays as stereo.
    #if MULTICHANNEL
        public static let multichannel = true
    #else
        public static let multichannel = false
    #endif
    /// Plays as stereo: chosen so, or no multichannel support built in.
    public var playsStereo: Bool {
        stereo || !Self.multichannel
    }

    /// Its channels: as many as its widest source has, or the highest one a strip plays on
    /// (at least two).
    public var channels: Int {
        guard !playsStereo else { return 2 }
        return max(2, sources.map { source in
            source.strips > 1 ? max(source.strips, (0 ..< source.strips).map { source.stripTarget($0) + 1 }.max() ?? 0) : 2
        }.max() ?? 2)
    }

    /// The engine runs it as stereo lanes: one per pair of its channels, or per channel
    /// (`chainsPerChannel`), each through the same chains.
    public var lanes: Int {
        chainsPerChannel ? channels : (channels + 1) / 2
    }

    /// A channel's name in a mix of so many: the speakers of 5.1 and 7.1 (as macOS orders
    /// them), L/R for stereo, numbers otherwise.
    public static func channelName(_ channel: Int, of channels: Int) -> String {
        let names: [String] = switch channels {
        case 2: ["L", "R"]
        case 6: ["L", "R", "C", "LFE", "Ls", "Rs"]
        case 8: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"]
        default: []
        }
        return channel < names.count ? names[channel] : "\(channel + 1)"
    }

    /// The channels of another mix (of `count`) one of its channels plays on.
    public func targets(ofChannel channel: Int, intoMix target: UUID, of count: Int) -> [Int] {
        guard intoMixes.contains(target) else { return [] }
        let bits = routes(intoMix: target)
        let points = channel < 2 ? Self.pairPoints.filter { bits & $0.0 != 0 && $0.1 == channel }.map(\.2) : []
        let more = intoChannels[target.uuidString]?[String(channel)] ?? []
        return (points + more).filter { $0 < count }
    }

    /// Into another mix (of `count` channels) with linked channels: its channels from 3 on onto
    /// the same ones there, as left and right go together.
    public mutating func linkChannels(intoMix target: UUID, of count: Int) {
        guard intoMixes.contains(target) else { return }
        for channel in 2 ..< max(2, min(channels, count)) {
            intoChannels[target.uuidString, default: [:]][String(channel)] = [channel]
        }
    }

    /// Lets one of its channels play on a channel of another mix (of `count`), or not.
    public mutating func setTarget(_ to: Int, ofChannel channel: Int, intoMix target: UUID, of count: Int, _ on: Bool) {
        if channel < 2, to < 2 {
            let point = Self.pairPoints.first { $0.1 == channel && $0.2 == to }?.0 ?? 0
            let bits = routes(intoMix: target)
            return setRoutes(intoMix: target, on ? bits | point : bits & ~point)
        }
        let key = target.uuidString
        if !intoMixes.contains(target) {
            intoMixes.append(target)
            intoRoutes[key] = 0
        }
        var list = targets(ofChannel: channel, intoMix: target, of: count).filter { channel >= 2 || $0 >= 2 }
        list.removeAll { $0 == to }
        if on { list = (list + [to]).sorted() }
        intoChannels[key, default: [:]][String(channel)] = list
        if routes(intoMix: target) == 0 {
            setRoutes(intoMix: target, 0)
        }
    }

    /// Where one of its channels is in its lanes: the lane, and the lane's side (0: left, 1:
    /// right – a channel alone in its lane keeps its side, so a stereo source needs no crossing).
    public static func place(ofChannel channel: Int, perChannel: Bool) -> (lane: Int, side: Int) {
        (perChannel ? channel : channel / 2, channel % 2)
    }

    /// Its points into another mix (0: not into it).
    public func routes(intoMix target: UUID) -> Int {
        intoMixes.contains(target) ? intoRoutes[target.uuidString] ?? RouteBit.straight : 0
    }

    /// Sets its points into another mix (0: not into it any more, unless channels beyond the
    /// first two play there).
    public mutating func setRoutes(intoMix target: UUID, _ bits: Int) {
        let key = target.uuidString
        if bits == 0, intoChannels[key]?.values.contains(where: { !$0.isEmpty }) == true {
            intoRoutes[key] = 0
        } else if bits == 0 {
            intoMixes.removeAll { $0 == target }
            intoRoutes[key] = nil
            intoChannels[key] = nil
        } else {
            if !intoMixes.contains(target) { intoMixes.append(target) }
            intoRoutes[target.uuidString] = bits == RouteBit.straight ? nil : bits
        }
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
        self.outputPairs = outputPairs
    }

    /// The output pairs (0 = 1/2) it plays on; set: new ones as they are (left to left, right
    /// to right), ones left out off.
    public var outputPairs: [Int] {
        get { Array(Set(outputs.joined().map { $0 / 2 })).sorted() }
        set {
            // A pair it leaves: all its channels leave it.
            for pair in outputPairs where !newValue.contains(pair) {
                for channel in outputs.indices {
                    outputs[channel].removeAll { $0 / 2 == pair }
                }
            }
            for pair in newValue where pair >= 0 && !outputPairs.contains(pair) {
                setRoutes(RouteBit.straight, onPair: pair)
            }
        }
    }

    /// The output channels one of its channels plays on.
    public func outputs(ofChannel channel: Int) -> [Int] {
        outputs.indices.contains(channel) ? outputs[channel] : []
    }

    /// Lets one of its channels play on an output channel or not.
    public mutating func setOutput(_ output: Int, ofChannel channel: Int, _ on: Bool) {
        while outputs.count <= channel {
            outputs.append([])
        }
        outputs[channel].removeAll { $0 == output }
        if on {
            outputs[channel] = (outputs[channel] + [output]).sorted()
        }
    }

    /// The output channels one of its channels plays on, as the engine takes them (bit n:
    /// channel n; the low and the high 64 bits).
    public func outputMask(ofChannel channel: Int) -> (low: UInt64, high: UInt64) {
        outputs(ofChannel: channel).filter { (0 ..< 128).contains($0) }.reduce((UInt64(0), UInt64(0))) {
            $1 < 64 ? ($0.0 | 1 << UInt64($1), $0.1) : ($0.0, $0.1 | 1 << UInt64($1 - 64))
        }
    }

    /// Its left and right side on a pair's channels: (bit, side, output channel of the pair).
    private static let pairPoints = [(RouteBit.leftToLeft, 0, 0), (RouteBit.leftToRight, 0, 1),
                                     (RouteBit.rightToLeft, 1, 0), (RouteBit.rightToRight, 1, 1)]

    /// Linear gains of a balance (-1 … 1) for left and right: the middle leaves both at 1,
    /// turning to one side lowers the other.
    public static func balanceGains(_ pan: Double) -> (left: Float, right: Float) {
        let pan = Float(min(max(pan, -1), 1))
        return (min(1, 1 - pan), min(1, 1 + pan))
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
        muted ? 0 : GraphicEQ.decibelsToGain(min(max(volumeDB, Self.volumeRange.lowerBound), Self.volumeRange.upperBound))
    }

    /// Its left and right side's points on a pair (0: it doesn't play there).
    public func routes(onPair pair: Int) -> Int {
        Self.pairPoints.reduce(0) { bits, point in
            outputs(ofChannel: point.1).contains(2 * pair + point.2) ? bits | point.0 : bits
        }
    }

    /// Sets its left and right side's points on a pair (0: off the pair; its other channels
    /// keep theirs).
    public mutating func setRoutes(_ bits: Int, onPair pair: Int) {
        for channel in outputs.indices.prefix(2) {
            outputs[channel].removeAll { $0 / 2 == pair }
        }
        for (bit, side, output) in Self.pairPoints where bits & bit != 0 {
            setOutput(2 * pair + output, ofChannel: side, true)
        }
    }

    /// Fields added later are optional when decoding.
    private enum CodingKeys: String, CodingKey {
        case id, name, sources, volumeDB, muted, solo, pan, outputs, intoMixes, intoRoutes, intoChannels, chainsPerChannel, stereo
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
    public var gainDB: Double
    /// -1 (left) … 1 (right); for stereo sources the balance.
    public var pan: Double
    public var muted: Bool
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
    public var channels: Int = 0
    /// The channels chosen for it (nil: as its tap has them) – a device of 16 channels an
    /// application plays 6 to, say.
    public var chosenChannels: Int?
    /// Per strip (channel): its level in dB after the source's (missing: 0), and the muted ones.
    public var stripGains: [Double] = []
    public var mutedStrips: [Int] = []
    /// Its strips' faders as one group (moving one sets all to its level), and their mutes.
    public var linksStripFaders = false
    public var linksStripMutes = false
    /// In a stereo mix (`InputMix.stereo`): the first of the two channels played (on left and
    /// right; 0 = channels 1 + 2, 2 = 3 + 4, …); nil: all mixed down.
    public var stereoPair: Int?

    /// The two channels played in a stereo mix (nil: all mixed down), within its channels.
    public var stereoPairStart: Int? {
        guard let first = stereoPair, strips > 1 else { return nil }
        return min(max(first, 0), strips - 2)
    }

    /// A strip's level in dB.
    public func stripGainDB(_ strip: Int) -> Double {
        strip < stripGains.count ? stripGains[strip] : 0
    }

    /// Sets a strip's level in dB.
    /// Linked faders: all strips (as many as there are).
    public mutating func setStripGainDB(_ strip: Int, _ db: Double) {
        let count = linksStripFaders ? max(strip + 1, strips, stripGains.count) : strip + 1
        while stripGains.count < count {
            stripGains.append(0)
        }
        if linksStripFaders {
            stripGains = Array(repeating: db, count: count)
        } else {
            stripGains[strip] = db
        }
    }

    /// Mutes a strip or turns it on again – linked mutes: all strips with it.
    public mutating func toggleStripMute(_ strip: Int) {
        let mute = !mutedStrips.contains(strip)
        let affected = linksStripMutes ? Array(0 ..< max(strip + 1, strips)) : [strip]
        mutedStrips.removeAll { affected.contains($0) }
        if mute {
            mutedStrips += affected
        }
    }

    /// A strip's linear gain (its level and mute; the source's own comes on top).
    public func stripGain(_ strip: Int) -> Float {
        mutedStrips.contains(strip) ? 0
            : GraphicEQ.decibelsToGain(min(max(stripGainDB(strip), Self.gainRange.lowerBound), Self.gainRange.upperBound))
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
    public var playedChannels: Int = 0
    /// Per strip: the channel of the mix it plays on (missing: its own number).
    public var stripTargets: [Int] = []

    /// Its strips: one per channel when it has more than two (each with a chain of its own,
    /// `stripKey`), else one. Not chosen: as many as play – a stereo or mono application on a
    /// device of 16 channels is one stereo strip, 5.1 six strips.
    public var strips: Int {
        let count = chosenChannels ?? channels
        guard count > 2 else { return 1 }
        if chosenChannels != nil {
            return min(count, Self.maxChannels)
        }
        return playedChannels > 2 ? min(count, Self.maxChannels, playedChannels) : 1
    }

    /// A channel's share of left and right when its source of `count` channels is mixed down
    /// to stereo: L and R as they are, the center (5 channels or more) on both at -3 dB, the
    /// LFE (6 or more) left out, the others to their side at -3 dB.
    public static func downmixGains(ofChannel channel: Int, of count: Int) -> (left: Float, right: Float) {
        let half: Float = 0.7071
        switch channel {
        case 0: return (1, 0)
        case 1: return (0, 1)
        case 2 where count >= 5: return (half, half)
        case 3 where count >= 6: return (0, 0)
        default: return channel % 2 == 0 ? (half, 0) : (0, half)
        }
    }

    /// Strips shown of a source without a choice, unless more channels play.
    public static let shownStrips = 6

    /// The mix channel a strip plays on.
    public func stripTarget(_ strip: Int) -> Int {
        strip < stripTargets.count ? stripTargets[strip] : strip
    }

    /// Lets a strip play on a mix channel.
    public mutating func setStripTarget(_ strip: Int, _ channel: Int) {
        while stripTargets.count <= strip {
            stripTargets.append(stripTargets.count)
        }
        stripTargets[strip] = channel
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
        case id, kind, gainDB, pan, muted, solo, chain, linkedGain, channels, chosenChannels, stripGains, mutedStrips, playedChannels, stripTargets, linksStripFaders, linksStripMutes, stereoPair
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
        if stereoPair == nil, try decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .firstTwoOnly) == true {
            stereoPair = 0
        }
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
        guard !muted else { return (0, 0) }
        let level = GraphicEQ.decibelsToGain(min(max(gainDB, Self.gainRange.lowerBound), Self.gainRange.upperBound))
        let pan = Float(min(max(pan, -1), 1))
        return (level * min(1, 1 - pan), level * min(1, 1 + pan))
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
    public struct Source: Equatable, Sendable {
        public var kind: MixSource.Kind
        public var chainKey: String
        /// The channel of a strip (nil: the whole source).
        public var channel: Int? = nil
    }

    /// The sources of all mixes with their chains, each chain once, in order of first use:
    /// the engine runs each once; its index here is its index in the engine.
    public static func sources(_ mixes: [InputMix]) -> [Source] {
        var seen = Set<String>()
        let all = mixes.flatMap(\.sources).filter { seen.insert($0.chainKey).inserted }.flatMap { source in
            source.strips == 1 ? [Source(kind: source.kind, chainKey: source.chainKey)]
                : (0 ..< source.strips).map { Source(kind: source.kind, chainKey: source.stripKey($0), channel: $0) }
        }
        return Array(all.prefix(maxSources))
    }

    /// What all mixes capture on their own (each once, in order of first use): applications and
    /// devices, by `MixSource.Kind.key`. Their index here is the engine's application index.
    public static func captures(_ mixes: [InputMix]) -> [String] {
        MixerCore.call("captures", mixes: mixes) ?? []
    }

    /// The applications all mixes take (each once, in order of first use): the ones captured
    /// on their own.
    public static func capturedApps(_ mixes: [InputMix]) -> [String] {
        MixerCore.call("capturedApps", mixes: mixes) ?? []
    }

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
        if mix == target { return true }
        var seen: Set<UUID> = []
        var stack = [target]
        while let current = stack.popLast() {
            guard seen.insert(current).inserted, let found = first(where: { $0.id == current }) else { continue }
            if found.intoMixes.contains(mix) { return true }
            stack += found.intoMixes
        }
        return false
    }

    /// The mixes' indices in the order they are worked out: a mix after every mix that plays
    /// into it.
    var nestingOrder: [Int] {
        var order: [Int] = []
        var placed: Set<Int> = []
        func place(_ index: Int, _ depth: Int) {
            guard !placed.contains(index), depth < count + 1 else { return }
            let id = self[index].id
            for (child, other) in enumerated() where other.intoMixes.contains(id) {
                place(child, depth + 1)
            }
            if placed.insert(index).inserted { order.append(index) }
        }
        for index in indices { place(index, 0) }
        return order
    }
}
