@testable import MasterChainCore
import XCTest

final class FailoverTests: XCTestCase {
    func testGoneToTheFallback() {
        XCTAssertEqual(Failover.decide(selected: "A", selectedThere: false, present: ["B"], failoverFrom: nil, fallback: "B", wanted: true),
                       .toFallback("B", gone: "A"))
    }

    func testNoSwitch() {
        // still there, not wanted, no fallback, fallback missing too, already on it
        XCTAssertNil(Failover.decide(selected: "A", selectedThere: true, present: ["A", "B"], failoverFrom: nil, fallback: "B", wanted: true))
        XCTAssertNil(Failover.decide(selected: "A", selectedThere: false, present: ["B"], failoverFrom: nil, fallback: "B", wanted: false))
        XCTAssertNil(Failover.decide(selected: "A", selectedThere: false, present: ["B"], failoverFrom: nil, fallback: "", wanted: true))
        XCTAssertNil(Failover.decide(selected: "A", selectedThere: false, present: [], failoverFrom: nil, fallback: "B", wanted: true))
        XCTAssertNil(Failover.decide(selected: "B", selectedThere: false, present: [], failoverFrom: "A", fallback: "B", wanted: true))
    }

    func testBackOnTheOriginal() {
        XCTAssertEqual(Failover.decide(selected: "B", selectedThere: true, present: ["A", "B"], failoverFrom: "A", fallback: "B", wanted: false),
                       .back(original: "A"))
    }

    func testRetryDelays() {
        XCTAssertEqual((1 ... 4).map(Failover.retryDelay), [2, 5, 10, nil])
    }
}
