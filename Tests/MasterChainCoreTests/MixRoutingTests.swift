@testable import MasterChainCore
import XCTest

final class MixRoutingTests: XCTestCase {
    func testToggleOnAllPairs() {
        var mix = InputMix(name: "", outputPairs: [1])
        mix.setRoutes(InputMix.RouteBit.leftToLeft, onPair: 1)
        mix.toggleOnAllPairs(3)
        XCTAssertEqual(mix.outputPairs, [0, 1, 2])
        // Its points stay where it played already.
        XCTAssertEqual(mix.routes(onPair: 1), InputMix.RouteBit.leftToLeft)
        mix.toggleOnAllPairs(3)
        XCTAssertEqual(mix.outputPairs, [])
        XCTAssertEqual(mix.outputs.flatMap(\.self), [])
    }

    func testToggleOnPair() {
        var mix = InputMix(name: "", outputPairs: [2])
        mix.toggle(onPair: 0)
        XCTAssertEqual(mix.outputPairs, [0, 2])
        mix.setRoutes(InputMix.RouteBit.leftToLeft, onPair: 2)
        mix.toggle(onPair: 2)
        XCTAssertEqual(mix.outputPairs, [0])
        XCTAssertEqual(mix.routes(onPair: 2), 0)
    }

    func testIndicesOnPair() {
        let mixes = [InputMix(name: "a", outputPairs: [0]), InputMix(name: "b", outputPairs: [1]), InputMix(name: "c", outputPairs: [0, 1])]
        XCTAssertEqual(mixes.indices(onPair: 0), [0, 2])
        XCTAssertEqual(mixes.indices(onPair: 5), [])
    }

    func testOwnName() {
        XCTAssertEqual(InputMix(name: "  Music ").ownName, "Music")
        XCTAssertNil(InputMix(name: " \n").ownName)
    }

    func testEverythingElse() {
        let plain = InputMix(name: "a")
        let others = InputMix(name: "b", sources: [MixSource(kind: .others)])
        XCTAssertEqual([plain, others].everythingElseMixes, [others.id])
        // Not out of the last one.
        XCTAssertFalse([plain, others].canStopEverythingElse(others.id))
        XCTAssertFalse([plain, others].canStopEverythingElse(plain.id))
        let more = InputMix(name: "c", sources: [MixSource(kind: .others)])
        XCTAssertTrue([plain, others, more].canStopEverythingElse(others.id))
        // None plays it: into the first.
        XCTAssertEqual([plain, InputMix(name: "d")].everythingElseMissing, plain.id)
        XCTAssertNil([plain, others].everythingElseMissing)
        XCTAssertNil([InputMix]().everythingElseMissing)
    }

    func testNewAppMixes() {
        let a = InputMix(name: "a"), b = InputMix(name: "b"), c = InputMix(name: "c")
        let mixes = [a, b, c]
        // In the mixes' order; gone ones left out; none left: the first.
        XCTAssertEqual(mixes.newAppMixes(chosen: [c.id, a.id, UUID()]), [a.id, c.id])
        XCTAssertEqual(mixes.newAppMixes(chosen: [UUID()]), [a.id])
        XCTAssertEqual([InputMix]().newAppMixes(chosen: []), [])

        XCTAssertEqual(mixes.newAppMixes([c.id], setting: b.id, true), [b.id, c.id])
        XCTAssertEqual(mixes.newAppMixes([b.id, c.id], setting: c.id, false), [b.id])
        // Not out of the last one.
        XCTAssertNil(mixes.newAppMixes([b.id], setting: b.id, false))
    }

    func testAppsToRoute() {
        let sources = [MixSource(kind: .app(bundleID: "a", name: "A")), MixSource(kind: .input(channel: 0)),
                       MixSource(kind: .app(bundleID: "ruled", name: "R")), MixSource(kind: .app(bundleID: "b", name: "B")),
                       MixSource(kind: .app(bundleID: "a", name: "A"))]
        let apps = NewAppRouting.toRoute(sources, ruled: ["ruled"], routed: ["b#1"]) { "\($0)#1" }
        // Inputs and ruled ones not, each launch once.
        XCTAssertEqual(apps, [NewAppRouting.App(bundleID: "a", name: "A", launch: "a#1")])
    }

    func testMenuHiddenForNewPairs() {
        var defaults = NewItemDefaults()
        let shows = defaults.menuShows
        let hidden = defaults.menuHidden(["7", "p0"], newPairs: 0 ..< 2)
        XCTAssertTrue(hidden.contains("7"))
        for pair in 0 ..< 2 {
            XCTAssertEqual(hidden.contains(String(pair)), !shows.shows(post: false))
            XCTAssertEqual(hidden.contains("p\(pair)"), !shows.shows(post: true))
        }
        defaults = NewItemDefaults()
        XCTAssertEqual(defaults.menuHidden([], newPairs: 0 ..< 0), [])
    }
}
