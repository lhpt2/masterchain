import MasterChainCore
import MasterChainRust
import XCTest

/// The shared engine as the app uses it: channels where Core Audio has them, routing (with
/// inputs), the chains with gain staging, aux outputs, volume.
final class EngineTests: XCTestCase {
    private let frames = 480
    private let channels = 4

    /// Runs one cycle: an interleaved stereo tap (L = 0.5, R = -0.25), one mono device input
    /// (0.2), one interleaved output buffer with `channels` channels.
    private func run(_ engine: OpaquePointer) -> [[Float]] {
        let count = channels
        let tap = (0..<frames).flatMap { _ -> [Float] in [0.5, -0.25] }
        let mic = [Float](repeating: 0.2, count: frames)
        var output = [Float](repeating: 9, count: frames * count)
        tap.withUnsafeBufferPointer { t in
            mic.withUnsafeBufferPointer { m in
                output.withUnsafeMutableBufferPointer { o in
                    let left = McInput(data: t.baseAddress!, stride: 2, frames: frames)
                    let right = McInput(data: t.baseAddress! + 1, stride: 2, frames: frames)
                    var device = [McInput(data: m.baseAddress!, stride: 1, frames: frames)]
                    var outputs = (0..<count).map { McOutput(data: o.baseAddress! + $0, stride: count, frames: frames) }
                    mc_engine_process(engine, left, right, &device, device.count, nil, 0, &outputs, outputs.count, frames)
                }
            }
        }
        return (0..<count).map { c in (0..<frames).map { output[$0 * count + c] } }
    }

    func testRoutingWithInputsAndVolume() throws {
        let engine = try XCTUnwrap(mc_engine_new(channels, nil, nil))
        defer { mc_engine_free(engine) }
        let routes: [ChannelSource] = [.right, .mono, .input(0), .input(3)]
        mc_engine_set_routes(engine, routes.map(\.rawValue), routes.count)
        mc_engine_set_gains(engine, [1, 2, 0.5, 1] as [Float], channels)
        let out = run(engine)
        XCTAssertEqual(out[0][0], -0.25, accuracy: 1e-6)
        XCTAssertEqual(out[1][0], 0.25, accuracy: 1e-6) // (0.5 - 0.25) / 2 × 2
        XCTAssertEqual(out[2][0], 0.1, accuracy: 1e-6)
        XCTAssertEqual(out[3][0], 0) // no such input
    }

    func testChannelsBeyondTheEngineAreSilent() throws {
        let engine = try XCTUnwrap(mc_engine_new(2, nil, nil))
        defer { mc_engine_free(engine) }
        mc_engine_set_routes(engine, [ChannelSource.left.rawValue, ChannelSource.left.rawValue], 2)
        let out = run(engine)
        XCTAssertEqual(out[1][0], 0.5, accuracy: 1e-6)
        XCTAssertEqual(out[3], [Float](repeating: 0, count: frames))
    }

    func testInputMixOfTheDeviceInputAsRoutingSourceAndOnAPair() throws {
        let engine = try XCTUnwrap(mc_engine_new(channels, nil, nil))
        defer { mc_engine_free(engine) }
        // Mix 1: input 1 (0.2), panned fully left, at 0.5; also added to pair 3/4.
        let mix = InputMix(name: "Talk", sources: [MixSource(kind: .input(channel: 0), pan: -1)], volumeDB: -6.0206, outputPairs: [1])
        let inputs = [McSourceInput(kind: 2, index: 0)]
        mc_engine_set_sources(engine, inputs, inputs.count)
        let sources = mix.sources.map { source -> McMixSource in
            let gains = source.channelGains
            return McMixSource(source: 0, gain_left: gains.left, gain_right: gains.right)
        }
        mc_engine_set_mix(engine, 0, true, mix.gain, mix.outputPairMask, sources, sources.count)
        let routes: [ChannelSource] = [.mix(0, right: false), .mix(0, right: true), .off, .off]
        mc_engine_set_routes(engine, routes.map(\.rawValue), routes.count)
        let out = run(engine)
        XCTAssertEqual(out[0][0], 0.1, accuracy: 1e-4)
        XCTAssertEqual(out[1][0], 0, accuracy: 1e-6)
        XCTAssertEqual(out[2][0], 0.1, accuracy: 1e-4) // added to 3/4
        XCTAssertEqual(out[3][0], 0, accuracy: 1e-6)
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_mix_meters(engine, 0, &left, &right)
        XCTAssertEqual(left, 0.1, accuracy: 1e-4)
    }

    func testChainWithEQStageAndAuxOutput() throws {
        let engine = try XCTUnwrap(mc_engine_new(channels, nil, nil))
        defer { mc_engine_free(engine) }
        mc_engine_set_routes(engine, [ChannelSource.left.rawValue, ChannelSource.right.rawValue, 0, 0], channels)
        mc_engine_set_follows(engine, [-1, 0] as [Int16], 2) // 3/4 follows 1/2
        mc_engine_set_sample_rate(engine, 48_000)
        let eq = try XCTUnwrap(mc_eq_new(nil, nil, 0, 48_000)) // flat
        let stage = try XCTUnwrap(mc_stage_new(-6, 0))
        defer { mc_stage_free(stage) }
        let chains = try XCTUnwrap(mc_chains_new(2))
        mc_chains_add_eq(chains, 0, eq, stage)
        mc_engine_set_chains(engine, chains)
        mc_eq_free(eq) // the chain keeps it
        let out = run(engine)
        let gain = GraphicEQ.decibelsToGain(-6)
        XCTAssertEqual(out[0][0], 0.5 * gain, accuracy: 1e-5)
        XCTAssertEqual(out[2][0], 0.5 * gain, accuracy: 1e-5) // the aux output, after the chain
        XCTAssertEqual(mc_stage_input_peak(stage), 0.5 * gain, accuracy: 1e-5)
    }
}

/// The shared EQ filters as the EQ's curve (`GraphicEQ`, which the app draws) says.
final class EQTests: XCTestCase {
    func testGainAtTheBandCentersMatchesTheCurve() throws {
        let sampleRate = 48_000.0
        let gains: [Double] = [6, -6, 3, 0, 0, 9, 0, -9, 0, 0]
        let qs = GraphicEQ.defaultQs
        let eq = try XCTUnwrap(mc_eq_new(gains, qs, 0, sampleRate))
        defer { mc_eq_free(eq) }
        let sections = GraphicEQ.sections(gains: gains, qs: qs, sampleRate: sampleRate)
        for frequency in [63.0, 1000, 4000] {
            let n = Int(sampleRate) // 1 s: settled in the second half
            var left = (0..<n).map { Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
            var right = left
            mc_eq_process(eq, &left, &right, n)
            // The amplitude from the RMS (sampled peaks miss the crest at high frequencies).
            let settled = left[(n / 2)...]
            let rms = sqrt(settled.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(settled.count))
            let expected = GraphicEQ.magnitudeDB(sections, at: frequency, sampleRate: sampleRate)
            XCTAssertEqual(20 * log10(rms * 2.0.squareRoot()), expected, accuracy: 0.05, "\(frequency) Hz")
        }
    }

    func testFlatPassesThroughAndThePreampApplies() throws {
        let eq = try XCTUnwrap(mc_eq_new(nil, nil, -6, 48_000))
        defer { mc_eq_free(eq) }
        var left: [Float] = [1, 0.5, -1]
        var right = left
        mc_eq_process(eq, &left, &right, 3)
        XCTAssertEqual(left[0], GraphicEQ.decibelsToGain(-6), accuracy: 1e-6)
    }

    func testVersion() {
        XCTAssertFalse(String(cString: mc_version()).isEmpty)
    }
}
