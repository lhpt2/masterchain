@testable import MasterChainCore
import XCTest

final class VolumeTests: XCTestCase {
    func testGainCurve() {
        XCTAssertEqual(Volume.gain(forLevel: 0), 0)
        XCTAssertEqual(Volume.gain(forLevel: 1), 1)
        XCTAssertEqual(Volume.gain(forLevel: 0.5), 0.25)
        XCTAssertEqual(Volume.gain(forLevel: -1), 0)
        XCTAssertEqual(Volume.gain(forLevel: 2), 1)
    }

    /// Output faders' dB: 40·log10 of the level (its gain is the square), 0 at the bottom.
    func testDecibelsOfLevel() {
        XCTAssertEqual(Volume.decibels(forLevel: 1), 0, accuracy: 1e-12)
        XCTAssertEqual(Volume.decibels(forLevel: 0.5), 40 * log10(0.5), accuracy: 1e-12)
        XCTAssertEqual(Volume.decibels(forLevel: 0), -60)
        XCTAssertEqual(Volume.decibels(forLevel: 1e-9), -60)
        XCTAssertEqual(Volume.level(forDecibels: -60), 0)
        XCTAssertEqual(Volume.level(forDecibels: 6), 1)
        for level in [0.05, 0.2, 0.5, 0.9, 1] { // above the bottom (0.05: -52 dB)
            XCTAssertEqual(Volume.level(forDecibels: Volume.decibels(forLevel: level)), level, accuracy: 1e-12)
        }
    }

    func testPairCountAndLabels() {
        XCTAssertEqual(Volume.pairCount(channelCount: 4), 2)
        XCTAssertEqual(Volume.pairCount(channelCount: 5), 3)
        XCTAssertEqual(Volume.pairCount(channelCount: 0), 0)
        XCTAssertEqual(Volume.pairLabel(pair: 0, channelCount: 4), "1/2")
        XCTAssertEqual(Volume.pairLabel(pair: 1, channelCount: 4), "3/4")
        XCTAssertEqual(Volume.pairLabel(pair: 2, channelCount: 5), "5")
    }

    func testChannelGainsPerPair() {
        let pairs = [PairVolume(level: 1), PairVolume(level: 0.5), PairVolume(level: 1, muted: true)]
        XCTAssertEqual(Volume.channelGains(pairs, channelCount: 6), [1, 1, 0.25, 0.25, 0, 0])
    }

    func testChannelGainsWithoutEntryAreFull() {
        XCTAssertEqual(Volume.channelGains([PairVolume(level: 0)], channelCount: 4), [0, 0, 1, 1])
    }

    func testVolumeUpOnlyChangesPairsFollowingKeys() {
        let pairs = [PairVolume(level: 0.5), PairVolume(level: 0.5, followsVolumeKeys: false)]
        let result = Volume.apply(.up, to: pairs)
        XCTAssertEqual(result[0].level, 0.5 + Volume.step, accuracy: 1e-9)
        XCTAssertEqual(result[1], pairs[1])
    }

    func testVolumeDownAndClamping() {
        XCTAssertEqual(Volume.apply(.down, to: [PairVolume(level: 0.03)])[0].level, 0)
        XCTAssertEqual(Volume.apply(.up, to: [PairVolume(level: 0.99)])[0].level, 1)
        XCTAssertEqual(Volume.apply(.down, to: [PairVolume(level: 0)])[0].level, 0)
    }

    func testFineSteps() {
        let result = Volume.apply(.up, fine: true, to: [PairVolume(level: 0.5)])
        XCTAssertEqual(result[0].level, 0.5 + Volume.fineStep, accuracy: 1e-9)
    }

    func testStepsSnapToGrid() {
        // 0.52 is between two steps; one step up lands on the next grid point (9/16), not at 0.52 + 1/16.
        let result = Volume.apply(.up, to: [PairVolume(level: 0.52)])
        XCTAssertEqual(result[0].level, 9.0 / 16, accuracy: 1e-9)
    }

    func testUpKeepsMuted() {
        // A muted output stays muted: only the mute key unmutes it.
        let result = Volume.apply(.up, to: [PairVolume(level: 0.5, muted: true)])
        XCTAssertTrue(result[0].muted)
        XCTAssertEqual(result[0].level, 9.0 / 16, accuracy: 1e-9)
    }

    func testMuteTogglesControlledPairs() {
        let pairs = [PairVolume(), PairVolume(muted: true), PairVolume(followsVolumeKeys: false)]
        let muted = Volume.apply(.mute, to: pairs)
        XCTAssertEqual(muted.map(\.muted), [true, true, false])
        let unmuted = Volume.apply(.mute, to: muted)
        XCTAssertEqual(unmuted.map(\.muted), [false, false, false])
    }

    func testNoControlledPairsChangesNothing() {
        let pairs = [PairVolume(level: 0.3, followsVolumeKeys: false)]
        XCTAssertEqual(Volume.apply(.up, to: pairs), pairs)
        XCTAssertNil(Volume.summary(pairs))
    }

    func testSummary() {
        let pairs = [PairVolume(level: 0.25, muted: true), PairVolume(level: 0.75),
                     PairVolume(level: 1, followsVolumeKeys: false)]
        let summary = Volume.summary(pairs)
        XCTAssertEqual(summary?.level, 0.75)
        XCTAssertEqual(summary?.muted, false)
        XCTAssertEqual(Volume.summary([PairVolume(muted: true)])?.muted, true)
    }

    func testStorageRoundTripAndResize() {
        let pairs = [PairVolume(level: 0.5, muted: true, followsVolumeKeys: false), PairVolume(level: 0.25)]
        let data = Volume.encode(pairs)
        XCTAssertEqual(Volume.decode(data, pairCount: 2), pairs)
        XCTAssertEqual(Volume.decode(data, pairCount: 1), [pairs[0]])
        XCTAssertEqual(Volume.decode(data, pairCount: 3), pairs + [PairVolume()])
        XCTAssertEqual(Volume.decode(nil, pairCount: 2), [PairVolume(), PairVolume()])
        XCTAssertEqual(Volume.decode(Data("garbage".utf8), pairCount: 1), [PairVolume()])
    }
}
