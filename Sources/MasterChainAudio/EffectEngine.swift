import Foundation
import MasterChainCore
import MasterChainRust

/// An effect in a pair's chain. The chain itself runs in the shared engine (Rust, as on Linux):
/// per effect its input gain, the effect, its output gain, with meters and loudness around it.
/// A node describes itself for that chain (`addToChain`); its gain staging and meters live in
/// a stage the engine shares (`stage`).
///
/// Effects of the shared engine (EQ, JSFX) run there entirely. Others (Audio Units) override
/// `process`, which the engine calls on the real-time audio thread: no allocations, no
/// blocking locks, no Objective-C/Swift runtime work that may take locks.
/// `open`: the plugin nodes (Audio Units, JSFX, CLAP) in the app subclass it.
open class EffectNode {
    /// Gain staging and meters, shared with the engine's chains.
    public let stage: OpaquePointer

    public init() {
        stage = mc_stage_new(0, 0)!
    }

    deinit {
        mc_stage_free(stage)
    }

    /// Main thread: output gain in dB that makes the effect as loud as its input (based on the
    /// last few seconds of audio), or `nil` if it got no signal.
    package var matchingOutputGainDB: Double? {
        var db = 0.0
        return mc_stage_matching_output_gain_db(stage, &db) ? db : nil
    }

    /// Main thread: gains in dB before and after the effect (live).
    /// Dry/wet, 0 (dry) … 1 (wet).
    package func setWet(_ wet: Double) {
        mc_stage_set_mix(stage, wet)
    }

    /// Main thread: the effect's latency in frames at this sample rate (0: none); its dry
    /// signal is delayed as much.
    open func latencyFrames(sampleRate _: Double) -> Int {
        0
    }

    package func setLatency(_ frames: Int) {
        mc_stage_set_latency(stage, UInt32(clamping: max(frames, 0)))
    }

    package func setGainStaging(inputDB: Double, outputDB: Double) {
        mc_stage_set_gains(stage, inputDB, outputDB)
    }

    /// Peak levels (linear) after the input gain and after the output gain, falling smoothly.
    package var inputPeak: Float {
        mc_stage_input_peak(stage)
    }

    package var outputPeak: Float {
        mc_stage_output_peak(stage)
    }

    /// Main thread: appends this effect to a pair's chain for the engine. By default the
    /// engine calls `process` (and keeps the node alive while a chain uses it).
    open func addToChain(_ chains: OpaquePointer, pair: Int) {
        let context = Unmanaged.passRetained(self).toOpaque()
        mc_chains_add_external(chains, pair, EffectNode.processCallback, EffectNode.releaseCallback, context, stage)
    }

    /// Processes one stereo block in place (audio thread). For a mono "pair" (odd last
    /// channel), `right` is a scratch buffer whose result is discarded.
    open func process(left _: UnsafeMutablePointer<Float>, right _: UnsafeMutablePointer<Float>, frames _: Int) {}

    private static let processCallback: McProcess = { context, left, right, frames in
        guard let context, let left, let right else { return }
        Unmanaged<EffectNode>.fromOpaque(context)._withUnsafeGuaranteedRef {
            $0.process(left: left, right: right, frames: frames)
        }
    }

    /// The engine no longer uses the node (main thread).
    private static let releaseCallback: McRelease = { context in
        guard let context else { return }
        Unmanaged<EffectNode>.fromOpaque(context).release()
    }
}

/// The built-in 10-band graphic EQ as a chain effect: the shared engine's EQ (Rust).
package final class EQNode: EffectNode {
    private let bands = GraphicEQ.bandCount
    private let eq: OpaquePointer = mc_eq_new(nil, nil, 0, 48000)!

    deinit {
        mc_eq_free(eq)
    }

    /// Main thread: new settings; the engine takes them over, keeping the filter memory.
    package func update(profile: EQProfile, sampleRate: Double) {
        let gains = (0 ..< bands).map { $0 < profile.gains.count ? profile.gains[$0] : 0 }
        let qs = (0 ..< bands).map { $0 < profile.qs.count ? profile.qs[$0] : GraphicEQ.q }
        mc_eq_update(eq, gains, qs, profile.preamp, sampleRate)
    }

    package override func addToChain(_ chains: OpaquePointer, pair: Int) {
        mc_chains_add_eq(chains, pair, eq, stage)
    }
}

/// The effect chains of all output pairs, for the shared engine. The engine exists while audio
/// runs (`attach`); the chains and settings are kept here and handed over whenever either
/// changes. Chains the engine replaces are freed by it later, on the main thread – nodes stay
/// alive as long as a chain uses them.
package final class EffectEngine {
    /// The mix sources' chains (input mixer) come after the pairs' (from this index on).
    package static let sourceChainBase = Int(MC_SOURCE_CHAIN_BASE)
    /// The input mixes' chains after the sources' (from this index on), the stereo mix's last.
    package static let mixChainBase = Int(MC_MIX_CHAIN_BASE)
    /// How many input mixes there can be, and the stereo mix's place after them.
    package static let maxMixes = Int(MC_MAX_MIXES)
    /// How many chains there can be: the pairs', the mix sources', the mixes', the stereo mix's.
    package static let maxChains = Int(MC_CHAINS)
    /// The output pairs' post-fader chains (after their volume), from this index on.
    package static let postChainBase = Int(MC_POST_CHAIN_BASE)
    package static let maxPostPairs = mixPostChainBase - postChainBase
    /// The input mixes' post-fader chains (after their gain and balance), from this index on.
    package static let mixPostChainBase = Int(MC_MIX_POST_CHAIN_BASE)
    package static let maxSlots = EffectChain.maxSlotsPerPair
    /// Block size for chain processing; longer device buffers are processed in pieces (the
    /// shared engine's block size).
    package static let maxFrames = 4096

    private var engine: OpaquePointer?
    private var chains: [[EffectNode]] = []
    private var autoGain: [Bool] = []
    private var sampleRate: Double = 48000

    /// Main thread: the engine that runs (`nil` when audio stops); gets everything set so far.
    package func attach(_ engine: OpaquePointer?) {
        self.engine = engine
        guard engine != nil else { return }
        pushSampleRate()
        pushAutoGain()
        pushChains()
    }

    /// Main thread: the device's sample rate (set when audio starts).
    package func setSampleRate(_ rate: Double) {
        if rate > 0 {
            sampleRate = rate
        }
        pushSampleRate()
    }

    /// Main thread: automatic gain compensation for the whole chain, per chain (the pairs',
    /// then from `sourceChainBase` the mix sources').
    package func setAutoGain(_ enabled: [Bool]) {
        autoGain = enabled
        pushAutoGain()
    }

    /// Main thread: the correction the automatic gain compensation applies right now, in dB.
    package func autoGainDB(pair: Int) -> Double {
        guard let engine else { return 0 }
        return mc_engine_auto_gain_db(engine, pair)
    }

    /// Main thread: the (non-bypassed) effects per pair, in processing order; from
    /// `sourceChainBase` on the mix sources'.
    package func setChains(_ chains: [[EffectNode]]) {
        self.chains = chains
        pushChains()
    }

    private func pushSampleRate() {
        if let engine {
            mc_engine_set_sample_rate(engine, sampleRate)
        }
    }

    private func pushAutoGain() {
        guard let engine else { return }
        let enabled = (0 ..< Self.maxChains).map { $0 < autoGain.count && autoGain[$0] }
        mc_engine_set_auto_gain(engine, enabled, enabled.count)
    }

    private func pushChains() {
        guard let engine, let built = mc_chains_new(Self.maxChains) else { return }
        for (pair, chain) in chains.prefix(Self.maxChains).enumerated() {
            for node in chain.prefix(Self.maxSlots) {
                node.addToChain(built, pair: pair)
            }
        }
        mc_engine_set_chains(engine, built)
    }
}
