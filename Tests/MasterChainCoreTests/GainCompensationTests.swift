import XCTest
@testable import MasterChainCore

final class GainCompensationTests: XCTestCase {
    func testMeanSquare() {
        let l: [Float] = [1, -1, 1, -1]
        let r: [Float] = [0, 0, 0, 0]
        XCTAssertEqual(GainCompensation.meanSquare(l, r, count: 4), 0.5, accuracy: 1e-12)
        XCTAssertEqual(GainCompensation.meanSquare(l, r, count: 0), 0)
    }

    func testCorrectionMatchesLoudness() throws {
        // The effect made it 6 dB louder (power × 4): correction halves the amplitude.
        let gain = try XCTUnwrap(GainCompensation.correction(inputPower: 0.01, outputPower: 0.04))
        XCTAssertEqual(gain, 0.5, accuracy: 1e-12)
        let db = try XCTUnwrap(GainCompensation.correctionDB(inputPower: 0.01, outputPower: 0.04))
        XCTAssertEqual(db, -6.02, accuracy: 0.01)
    }

    func testCorrectionIsLimited() throws {
        let gain = try XCTUnwrap(GainCompensation.correction(inputPower: 0.1, outputPower: 1e-8))
        XCTAssertEqual(20 * log10(gain), GainCompensation.maxCorrectionDB, accuracy: 1e-9)
    }

    func testNoCorrectionOnSilence() {
        XCTAssertNil(GainCompensation.correction(inputPower: 1e-9, outputPower: 0.01))
        XCTAssertNil(GainCompensation.correction(inputPower: 0.01, outputPower: 0))
    }

    func testAveraging() {
        let a = GainCompensation.smoothing(blockSeconds: 3, averagingSeconds: 3)
        XCTAssertEqual(a, exp(-1), accuracy: 1e-12)
        XCTAssertEqual(GainCompensation.average(1, with: 0, smoothing: a), exp(-1), accuracy: 1e-12)
        XCTAssertEqual(GainCompensation.smoothing(blockSeconds: 0), 0)
        // Converges to a steady level.
        var p = 0.0
        for _ in 0..<2000 { p = GainCompensation.average(p, with: 0.25, smoothing: GainCompensation.smoothing(blockSeconds: 0.01)) }
        XCTAssertEqual(p, 0.25, accuracy: 1e-3)
    }
}
