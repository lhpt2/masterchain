import XCTest
@testable import MasterChainCore

final class GraphicEQTests: XCTestCase {
    private let sampleRate = 48_000.0

    // The filters are the Rust foundation's (tested there, core/src/eq.rs); here the curve the
    // app draws from them.

    private func curve(_ profile: EQProfile, _ frequencies: [Double], sampleRate: Double = 48_000) -> [Double] {
        GraphicEQ.curve(profile, at: frequencies, sampleRate: sampleRate)
    }

    func testFlatIsZero() {
        XCTAssertTrue(curve(EQProfile(name: "x"), [20, 1000, 16000]).allSatisfy { abs($0) < 1e-9 })
    }

    func testGainAtTheBandCenterAndThePreamp() {
        var gains = Array(repeating: 0.0, count: GraphicEQ.bandCount)
        gains[5] = 12 // 1 kHz
        let response = curve(EQProfile(name: "x", gains: gains, preamp: -3), [1000, 20])
        XCTAssertEqual(response[0], 9, accuracy: 0.05)
        XCTAssertEqual(response[1], -3, accuracy: 0.2)
    }

    func testGainsAreClamped() {
        var gains = Array(repeating: 0.0, count: GraphicEQ.bandCount)
        gains[0] = 40
        XCTAssertEqual(curve(EQProfile(name: "x", gains: gains), [31])[0], 12, accuracy: 0.1)
    }

    func testHigherQIsNarrower() {
        var gains = Array(repeating: 0.0, count: GraphicEQ.bandCount)
        gains[5] = 12
        var wide = EQProfile(name: "w", gains: gains)
        wide.qs[5] = 0.5
        var narrow = EQProfile(name: "n", gains: gains)
        narrow.qs[5] = 6
        let f = 1000 * pow(2, 0.5)
        XCTAssertGreaterThan(curve(wide, [f])[0], 9)
        XCTAssertLessThan(curve(narrow, [f])[0], 3)
    }

    func testTopBandAtALowSampleRate() {
        var gains = Array(repeating: 0.0, count: GraphicEQ.bandCount)
        gains[9] = 6
        XCTAssertTrue(curve(EQProfile(name: "x", gains: gains), [1000, 10000, 15000], sampleRate: 32_000).allSatisfy(\.isFinite))
    }

    func testBandwidthInOctaves() {
        XCTAssertEqual(GraphicEQ.bandwidthInOctaves(q: 1.41), 1, accuracy: 0.01)
        XCTAssertEqual(GraphicEQ.bandwidthInOctaves(q: 0.667), 2, accuracy: 0.02)
    }

    func testDecibelsToGain() {
        XCTAssertEqual(GraphicEQ.decibelsToGain(0), 1)
        XCTAssertEqual(Double(GraphicEQ.decibelsToGain(-6)), 0.501, accuracy: 0.001)
    }

    func testCurvesHaveTenBandsInRange() {
        for curve in EQCurve.allCases {
            XCTAssertEqual(curve.gains.count, GraphicEQ.bandCount)
            XCTAssertTrue(curve.gains.allSatisfy { GraphicEQ.gainRange.contains($0) })
        }
    }
}

final class EQStorageTests: XCTestCase {
    func testProfilesRoundTrip() {
        let profiles = [EQProfile(name: "Sub", gains: EQCurve.bassBoost.gains, preamp: -3), EQProfile(name: "Flat")]
        XCTAssertEqual(EQStorage.decodeProfiles(EQStorage.encodeProfiles(profiles)), profiles)
    }

    func testProfilesWithWrongBandCountAreRepaired() {
        let broken = EQProfile(name: "Old", gains: [1, 2, 3])
        let decoded = EQStorage.decodeProfiles(EQStorage.encodeProfiles([broken]))
        XCTAssertEqual(decoded[0].gains, [1, 2, 3, 0, 0, 0, 0, 0, 0, 0])
    }

    func testProfilesSavedWithoutQGetDefaultQ() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","name":"Old","gains":[1,2,3,4,5,6,7,8,9,10],"preamp":-2}]"#
        let decoded = EQStorage.decodeProfiles(Data(json.utf8))
        XCTAssertEqual(decoded.first?.qs, GraphicEQ.defaultQs)
        XCTAssertEqual(decoded.first?.preamp, -2)
    }

    func testInvalidQsAreRepaired() {
        let profile = EQProfile(name: "x", qs: [0.01, 50])
        let decoded = EQStorage.decodeProfiles(EQStorage.encodeProfiles([profile]))
        XCTAssertEqual(decoded[0].qs.count, GraphicEQ.bandCount)
        XCTAssertEqual(decoded[0].qs[0], GraphicEQ.qRange.lowerBound)
        XCTAssertEqual(decoded[0].qs[1], GraphicEQ.qRange.upperBound)
    }

    func testGarbageGivesNoProfiles() {
        XCTAssertEqual(EQStorage.decodeProfiles(Data("x".utf8)), [])
        XCTAssertEqual(EQStorage.decodeProfiles(nil), [])
    }

    func testPresetSlidersRoundTrip() {
        var profile = EQProfile(name: "A", gains: [1, 2, 3, 4, 5, -1, -2, -3, -4, -5], preamp: -2.5)
        profile.qs[3] = 4
        let sliders = EQPresetSliders.sliders(of: profile)
        XCTAssertEqual(sliders.count, 21)
        var copy = EQProfile(name: "B")
        EQPresetSliders.apply(sliders, to: &copy)
        XCTAssertEqual(copy.gains, profile.gains)
        XCTAssertEqual(copy.qs, profile.qs)
        XCTAssertEqual(copy.preamp, -2.5)
        XCTAssertEqual(copy.name, "B")
    }

    func testPresetSlidersClampAndDefaultMissingValues() {
        var profile = EQProfile(name: "x", gains: Array(repeating: 6, count: GraphicEQ.bandCount), preamp: 3)
        EQPresetSliders.apply([0: 40, 10: 100], to: &profile)
        XCTAssertEqual(profile.gains[0], GraphicEQ.gainRange.upperBound)
        XCTAssertEqual(profile.gains[1], 0)
        XCTAssertEqual(profile.qs[0], GraphicEQ.qRange.upperBound)
        XCTAssertEqual(profile.qs[1], GraphicEQ.q)
        XCTAssertEqual(profile.preamp, 0)
    }
}
