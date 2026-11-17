import XCTest
@testable import MultiStereoCore

final class TapChannelIndexTests: XCTestCase {
    func testNoInput() {
        XCTAssertNil(Mixer.tapChannelIndices(totalInputChannels: 0))
    }

    func testMonoInputFeedsBothSides() {
        let idx = Mixer.tapChannelIndices(totalInputChannels: 1)
        XCTAssertEqual(idx?.left, 0)
        XCTAssertEqual(idx?.right, 0)
    }

    func testTapOnly() {
        let idx = Mixer.tapChannelIndices(totalInputChannels: 2)
        XCTAssertEqual(idx?.left, 0)
        XCTAssertEqual(idx?.right, 1)
    }

    func testTapComesAfterDeviceInputs() {
        // Soundkarte mit 4 Eingängen + Stereo-Tap → Tap = Kanäle 4 und 5.
        let idx = Mixer.tapChannelIndices(totalInputChannels: 6)
        XCTAssertEqual(idx?.left, 4)
        XCTAssertEqual(idx?.right, 5)
    }
}

final class MixerRenderTests: XCTestCase {
    /// Interleavter Stereo-Eingang: L = 1, 2, 3 …, R = -1, -2, -3 …
    private let frames = 4
    private lazy var stereoInput: [Float] = (0..<frames).flatMap { f in [Float(f + 1), -Float(f + 1)] }

    /// Rendert in einen interleavten Buffer und gibt ihn zurück.
    private func render(channels: Int,
                        routes: [ChannelSource],
                        gain: Float = 1,
                        inputFrames: Int? = nil,
                        outputFrames: Int? = nil,
                        firstChannel: Int = 0,
                        prefill: Float = 99) -> [Float] {
        let outFrames = outputFrames ?? frames
        var output = [Float](repeating: prefill, count: outFrames * channels)
        let raw = routes.map(\.rawValue)
        let input = stereoInput
        input.withUnsafeBufferPointer { inBuf in
            let base = inBuf.baseAddress!
            let left = SourceChannel(data: base, stride: 2, frames: inputFrames ?? frames)
            let right = SourceChannel(data: base + 1, stride: 2, frames: inputFrames ?? frames)
            raw.withUnsafeBufferPointer { routeBuf in
                output.withUnsafeMutableBufferPointer { outBuf in
                    Mixer.render(output: outBuf.baseAddress!, channels: channels, frames: outFrames,
                                 firstChannel: firstChannel, left: left, right: right, gain: gain,
                                 routes: routeBuf.baseAddress!,
                                 routeCount: raw.count)
                }
            }
        }
        return output
    }

    /// Kanal `c` aus einem interleavten Buffer.
    private func channel(_ buffer: [Float], _ c: Int, of channels: Int) -> [Float] {
        stride(from: c, to: buffer.count, by: channels).map { buffer[$0] }
    }

    func testStereoDuplicatedOnFourChannels() {
        let out = render(channels: 4, routes: [.left, .right, .left, .right])
        XCTAssertEqual(channel(out, 0, of: 4), [1, 2, 3, 4])
        XCTAssertEqual(channel(out, 1, of: 4), [-1, -2, -3, -4])
        XCTAssertEqual(channel(out, 2, of: 4), [1, 2, 3, 4])
        XCTAssertEqual(channel(out, 3, of: 4), [-1, -2, -3, -4])
    }

    func testOffChannelsAreSilencedEvenIfBufferHadGarbage() {
        let out = render(channels: 4, routes: [.left, .right, .off, .off], prefill: 42)
        XCTAssertEqual(channel(out, 2, of: 4), [0, 0, 0, 0])
        XCTAssertEqual(channel(out, 3, of: 4), [0, 0, 0, 0])
    }

    func testSwappedChannels() {
        let out = render(channels: 2, routes: [.right, .left])
        XCTAssertEqual(channel(out, 0, of: 2), [-1, -2, -3, -4])
        XCTAssertEqual(channel(out, 1, of: 2), [1, 2, 3, 4])
    }

    func testMonoIsHalfSumOfLeftAndRight() {
        // L = f, R = -f → (L + R) / 2 = 0.
        let out = render(channels: 1, routes: [.mono])
        XCTAssertEqual(out, [0, 0, 0, 0])
    }

    func testMonoWithCorrelatedSignalKeepsLevel() {
        var out = [Float](repeating: 99, count: 2)
        let l: [Float] = [0.5, 1.0]
        let r: [Float] = [0.5, 1.0]
        let routes: [UInt8] = [ChannelSource.mono.rawValue]
        l.withUnsafeBufferPointer { lb in
            r.withUnsafeBufferPointer { rb in
                routes.withUnsafeBufferPointer { rt in
                    out.withUnsafeMutableBufferPointer { ob in
                        Mixer.render(output: ob.baseAddress!, channels: 1, frames: 2, firstChannel: 0,
                                     left: SourceChannel(data: lb.baseAddress!, stride: 1, frames: 2),
                                     right: SourceChannel(data: rb.baseAddress!, stride: 1, frames: 2),
                                     gain: 1, routes: rt.baseAddress!, routeCount: 1)
                    }
                }
            }
        }
        XCTAssertEqual(out, [0.5, 1.0])
    }

    func testGainIsApplied() {
        let out = render(channels: 2, routes: [.left, .right], gain: 0.5)
        XCTAssertEqual(channel(out, 0, of: 2), [0.5, 1, 1.5, 2])
        XCTAssertEqual(channel(out, 1, of: 2), [-0.5, -1, -1.5, -2])
    }

    func testChannelsBeyondRouteCountAreSilent() {
        let out = render(channels: 4, routes: [.left, .right])
        XCTAssertEqual(channel(out, 2, of: 4), [0, 0, 0, 0])
        XCTAssertEqual(channel(out, 3, of: 4), [0, 0, 0, 0])
    }

    func testFirstChannelOffsetForSecondOutputBuffer() {
        // Gerät mit zwei Stereo-Streams: dieser Buffer enthält die globalen Kanäle 3/4 (Index 2, 3).
        let out = render(channels: 2, routes: [.off, .off, .right, .mono], firstChannel: 2)
        XCTAssertEqual(channel(out, 0, of: 2), [-1, -2, -3, -4])
        XCTAssertEqual(channel(out, 1, of: 2), [0, 0, 0, 0])
    }

    func testShortInputIsPaddedWithSilence() {
        let out = render(channels: 2, routes: [.left, .right], inputFrames: 2)
        XCTAssertEqual(channel(out, 0, of: 2), [1, 2, 0, 0])
        XCTAssertEqual(channel(out, 1, of: 2), [-1, -2, 0, 0])
    }

    func testMissingSourceGivesSilence() {
        var out = [Float](repeating: 99, count: 4)
        let routes: [UInt8] = [ChannelSource.left.rawValue, ChannelSource.mono.rawValue]
        routes.withUnsafeBufferPointer { rt in
            out.withUnsafeMutableBufferPointer { ob in
                Mixer.render(output: ob.baseAddress!, channels: 2, frames: 2, firstChannel: 0,
                             left: nil, right: nil, gain: 1, routes: rt.baseAddress!, routeCount: 2)
            }
        }
        XCTAssertEqual(out, [0, 0, 0, 0])
    }

    func testZeroFramesOrChannelsDoesNotTouchBuffer() {
        var out: [Float] = [7, 7]
        let routes: [UInt8] = [ChannelSource.left.rawValue, ChannelSource.right.rawValue]
        routes.withUnsafeBufferPointer { rt in
            out.withUnsafeMutableBufferPointer { ob in
                Mixer.render(output: ob.baseAddress!, channels: 2, frames: 0, firstChannel: 0,
                             left: nil, right: nil, gain: 1, routes: rt.baseAddress!, routeCount: 2)
                Mixer.render(output: ob.baseAddress!, channels: 0, frames: 1, firstChannel: 0,
                             left: nil, right: nil, gain: 1, routes: rt.baseAddress!, routeCount: 2)
            }
        }
        XCTAssertEqual(out, [7, 7])
    }
}
