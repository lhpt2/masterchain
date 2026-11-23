import Foundation
import MasterChainCore
import MasterChainRust
import os

/// An effect in a pair's chain.
///
/// Subclasses override `process`, which runs on the real-time audio thread: no allocations,
/// no blocking locks, no Objective-C/Swift runtime work that may take locks.
/// Parameter changes from the main thread must be handed over without blocking
/// (see `EQNode` for the pattern).
class EffectNode {
    /// Gain staging and meters, shared with the audio thread without locks (single float
    /// reads/writes): [input gain, output gain, input peak, output peak], gains linear.
    private let stage: UnsafeMutablePointer<Float>
    /// Loudness (average power over a few seconds) right before and right after the effect
    /// itself – after the input gain, before the output gain. Used to match the output level.
    private let loudness: UnsafeMutablePointer<Double>

    init() {
        stage = .allocate(capacity: 4)
        stage.initialize(repeating: 0, count: 4)
        stage[0] = 1
        stage[1] = 1
        loudness = .allocate(capacity: 2)
        loudness.initialize(repeating: 0, count: 2)
    }

    deinit {
        stage.deallocate()
        loudness.deallocate()
    }

    /// Main thread: output gain in dB that makes the effect as loud as its input (based on the
    /// last few seconds of audio), or `nil` if it got no signal.
    var matchingOutputGainDB: Double? {
        GainCompensation.correctionDB(inputPower: loudness[0], outputPower: loudness[1])
    }

    /// Main thread: gains in dB before and after the effect.
    func setGainStaging(inputDB: Double, outputDB: Double) {
        stage[0] = GraphicEQ.decibelsToGain(inputDB)
        stage[1] = GraphicEQ.decibelsToGain(outputDB)
    }

    /// Peak levels (linear) after the input gain and after the output gain, falling smoothly.
    var inputPeak: Float { stage[2] }
    var outputPeak: Float { stage[3] }

    /// Audio thread: input gain → meter → effect → output gain → meter.
    final func run(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, seconds: Double) {
        let inGain = stage[0]
        if inGain != 1 {
            for f in 0..<frames { left[f] *= inGain; right[f] *= inGain }
        }
        let inPeak = max(LevelMeter.peak(left, count: frames), LevelMeter.peak(right, count: frames))
        stage[2] = LevelMeter.decayed(previous: stage[2], newPeak: inPeak, seconds: seconds)
        let smoothing = GainCompensation.smoothing(blockSeconds: seconds)
        loudness[0] = GainCompensation.average(loudness[0], with: GainCompensation.meanSquare(left, right, count: frames),
                                               smoothing: smoothing)

        process(left: left, right: right, frames: frames)

        loudness[1] = GainCompensation.average(loudness[1], with: GainCompensation.meanSquare(left, right, count: frames),
                                               smoothing: smoothing)

        let outGain = stage[1]
        if outGain != 1 {
            for f in 0..<frames { left[f] *= outGain; right[f] *= outGain }
        }
        let outPeak = max(LevelMeter.peak(left, count: frames), LevelMeter.peak(right, count: frames))
        stage[3] = LevelMeter.decayed(previous: stage[3], newPeak: outPeak, seconds: seconds)
    }

    /// Processes one stereo block in place. For a mono "pair" (odd last channel),
    /// `right` is a scratch buffer whose result is discarded.
    func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {}
}

/// The built-in 10-band graphic EQ as a chain effect.
final class EQNode: EffectNode {
    private let bands = GraphicEQ.bandCount
    /// The shared Rust EQ, if the Rust foundation is on (it then does all the work; the Swift
    /// filters below stay unused).
    private let rust: OpaquePointer? = RustFoundation.isEnabled ? mc_eq_new(nil, nil, 0, 48_000) : nil

    // Owned by the audio thread.
    private let active: UnsafeMutablePointer<Biquad>
    private let activePreamp: UnsafeMutablePointer<Float>
    private let stateL: UnsafeMutablePointer<BiquadState>
    private let stateR: UnsafeMutablePointer<BiquadState>

    // Shared, protected by `lock`.
    private let pending: UnsafeMutablePointer<Biquad>
    private let pendingPreamp: UnsafeMutablePointer<Float>
    private let dirty: UnsafeMutablePointer<Bool>
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    override init() {
        active = .allocate(capacity: bands)
        active.initialize(repeating: .identity, count: bands)
        pending = .allocate(capacity: bands)
        pending.initialize(repeating: .identity, count: bands)
        stateL = .allocate(capacity: bands)
        stateL.initialize(repeating: BiquadState(), count: bands)
        stateR = .allocate(capacity: bands)
        stateR.initialize(repeating: BiquadState(), count: bands)
        activePreamp = .allocate(capacity: 1)
        activePreamp.initialize(to: 1)
        pendingPreamp = .allocate(capacity: 1)
        pendingPreamp.initialize(to: 1)
        dirty = .allocate(capacity: 1)
        dirty.initialize(to: false)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        super.init()
    }

    deinit {
        [active, pending].forEach { $0.deallocate() }
        [stateL, stateR].forEach { $0.deallocate() }
        [activePreamp, pendingPreamp].forEach { $0.deallocate() }
        dirty.deallocate()
        lock.deallocate()
        if let rust { mc_eq_free(rust) }
    }

    /// Main thread.
    func update(profile: EQProfile, sampleRate: Double) {
        if let rust {
            let gains = (0..<bands).map { $0 < profile.gains.count ? profile.gains[$0] : 0 }
            let qs = (0..<bands).map { $0 < profile.qs.count ? profile.qs[$0] : GraphicEQ.q }
            mc_eq_update(rust, gains, qs, profile.preamp, sampleRate)
            return
        }
        let sections = GraphicEQ.sections(gains: profile.gains, qs: profile.qs, sampleRate: sampleRate)
        let preamp = GraphicEQ.decibelsToGain(profile.preamp)
        os_unfair_lock_lock(lock)
        for b in 0..<bands { pending[b] = b < sections.count ? sections[b] : .identity }
        pendingPreamp.pointee = preamp
        dirty.pointee = true
        os_unfair_lock_unlock(lock)
    }

    override func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if let rust {
            mc_eq_process(rust, left, right, frames)
            return
        }
        // Pick up new settings only if the lock is free; otherwise keep the old ones for this block.
        if os_unfair_lock_trylock(lock) {
            if dirty.pointee {
                active.update(from: pending, count: bands)
                activePreamp.pointee = pendingPreamp.pointee
                dirty.pointee = false
            }
            os_unfair_lock_unlock(lock)
        }
        GraphicEQ.process(left, stride: 1, frames: frames, sections: active, state: stateL,
                          count: bands, preamp: activePreamp.pointee)
        GraphicEQ.process(right, stride: 1, frames: frames, sections: active, state: stateR,
                          count: bands, preamp: activePreamp.pointee)
    }
}

/// The effect chains of all output pairs, shared between the main thread and the audio thread.
///
/// The main thread publishes new chains under a lock; the audio thread only *tries* to take
/// it at the start of each buffer. The audio thread never retains or releases nodes: it holds
/// unmanaged references, and the main thread keeps every node alive until the audio thread
/// has confirmed it switched to a newer chain set.
final class EffectEngine {
    static let maxPairs = StereoRouter.maxChannels / 2
    static let maxSlots = EffectChain.maxSlotsPerPair
    /// Block size for chain processing; longer device buffers are processed in pieces.
    static let maxFrames = 4096

    // Owned by the audio thread.
    private let activeNodes: UnsafeMutablePointer<Unmanaged<EffectNode>?>
    private let activeCounts: UnsafeMutablePointer<Int>
    /// Deinterleaved scratch buffers for one pair.
    let scratchL: UnsafeMutablePointer<Float>
    let scratchR: UnsafeMutablePointer<Float>
    /// Device sample rate, for the meters' fall time.
    private let sampleRate: UnsafeMutablePointer<Double>

    // Automatic gain compensation per pair, for the whole chain. `autoGain` is written by the
    // main thread; the rest belongs to the audio thread (`autoGainCurrent` is read for display).
    private let autoGain: UnsafeMutablePointer<Bool>
    private let chainInPower: UnsafeMutablePointer<Double>
    private let chainOutPower: UnsafeMutablePointer<Double>
    private let autoGainCurrent: UnsafeMutablePointer<Float>

    // Shared, protected by `lock`.
    private let pendingNodes: UnsafeMutablePointer<Unmanaged<EffectNode>?>
    private let pendingCounts: UnsafeMutablePointer<Int>
    private let dirty: UnsafeMutablePointer<Bool>
    private let pendingGeneration: UnsafeMutablePointer<Int>
    private let appliedGeneration: UnsafeMutablePointer<Int>
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Main thread only: strong references per published generation.
    private var retained: [Int: [EffectNode]] = [:]
    private var generation = 0

    init() {
        let slots = Self.maxPairs * Self.maxSlots
        activeNodes = .allocate(capacity: slots)
        activeNodes.initialize(repeating: nil, count: slots)
        pendingNodes = .allocate(capacity: slots)
        pendingNodes.initialize(repeating: nil, count: slots)
        activeCounts = .allocate(capacity: Self.maxPairs)
        activeCounts.initialize(repeating: 0, count: Self.maxPairs)
        pendingCounts = .allocate(capacity: Self.maxPairs)
        pendingCounts.initialize(repeating: 0, count: Self.maxPairs)
        scratchL = .allocate(capacity: Self.maxFrames)
        scratchL.initialize(repeating: 0, count: Self.maxFrames)
        scratchR = .allocate(capacity: Self.maxFrames)
        scratchR.initialize(repeating: 0, count: Self.maxFrames)
        sampleRate = .allocate(capacity: 1)
        sampleRate.initialize(to: 48_000)
        autoGain = .allocate(capacity: Self.maxPairs)
        autoGain.initialize(repeating: false, count: Self.maxPairs)
        chainInPower = .allocate(capacity: Self.maxPairs)
        chainInPower.initialize(repeating: 0, count: Self.maxPairs)
        chainOutPower = .allocate(capacity: Self.maxPairs)
        chainOutPower.initialize(repeating: 0, count: Self.maxPairs)
        autoGainCurrent = .allocate(capacity: Self.maxPairs)
        autoGainCurrent.initialize(repeating: 1, count: Self.maxPairs)
        dirty = .allocate(capacity: 1)
        dirty.initialize(to: false)
        pendingGeneration = .allocate(capacity: 1)
        pendingGeneration.initialize(to: 0)
        appliedGeneration = .allocate(capacity: 1)
        appliedGeneration.initialize(to: 0)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        [activeNodes, pendingNodes].forEach { $0.deallocate() }
        [activeCounts, pendingCounts].forEach { $0.deallocate() }
        [scratchL, scratchR].forEach { $0.deallocate() }
        sampleRate.deallocate()
        autoGain.deallocate()
        [chainInPower, chainOutPower].forEach { $0.deallocate() }
        autoGainCurrent.deallocate()
        dirty.deallocate()
        [pendingGeneration, appliedGeneration].forEach { $0.deallocate() }
        lock.deallocate()
    }

    /// Main thread: the device's sample rate (set when audio starts).
    func setSampleRate(_ rate: Double) {
        if rate > 0 { sampleRate.pointee = rate }
    }

    /// Main thread: automatic gain compensation for the whole chain of each pair.
    func setAutoGain(_ enabled: [Bool]) {
        for pair in 0..<Self.maxPairs {
            autoGain[pair] = pair < enabled.count && enabled[pair]
        }
    }

    /// Main thread: the correction the automatic gain compensation applies right now, in dB.
    func autoGainDB(pair: Int) -> Double {
        guard pair < Self.maxPairs else { return 0 }
        return 20 * log10(Double(max(autoGainCurrent[pair], 1e-6)))
    }

    /// Main thread: publishes the (non-bypassed) effects per pair, in processing order.
    func setChains(_ chains: [[EffectNode]]) {
        generation += 1
        retained[generation] = chains.flatMap { $0 }

        os_unfair_lock_lock(lock)
        for pair in 0..<Self.maxPairs {
            let chain = pair < chains.count ? Array(chains[pair].prefix(Self.maxSlots)) : []
            pendingCounts[pair] = chain.count
            for slot in 0..<Self.maxSlots {
                pendingNodes[pair * Self.maxSlots + slot] = slot < chain.count ? Unmanaged.passUnretained(chain[slot]) : nil
            }
        }
        pendingGeneration.pointee = generation
        dirty.pointee = true
        let applied = appliedGeneration.pointee
        os_unfair_lock_unlock(lock)

        // Generations older than the one the audio thread uses can't be referenced any more.
        retained = retained.filter { $0.key >= applied }
    }

    /// Audio thread: picks up new chains if available, without ever blocking.
    @inline(__always)
    func sync() {
        guard os_unfair_lock_trylock(lock) else { return }
        if dirty.pointee {
            activeNodes.update(from: pendingNodes, count: Self.maxPairs * Self.maxSlots)
            activeCounts.update(from: pendingCounts, count: Self.maxPairs)
            appliedGeneration.pointee = pendingGeneration.pointee
            dirty.pointee = false
        }
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread.
    @inline(__always)
    func hasChain(pair: Int) -> Bool {
        pair < Self.maxPairs && activeCounts[pair] > 0
    }

    /// Audio thread: runs the pair's chain in place on two channels (contiguous samples) – the
    /// shared engine calls this for every pair with its own chain.
    func processPair(pair: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard hasChain(pair: pair) else { return }
        var start = 0
        while start < frames {
            let n = min(Self.maxFrames, frames - start)
            scratchL.update(from: left + start, count: n)
            scratchR.update(from: right + start, count: n)
            processScratch(pair: pair, frames: n)
            (left + start).update(from: scratchL, count: n)
            (right + start).update(from: scratchR, count: n)
            start += n
        }
    }

    /// Audio thread: runs the pair's chain on the scratch buffers (`frames` ≤ `maxFrames`).
    @inline(__always)
    func processScratch(pair: Int, frames: Int) {
        guard pair < Self.maxPairs else { return }
        let base = pair * Self.maxSlots
        let seconds = Double(frames) / sampleRate.pointee
        let compensate = autoGain[pair]
        let smoothing = GainCompensation.smoothing(blockSeconds: seconds)
        if compensate {
            chainInPower[pair] = GainCompensation.average(
                chainInPower[pair], with: GainCompensation.meanSquare(scratchL, scratchR, count: frames), smoothing: smoothing)
        }

        for slot in 0..<activeCounts[pair] {
            activeNodes[base + slot]?._withUnsafeGuaranteedRef {
                $0.run(left: scratchL, right: scratchR, frames: frames, seconds: seconds)
            }
        }

        guard compensate else {
            // Off: start from scratch the next time it is switched on.
            autoGainCurrent[pair] = 1
            chainInPower[pair] = 0
            chainOutPower[pair] = 0
            return
        }
        chainOutPower[pair] = GainCompensation.average(
            chainOutPower[pair], with: GainCompensation.meanSquare(scratchL, scratchR, count: frames), smoothing: smoothing)

        // Follow the target slowly (≈ 1 s) and ramp within the block, so the gain never jumps.
        let start = autoGainCurrent[pair]
        var target = start
        if let correction = GainCompensation.correction(inputPower: chainInPower[pair], outputPower: chainOutPower[pair]) {
            let follow = Float(1 - exp(-seconds / 1.0))
            target = start + (Float(correction) - start) * follow
        }
        let step = (target - start) / Float(max(frames, 1))
        for f in 0..<frames {
            let g = start + step * Float(f + 1)
            scratchL[f] *= g
            scratchR[f] *= g
        }
        autoGainCurrent[pair] = target
    }
}
