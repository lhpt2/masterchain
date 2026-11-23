import MasterChainCore
import MasterChainRust
import XCTest

/// The shared engine (Rust) against the Swift mixer it replaces: same routing and volume, same
/// output – for interleaved buffers, inputs, and channels beyond the engine's.
final class EngineComparisonTests: XCTestCase {
    private let frames = 512
    private let channels = 6

    private func tap() -> [Float] {
        (0..<frames).flatMap { f -> [Float] in
            let t = Float(f)
            return [0.5 * sin(t * 0.03), 0.4 * sin(t * 0.07 + 1)]
        }
    }

    private func mic() -> [Float] { (0..<frames).map { 0.3 * sin(Float($0) * 0.11) } }

    /// Swift: Mixer.render (routing at the given gains), as the app did it.
    private func swiftOutput(routes: [ChannelSource], gains: [Float]) -> [Float] {
        let stereo = tap()
        let input = mic()
        var output = [Float](repeating: 9, count: frames * channels)
        stereo.withUnsafeBufferPointer { t in
            input.withUnsafeBufferPointer { m in
                let left = SourceChannel(data: t.baseAddress!, stride: 2, frames: frames)
                let right = SourceChannel(data: t.baseAddress! + 1, stride: 2, frames: frames)
                let raw = routes.map(\.rawValue)
                raw.withUnsafeBufferPointer { r in
                    gains.withUnsafeBufferPointer { g in
                        output.withUnsafeMutableBufferPointer { o in
                            Mixer.render(output: o.baseAddress!, channels: channels, frames: frames, firstChannel: 0,
                                         left: left, right: right, routes: r.baseAddress!, gains: g.baseAddress!,
                                         routeCount: raw.count,
                                         input: { $0 == 0 ? SourceChannel(data: m.baseAddress!, stride: 1, frames: frames) : nil })
                        }
                    }
                }
            }
        }
        return output
    }

    /// Rust: the shared engine, without chains or aux outputs.
    private func rustOutput(routes: [ChannelSource], gains: [Float], engineChannels: Int) -> [Float] {
        let engine = mc_engine_new(engineChannels, nil, nil)
        defer { mc_engine_free(engine) }
        let raw = routes.map(\.rawValue)
        mc_engine_set_routes(engine, raw, raw.count)
        mc_engine_set_gains(engine, gains, gains.count)
        let stereo = tap()
        let input = mic()
        var output = [Float](repeating: 9, count: frames * channels)
        stereo.withUnsafeBufferPointer { t in
            input.withUnsafeBufferPointer { m in
                output.withUnsafeMutableBufferPointer { o in
                    let left = McInput(data: t.baseAddress!, stride: 2, frames: frames)
                    let right = McInput(data: t.baseAddress! + 1, stride: 2, frames: frames)
                    var device = [McInput(data: m.baseAddress!, stride: 1, frames: frames)]
                    var outputs = (0..<channels).map { McOutput(data: o.baseAddress! + $0, stride: channels, frames: frames) }
                    mc_engine_process(engine, left, right, &device, device.count, &outputs, outputs.count, frames)
                }
            }
        }
        return output
    }

    private func assertSame(_ a: [Float], _ b: [Float], _ message: String) {
        let worst = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(worst, 1e-6, "\(message): largest difference \(worst)")
    }

    func testSameRoutingAndVolume() {
        let routes: [ChannelSource] = [.left, .right, .mono, .input(0), .right, .off]
        let gains: [Float] = [1, 0.5, 0.25, 1, 2, 1]
        assertSame(rustOutput(routes: routes, gains: gains, engineChannels: channels),
                   swiftOutput(routes: routes, gains: gains), "all sources")
    }

    func testMissingInputsAndChannelsBeyondTheEngineAreSilent() {
        let routes: [ChannelSource] = [.input(3), .left, .left, .left, .left, .left]
        let gains = [Float](repeating: 1, count: channels)
        // The engine has 4 channels: 5 and 6 are silenced, like channels without a route.
        var expected = swiftOutput(routes: Array(routes.prefix(4)) + [.off, .off], gains: gains)
        expected = expected.enumerated().map { $0.offset % channels == 0 ? 0 : $0.element } // no input 4
        assertSame(rustOutput(routes: routes, gains: gains, engineChannels: 4), expected, "silent channels")
    }
}
