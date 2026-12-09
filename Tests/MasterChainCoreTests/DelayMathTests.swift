@testable import MasterChainCore
import XCTest

final class DelayMathTests: XCTestCase {
    private let a0 = DelayMath.Output("A", 0)
    private let a1 = DelayMath.Output("A", 1)
    private let b0 = DelayMath.Output("B", 0)

    func testLatestBecomesTheReference() {
        let totals = [a0: 12.0, a1: 15.0, b0: 20.0]
        XCTAssertEqual(DelayMath.latestAsReference(totals: totals, perOutput: true),
                       .init(interfaces: ["A": 0, "B": 8], outputs: [a0: 0, a1: 3, b0: 0]))
        XCTAssertEqual(DelayMath.latestAsReference(totals: totals, perOutput: false),
                       .init(interfaces: ["A": 0, "B": 8]))
    }

    func testNothingToLower() {
        XCTAssertNil(DelayMath.latestAsReference(totals: [a0: 0, b0: 5], perOutput: false))
        XCTAssertNil(DelayMath.latestAsReference(totals: [:], perOutput: false))
    }

    func testAlignedToTheSlowest() {
        XCTAssertEqual(DelayMath.aligned(latencies: ["A": 4, "B": 10], kept: [a1: 7]),
                       .init(interfaces: ["A": 6, "B": 0], outputs: [a1: 1]))
        XCTAssertEqual(DelayMath.aligned(latencies: ["A": 4, "B": 10], kept: [a1: 2])?.outputs[a1], 0)
        XCTAssertNil(DelayMath.aligned(latencies: ["A": 4], kept: [:]))
    }
}
