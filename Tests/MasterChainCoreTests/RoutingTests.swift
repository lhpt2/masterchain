import XCTest
@testable import MasterChainCore

final class RoutingPresetTests: XCTestCase {
    func testStereoAllPairsOnFourChannels() {
        XCTAssertEqual(RoutingPreset.stereoAllPairs.routes(channelCount: 4), [.left, .right, .left, .right])
    }

    func testStereoAllPairsOddChannelCount() {
        XCTAssertEqual(RoutingPreset.stereoAllPairs.routes(channelCount: 5), [.left, .right, .left, .right, .left])
    }

    func testFirstPairOnly() {
        XCTAssertEqual(RoutingPreset.firstPairOnly.routes(channelCount: 4), [.left, .right, .off, .off])
    }

    func testMonoAllAndAllOff() {
        XCTAssertEqual(RoutingPreset.monoAll.routes(channelCount: 3), [.mono, .mono, .mono])
        XCTAssertEqual(RoutingPreset.allOff.routes(channelCount: 2), [.off, .off])
    }

    func testPresetsHandleZeroAndNegativeCounts() {
        for preset in RoutingPreset.allCases {
            XCTAssertEqual(preset.routes(channelCount: 0), [])
            XCTAssertEqual(preset.routes(channelCount: -3), [])
        }
    }
}

final class RoutingStorageTests: XCTestCase {
    func testRoundTrip() {
        let routes: [ChannelSource] = [.left, .right, .mono, .off]
        XCTAssertEqual(RoutingStorage.decode(RoutingStorage.encode(routes), channelCount: 4), routes)
    }

    func testMissingSavedRoutingFallsBackToStereoAllPairs() {
        XCTAssertEqual(RoutingStorage.decode(nil, channelCount: 4), [.left, .right, .left, .right])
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
