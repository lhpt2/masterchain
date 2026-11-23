import XCTest
@testable import MasterChainCore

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

    func testMultichannelTapUsesItsFirstTwoChannels() {
        // Interface with 2 inputs + 4-channel tap of the output stream → L/R = channels 2 and 3.
        let idx = Mixer.tapChannelIndices(totalInputChannels: 6, tapChannels: 4)
        XCTAssertEqual(idx?.left, 2)
        XCTAssertEqual(idx?.right, 3)
        // Tap only, 4 channels.
        let only = Mixer.tapChannelIndices(totalInputChannels: 4, tapChannels: 4)
        XCTAssertEqual(only?.left, 0)
        XCTAssertEqual(only?.right, 1)
    }

    func testMonoTapFeedsBothSides() {
        let idx = Mixer.tapChannelIndices(totalInputChannels: 3, tapChannels: 1)
        XCTAssertEqual(idx?.left, 2)
        XCTAssertEqual(idx?.right, 2)
    }

    func testTapChannelCountLargerThanInputIsClamped() {
        let idx = Mixer.tapChannelIndices(totalInputChannels: 2, tapChannels: 8)
        XCTAssertEqual(idx?.left, 0)
        XCTAssertEqual(idx?.right, 1)
    }

    func testTapComesAfterDeviceInputs() {
        // Interface with 4 inputs + stereo tap → tap = channels 4 and 5.
        let idx = Mixer.tapChannelIndices(totalInputChannels: 6)
        XCTAssertEqual(idx?.left, 4)
        XCTAssertEqual(idx?.right, 5)
    }
}

final class MixerRenderTests: XCTestCase {
    /// Interleaved stereo input: L = 1, 2, 3 …, R = -1, -2, -3 …
    private let frames = 4
    private lazy var stereoInput: [Float] = (0..<frames).flatMap { f in [Float(f + 1), -Float(f + 1)] }

    /// Renders into an interleaved buffer and returns it.
    private func render(channels: Int,
                        routes: [ChannelSource],
                        gain: Float = 1,
                        gains: [Float]? = nil,
                        inputFrames: Int? = nil,
                        outputFrames: Int? = nil,
                        firstChannel: Int = 0,
                        deviceInputs: [[Float]] = [],
                        prefill: Float = 99) -> [Float] {
        let outFrames = outputFrames ?? frames
        var output = [Float](repeating: prefill, count: outFrames * channels)
        let raw = routes.map(\.rawValue)
        let channelGains = gains ?? Array(repeating: gain, count: raw.count)
        let input = stereoInput
        // The device's input channels, at fixed addresses while rendering.
        let pinned = deviceInputs.map { values -> UnsafeMutablePointer<Float> in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: max(values.count, 1))
            pointer.initialize(from: values, count: values.count)
            return pointer
        }
        defer { pinned.forEach { $0.deallocate() } }
        input.withUnsafeBufferPointer { inBuf in
            let base = inBuf.baseAddress!
            let left = SourceChannel(data: base, stride: 2, frames: inputFrames ?? frames)
            let right = SourceChannel(data: base + 1, stride: 2, frames: inputFrames ?? frames)
            raw.withUnsafeBufferPointer { routeBuf in
                channelGains.withUnsafeBufferPointer { gainBuf in
                    output.withUnsafeMutableBufferPointer { outBuf in
                        Mixer.render(output: outBuf.baseAddress!, channels: channels, frames: outFrames,
                                     firstChannel: firstChannel, left: left, right: right,
                                     routes: routeBuf.baseAddress!, gains: gainBuf.baseAddress!,
                                     routeCount: raw.count,
                                     input: { index in
                                         guard index < deviceInputs.count else { return nil }
                                         return SourceChannel(data: pinned[index], stride: 1, frames: deviceInputs[index].count)
                                     })
                    }
                }
            }
        }
        return output
    }

    /// Channel `c` of an interleaved buffer.
    private func channel(_ buffer: [Float], _ c: Int, of channels: Int) -> [Float] {
        stride(from: c, to: buffer.count, by: channels).map { buffer[$0] }
    }

    func testInputChannelsPlayMono() {
        let mic: [Float] = [0.5, 0.25, 0, -0.5]
        let out = render(channels: 4, routes: [.left, .right, .input(0), .input(0)], gain: 2, deviceInputs: [mic])
        XCTAssertEqual(channel(out, 0, of: 4), [2, 4, 6, 8])
        XCTAssertEqual(channel(out, 2, of: 4), [1, 0.5, 0, -1])
        XCTAssertEqual(channel(out, 3, of: 4), [1, 0.5, 0, -1])
    }

    func testMissingInputGivesSilence() {
        let out = render(channels: 2, routes: [.input(5), .left])
        XCTAssertEqual(channel(out, 0, of: 2), [0, 0, 0, 0])
        XCTAssertEqual(channel(out, 1, of: 2), [1, 2, 3, 4])
    }

    func testDeviceInputsComeBeforeTheTap() {
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 6, tapChannels: 2), 4)
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 2, tapChannels: 2), 0)
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 0, tapChannels: 2), 0)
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
                                     routes: rt.baseAddress!, gains: [Float(1)], routeCount: 1)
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

    func testPerChannelGains() {
        let out = render(channels: 4, routes: [.left, .right, .left, .right], gains: [1, 1, 0.25, 0])
        XCTAssertEqual(channel(out, 0, of: 4), [1, 2, 3, 4])
        XCTAssertEqual(channel(out, 2, of: 4), [0.25, 0.5, 0.75, 1])
        XCTAssertEqual(channel(out, 3, of: 4), [0, 0, 0, 0])
    }

    func testChannelsBeyondRouteCountAreSilent() {
        let out = render(channels: 4, routes: [.left, .right])
        XCTAssertEqual(channel(out, 2, of: 4), [0, 0, 0, 0])
        XCTAssertEqual(channel(out, 3, of: 4), [0, 0, 0, 0])
    }

    func testFirstChannelOffsetForSecondOutputBuffer() {
        // Device with two stereo streams: this buffer holds global channels 3/4 (index 2, 3).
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
                             left: nil, right: nil, routes: rt.baseAddress!, gains: [Float(1), 1], routeCount: 2)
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
                             left: nil, right: nil, routes: rt.baseAddress!, gains: [Float(1), 1], routeCount: 2)
                Mixer.render(output: ob.baseAddress!, channels: 0, frames: 1, firstChannel: 0,
                             left: nil, right: nil, routes: rt.baseAddress!, gains: [Float(1), 1], routeCount: 2)
            }
        }
        XCTAssertEqual(out, [7, 7])
    }
}
