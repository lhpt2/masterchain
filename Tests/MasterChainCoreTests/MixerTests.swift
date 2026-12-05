@testable import MasterChainCore
import XCTest

final class TapChannelIndexTests: XCTestCase {
    func testDeviceInputsComeBeforeTheTap() {
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 6, tapChannels: 2), 4)
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 2, tapChannels: 2), 0)
        XCTAssertEqual(Mixer.deviceInputCount(totalInputChannels: 0, tapChannels: 2), 0)
    }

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
