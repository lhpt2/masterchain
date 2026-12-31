import Foundation
import MasterChainRust

/// The chains' indices ("pairs" in the engine's API): the output pairs' own chains from 0, then
/// from fixed bases the mix sources', the mixes', the output pairs' post-fader chains and the
/// mixes' post-fader chains. Which index is whose, both ways.
public struct ChainLayout: Equatable, Sendable {
    /// Where each kind of chain starts, and how many there can be.
    public struct Bases: Equatable, Sendable {
        public var source: Int
        public var mix: Int
        public var post: Int
        public var mixPost: Int
        public var maxMixes: Int

        public init(source: Int, mix: Int, post: Int, mixPost: Int, maxMixes: Int) {
            self.source = source
            self.mix = mix
            self.post = post
            self.mixPost = mixPost
            self.maxMixes = maxMixes
        }

        /// As the engine has them.
        public static let engine = Bases(source: Int(MC_SOURCE_CHAIN_BASE), mix: Int(MC_MIX_CHAIN_BASE),
                                         post: Int(MC_POST_CHAIN_BASE), mixPost: Int(MC_MIX_POST_CHAIN_BASE),
                                         maxMixes: Int(MC_MAX_MIXES))

        /// Output pairs that can have a post-fader chain.
        public var maxPostPairs: Int {
            mixPost - post
        }
    }

    public var bases: Bases
    /// How many output pairs, mix sources (with a chain each) and mixes there are.
    public var pairs: Int
    public var sources: Int
    public var mixes: Int

    public init(pairs: Int, sources: Int, mixes: Int, bases: Bases = .engine) {
        self.pairs = pairs
        self.sources = sources
        self.mixes = mixes
        self.bases = bases
    }

    // MARK: Sources and mixes

    /// The chain of mix source `index`.
    public func sourceChain(_ index: Int) -> Int {
        bases.source + index
    }

    /// The mix source whose chain this is, if it is one.
    public func source(ofChain index: Int) -> Int? {
        let i = index - bases.source
        return i >= 0 && i < sources ? i : nil
    }

    /// The chain of the mix at `index`.
    public func mixChain(_ index: Int) -> Int {
        Self.mixChain(index, bases: bases)
    }

    /// The chain of the mix at `index` (needs no counts: e.g. for its color).
    public static func mixChain(_ index: Int, bases: Bases = .engine) -> Int {
        bases.mix + index
    }

    /// The mix (its place) whose chain this is, if it is one.
    public func mix(ofChain index: Int) -> Int? {
        let m = index - bases.mix
        return m >= 0 && m < mixes && m < bases.maxMixes ? m : nil
    }

    /// The chains of all mixes (as many as the engine takes).
    public var mixChains: [Int] {
        (0 ..< min(mixes, bases.maxMixes)).map(mixChain)
    }

    // MARK: Post-fader chains

    /// The post-fader chain of an output pair (after its volume).
    public func postChain(_ pair: Int) -> Int {
        bases.post + pair
    }

    /// The output pair whose post-fader chain this is, if it is one.
    public func pair(ofPostChain index: Int) -> Int? {
        let pair = index - bases.post
        return pair >= 0 && pair < min(pairs, bases.maxPostPairs) ? pair : nil
    }

    /// The output pair whose chain this is: its own (pre-fader) or its post-fader one.
    public func outputPair(ofChain index: Int) -> Int? {
        index < pairs ? index : pair(ofPostChain: index)
    }

    /// The post-fader chains of all output pairs (as many as the engine takes).
    public var postChains: [Int] {
        (0 ..< min(pairs, bases.maxPostPairs)).map(postChain)
    }

    /// The post-fader chain of the mix at `index` (after its gain and balance).
    public func mixPostChain(_ index: Int) -> Int {
        bases.mixPost + index
    }

    /// The mix (its place) whose post-fader chain this is, if it is one.
    public func mix(ofPostChain index: Int) -> Int? {
        let m = index - bases.mixPost
        return m >= 0 && m < mixes && m < bases.maxMixes ? m : nil
    }

    /// The post-fader chains of all mixes.
    public var mixPostChains: [Int] {
        (0 ..< min(mixes, bases.maxMixes)).map(mixPostChain)
    }

    // MARK: Before and after the fader

    /// The chain after the fader of an output's or a mix's chain, if it has one.
    public func postFaderChain(of chain: Int) -> Int? {
        if chain < pairs {
            return postChain(chain)
        }
        return mix(ofChain: chain).map(mixPostChain)
    }

    /// The chain before the fader of an output's or a mix's post-fader chain.
    public func preFaderChain(of chain: Int) -> Int? {
        if let pair = pair(ofPostChain: chain) {
            return pair
        }
        return mix(ofPostChain: chain).map(mixChain)
    }

    /// Every chain: the pairs', the mix sources', the mixes', the post-fader ones; `minimal`
    /// (that edition): only the outputs' own and post-fader ones.
    public func all(minimal: Bool = false) -> [Int] {
        if minimal {
            return Array(0 ..< pairs) + postChains
        }
        return Array(0 ..< pairs) + (0 ..< sources).map(sourceChain) + mixChains + postChains + mixPostChains
    }

    /// The key an output pair's post-fader chain is kept under (with the sources' chains).
    public static func postChainKey(_ pair: Int) -> String {
        "post:\(pair)"
    }
}
