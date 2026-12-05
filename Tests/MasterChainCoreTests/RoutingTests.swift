@testable import MasterChainCore
import XCTest

final class RoutingPresetTests: XCTestCase {
    func testPresetsAsTheMainMixsPoints() {
        XCTAssertEqual(RoutingPreset.stereoAllPairs.routes(onPair: 3), InputMix.RouteBit.straight)
        XCTAssertEqual(RoutingPreset.firstPairOnly.routes(onPair: 0), InputMix.RouteBit.straight)
        XCTAssertEqual(RoutingPreset.firstPairOnly.routes(onPair: 1), 0)
        XCTAssertEqual(RoutingPreset.monoAll.routes(onPair: 2), 0b1111)
        XCTAssertEqual(RoutingPreset.allOff.routes(onPair: 0), 0)
    }
}

final class RoutingStorageTests: XCTestCase {
    func testRoundTrip() {
        let routes: [ChannelSource] = [.left, .right, .mono, .off]
        XCTAssertEqual(RoutingStorage.decode(RoutingStorage.encode(routes), channelCount: 4), routes)
    }

    func testMissingSavedRoutingIsOff() {
        XCTAssertEqual(RoutingStorage.decode(nil, channelCount: 4), [.off, .off, .off, .off])
    }

    func testSavedRoutingIsPaddedWithOffWhenDeviceHasMoreChannels() {
        XCTAssertEqual(RoutingStorage.decode([1, 2], channelCount: 4), [.left, .right, .off, .off])
    }

    func testSavedRoutingIsTruncatedWhenDeviceHasFewerChannels() {
        XCTAssertEqual(RoutingStorage.decode([1, 2, 1, 2], channelCount: 2), [.left, .right])
    }

    func testInputsAreKept() {
        XCTAssertEqual(RoutingStorage.decode([64, 65, 1], channelCount: 3), [.input(0), .input(1), .left])
        XCTAssertEqual(RoutingStorage.encode([.input(3), .mono]), [67, 3])
        XCTAssertEqual(ChannelSource.input(2).inputIndex, 2)
        XCTAssertNil(ChannelSource.mono.inputIndex)
        XCTAssertEqual(ChannelSource.input(0).label, "In 1")
        XCTAssertNil(ChannelSource(rawValue: 10))
    }

    func testInvalidValuesBecomeOff() {
        XCTAssertEqual(RoutingStorage.decode([7, -1, 300, 3], channelCount: 4), [.off, .off, .off, .mono])
    }
}

final class LabelTests: XCTestCase {
    func testChannelSourceLabels() {
        XCTAssertEqual(ChannelSource.allCases.map(\.label), ["Off", "L", "R", "L+R"])
    }

    func testChannelDisplayName() {
        XCTAssertEqual(channelDisplayName(channel: 3, driverName: "Line Out 3"), "3: Line Out 3")
        XCTAssertEqual(channelDisplayName(channel: 2, driverName: nil), "Output 2")
        XCTAssertEqual(channelDisplayName(channel: 1, driverName: "   "), "Output 1")
        XCTAssertEqual(channelDisplayName(channel: 4, driverName: nil, fallback: { "Ausgang \($0)" }), "Ausgang 4")
    }

    func testDescribeOSStatus() {
        // 'nope' = 0x6E6F7065
        XCTAssertEqual(describeOSStatus(0x6E6F_7065), "OSStatus 1852797029, 'nope'")
        XCTAssertEqual(describeOSStatus(-50), "OSStatus -50")
    }
}
