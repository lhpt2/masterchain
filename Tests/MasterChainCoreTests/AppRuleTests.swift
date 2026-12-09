@testable import MasterChainCore
import XCTest

final class AppRuleTests: XCTestCase {
    func testExcluded() {
        var off = AppRule(bundleID: "b", name: "B", action: .exclude)
        off.enabled = false
        let rules = [AppRule(bundleID: "a", name: "A", action: .exclude), off,
                     AppRule(bundleID: "c", name: "C", action: .mix(UUID()))]
        XCTAssertEqual(rules.excluded, ["a"])
    }

    func testMixToJoin() {
        let mix = InputMix(name: "Music")
        let rule = AppRule(bundleID: "com.apple.Music", name: "Music", action: .mix(mix.id))
        XCTAssertEqual(rule.mixToJoin(in: [mix]), mix.id)
        // the mix gone, or the application in a mix already
        XCTAssertNil(rule.mixToJoin(in: []))
        let having = InputMix(name: "Other", sources: [MixSource(kind: .app(bundleID: "com.apple.Music", name: "Music"))])
        XCTAssertNil(rule.mixToJoin(in: [mix, having]))
        var off = rule
        off.enabled = false
        XCTAssertNil(off.mixToJoin(in: [mix]))
        XCTAssertNil(AppRule(bundleID: "x", name: "X", action: .exclude).mixToJoin(in: [mix]))
    }
}
