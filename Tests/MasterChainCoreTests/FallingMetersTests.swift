@testable import MasterChainCore
import XCTest

final class FallingMetersTests: XCTestCase {
    func testPeaksAtOnceThenFalling() {
        let meters = FallingMeters()
        let start = Date()
        XCTAssertEqual(meters.falling((1, 0.5), key: "a", now: start).left, 1)
        // half a second: −10 dB
        let later = meters.falling((0, 0), key: "a", now: start.addingTimeInterval(0.5))
        XCTAssertEqual(later.left, Float(pow(10, -0.5)), accuracy: 0.0001)
        // a higher peak shows at once
        XCTAssertEqual(meters.falling((0.9, 0), key: "a", now: start.addingTimeInterval(0.6)).left, 0.9)
        XCTAssertNil(meters.level("b"))
        XCTAssertEqual(meters.level("a")?.left, 0.9)
    }

    func testAtMostOneSecondOfFall() {
        let meters = FallingMeters()
        let start = Date()
        _ = meters.falling((1, 1), key: "a", now: start)
        XCTAssertEqual(meters.falling((0, 0), key: "a", now: start.addingTimeInterval(10)).left, 0.1, accuracy: 0.0001)
    }
}
