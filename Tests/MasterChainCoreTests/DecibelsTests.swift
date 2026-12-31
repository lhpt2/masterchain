@testable import MasterChainCore
import XCTest

final class DecibelsTests: XCTestCase {
    func testGainAndDecibels() {
        XCTAssertEqual(Decibels.gain(0), 1, accuracy: 1e-12)
        XCTAssertEqual(Decibels.gain(-20), 0.1, accuracy: 1e-12)
        XCTAssertEqual(Decibels.of(0.1, floor: -60), -20, accuracy: 1e-9)
        XCTAssertEqual(Decibels.of(0, floor: -60), -60)
        XCTAssertEqual(Decibels.of(1e-9, floor: -60), -60)
    }

    func testFaderCurve() {
        let range = -60.0 ... 6.0
        XCTAssertEqual(FaderCurve.position(-60, range: range), 0, accuracy: 1e-12)
        XCTAssertEqual(FaderCurve.position(-90, range: range), 0, accuracy: 1e-12)
        XCTAssertEqual(FaderCurve.position(6, range: range), 1, accuracy: 1e-12)
        XCTAssertEqual(FaderCurve.position(12, range: range), 1, accuracy: 1e-12)
        XCTAssertGreaterThan(FaderCurve.position(12, range: range, beyondTop: true), 1)
        // more travel around 0 dB than near the bottom
        XCTAssertGreaterThan(FaderCurve.position(0, range: range) - FaderCurve.position(-6, range: range),
                             FaderCurve.position(-48, range: range) - FaderCurve.position(-54, range: range))
        for db in stride(from: -60.0, through: 6.0, by: 0.5) {
            XCTAssertEqual(FaderCurve.decibels(at: FaderCurve.position(db, range: range), range: range), db, accuracy: 0.051)
        }
    }

    func testMeterPosition() {
        XCTAssertEqual(LevelMeter.meterPosition(0), 0)
        XCTAssertEqual(LevelMeter.meterPosition(Float(Decibels.gain(6))), 1, accuracy: 1e-6)
        XCTAssertEqual(LevelMeter.meterPosition(Float(Decibels.gain(-27))), 0.5, accuracy: 1e-6)
    }
}
