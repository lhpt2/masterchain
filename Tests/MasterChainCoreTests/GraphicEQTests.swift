import XCTest
@testable import MasterChainCore

final class GraphicEQTests: XCTestCase {
    private let sampleRate = 48_000.0

    func testZeroGainIsIdentity() {
        XCTAssertEqual(GraphicEQ.peaking(frequency: 1000, gainDB: 0, sampleRate: sampleRate), .identity)
        XCTAssertTrue(GraphicEQ.sections(gains: [], sampleRate: sampleRate).allSatisfy { $0 == .identity })
    }

    func testPeakingGainAtCenterFrequency() {
        for gain in [-12.0, -6, 3, 12] {
            let filter = GraphicEQ.peaking(frequency: 1000, gainDB: gain, sampleRate: sampleRate)
            XCTAssertEqual(filter.magnitudeDB(at: 1000, sampleRate: sampleRate), gain, accuracy: 0.01)
        }
    }

    func testPeakingLeavesDistantFrequenciesAlone() {
        let filter = GraphicEQ.peaking(frequency: 1000, gainDB: 12, sampleRate: sampleRate)
        XCTAssertEqual(filter.magnitudeDB(at: 20, sampleRate: sampleRate), 0, accuracy: 0.2)
        XCTAssertEqual(filter.magnitudeDB(at: 16000, sampleRate: sampleRate), 0, accuracy: 0.5)
    }

    func testGainsAreClamped() {
        let clamped = GraphicEQ.sections(gains: [40], sampleRate: sampleRate)
        XCTAssertEqual(clamped[0].magnitudeDB(at: 31, sampleRate: sampleRate), 12, accuracy: 0.05)
    }

    func testTopBandIsStableAtLowSampleRates() {
        // 16 kHz is Nyquist at 32 kHz; the filter must still be valid.
        let filter = GraphicEQ.peaking(frequency: 16000, gainDB: 6, sampleRate: 32_000)
        XCTAssertTrue([filter.b0, filter.b1, filter.b2, filter.a1, filter.a2].allSatisfy(\.isFinite))
        // Poles inside the unit circle: |a2| < 1 and |a1| < 1 + a2.
        XCTAssertLessThan(abs(filter.a2), 1)
        XCTAssertLessThan(abs(filter.a1), 1 + filter.a2)
    }

    func testOverallResponseOfFlatAndBoostedCurves() {
        let flat = GraphicEQ.sections(gains: EQCurve.flat.gains, sampleRate: sampleRate)
        XCTAssertEqual(GraphicEQ.magnitudeDB(flat, at: 1000, sampleRate: sampleRate), 0, accuracy: 1e-9)

        let bass = GraphicEQ.sections(gains: EQCurve.bassBoost.gains, sampleRate: sampleRate)
        XCTAssertGreaterThan(GraphicEQ.magnitudeDB(bass, at: 40, sampleRate: sampleRate), 5)
        XCTAssertEqual(GraphicEQ.magnitudeDB(bass, at: 8000, sampleRate: sampleRate), 0, accuracy: 0.3)
    }

    /// Filters a sine wave and returns its amplitude after the filter has settled.
    private func filteredAmplitude(frequency: Double, gains: [Double], preamp: Float = 1, stride: Int = 1) -> Double {
        let frames = 9600
        var buffer = [Float](repeating: 0, count: frames * stride)
        for f in 0..<frames {
            buffer[f * stride] = Float(sin(2 * Double.pi * frequency * Double(f) / sampleRate))
        }
        let sections = GraphicEQ.sections(gains: gains, sampleRate: sampleRate)
        var state = [BiquadState](repeating: BiquadState(), count: sections.count)
        buffer.withUnsafeMutableBufferPointer { b in
            sections.withUnsafeBufferPointer { s in
                state.withUnsafeMutableBufferPointer { st in
                    GraphicEQ.process(b.baseAddress!, stride: stride, frames: frames,
                                      sections: s.baseAddress!, state: st.baseAddress!,
                                      count: s.count, preamp: preamp)
                }
            }
        }
        // Peak of the second half (filter settled).
        return (frames / 2..<frames).map { Double(abs(buffer[$0 * stride])) }.max() ?? 0
    }

    func testProcessingBoostsTheBand() {
        var gains = EQCurve.flat.gains
        gains[5] = 6 // 1 kHz
        XCTAssertEqual(filteredAmplitude(frequency: 1000, gains: gains), pow(10, 6.0 / 20), accuracy: 0.02)
        XCTAssertEqual(filteredAmplitude(frequency: 100, gains: gains), 1, accuracy: 0.03)
    }

    func testFlatProcessingOnlyAppliesPreamp() {
        XCTAssertEqual(filteredAmplitude(frequency: 440, gains: EQCurve.flat.gains, preamp: 0.5), 0.5, accuracy: 0.001)
    }

    func testProcessingRespectsStride() {
        var gains = EQCurve.flat.gains
        gains[5] = -6
        XCTAssertEqual(filteredAmplitude(frequency: 1000, gains: gains, stride: 4), pow(10, -6.0 / 20), accuracy: 0.02)
    }

    func testHigherQIsNarrower() {
        // Half an octave above 1 kHz, a narrow filter has much less effect than a wide one.
        let wide = GraphicEQ.peaking(frequency: 1000, gainDB: 12, q: 0.5, sampleRate: sampleRate)
        let narrow = GraphicEQ.peaking(frequency: 1000, gainDB: 12, q: 6, sampleRate: sampleRate)
        let f = 1000 * pow(2, 0.5)
        XCTAssertGreaterThan(wide.magnitudeDB(at: f, sampleRate: sampleRate), 9)
        XCTAssertLessThan(narrow.magnitudeDB(at: f, sampleRate: sampleRate), 3)
        // Both still reach the full gain at the center.
        XCTAssertEqual(narrow.magnitudeDB(at: 1000, sampleRate: sampleRate), 12, accuracy: 0.01)
    }

    func testSectionsUseQPerBandAndClampIt() {
        var qs = GraphicEQ.defaultQs
        qs[5] = 100 // clamped to 8
        let gains = [0, 0, 0, 0, 0, 12, 0, 0, 0, 0.0]
        let sections = GraphicEQ.sections(gains: gains, qs: qs, sampleRate: sampleRate)
        let expected = GraphicEQ.peaking(frequency: 1000, gainDB: 12, q: 8, sampleRate: sampleRate)
        XCTAssertEqual(sections[5], expected)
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

    func testAssignments() {
        let a = UUID(), b = UUID(), deleted = UUID()
        let saved = EQStorage.encodeAssignments([a, nil, deleted, b])
        let decoded = EQStorage.decodeAssignments(saved, pairCount: 5, validIDs: [a, b])
        XCTAssertEqual(decoded, [a, nil, nil, b, nil])
        XCTAssertEqual(EQStorage.decodeAssignments(nil, pairCount: 2, validIDs: [a]), [nil, nil])
    }

    func testIsFlat() {
        XCTAssertTrue(EQProfile(name: "x").isFlat)
        XCTAssertFalse(EQProfile(name: "x", preamp: -1).isFlat)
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
