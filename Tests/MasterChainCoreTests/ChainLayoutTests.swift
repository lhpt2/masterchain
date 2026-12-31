@testable import MasterChainCore
import XCTest

final class ChainLayoutTests: XCTestCase {
    /// Small bases: pairs 0…, sources from 100, mixes from 200, post-fader from 300 (at most
    /// 10 pairs), the mixes' post-fader from 310; at most 4 mixes.
    private let bases = ChainLayout.Bases(source: 100, mix: 200, post: 300, mixPost: 310, maxMixes: 4)
    private lazy var layout = ChainLayout(pairs: 3, sources: 2, mixes: 5, bases: bases)

    func testSources() {
        XCTAssertEqual(layout.sourceChain(1), 101)
        XCTAssertEqual(layout.source(ofChain: 101), 1)
        XCTAssertNil(layout.source(ofChain: 102))
        XCTAssertNil(layout.source(ofChain: 99))
    }

    /// Mixes beyond what the engine takes have no chain.
    func testMixes() {
        XCTAssertEqual(layout.mixChains, [200, 201, 202, 203])
        XCTAssertEqual(ChainLayout.mixChain(2, bases: bases), 202)
        XCTAssertEqual(ChainLayout.mixChain(0), ChainLayout.Bases.engine.mix)
        XCTAssertEqual(layout.mix(ofChain: 203), 3)
        XCTAssertNil(layout.mix(ofChain: 204))
        XCTAssertEqual(layout.mixPostChains, [310, 311, 312, 313])
        XCTAssertEqual(layout.mix(ofPostChain: 311), 1)
        XCTAssertNil(layout.mix(ofPostChain: 314))
    }

    func testPostChains() {
        XCTAssertEqual(layout.postChains, [300, 301, 302])
        XCTAssertEqual(layout.pair(ofPostChain: 302), 2)
        XCTAssertNil(layout.pair(ofPostChain: 303))
        XCTAssertEqual(layout.outputPair(ofChain: 1), 1)
        XCTAssertEqual(layout.outputPair(ofChain: 301), 1)
        XCTAssertNil(layout.outputPair(ofChain: 200))
    }

    /// More pairs than post-fader chains there are room for.
    func testPostChainsAtMost() {
        let many = ChainLayout(pairs: 12, sources: 0, mixes: 0, bases: bases)
        XCTAssertEqual(many.postChains.count, 10)
        XCTAssertNil(many.pair(ofPostChain: 310))
    }

    func testBeforeAndAfterTheFader() {
        XCTAssertEqual(layout.postFaderChain(of: 2), 302)
        XCTAssertEqual(layout.postFaderChain(of: 201), 311)
        XCTAssertNil(layout.postFaderChain(of: 101))
        XCTAssertEqual(layout.preFaderChain(of: 302), 2)
        XCTAssertEqual(layout.preFaderChain(of: 311), 201)
        XCTAssertNil(layout.preFaderChain(of: 2))
        // Both ways.
        for chain in [0, 1, 2, 200, 201, 202, 203] {
            XCTAssertEqual(layout.postFaderChain(of: chain).flatMap(layout.preFaderChain), chain)
        }
    }

    func testAll() {
        XCTAssertEqual(layout.all(), [0, 1, 2, 100, 101, 200, 201, 202, 203, 300, 301, 302, 310, 311, 312, 313])
        XCTAssertEqual(layout.all(minimal: true), [0, 1, 2, 300, 301, 302])
        XCTAssertEqual(Set(layout.all()).count, layout.all().count)
    }

    /// The engine's ranges don't overlap.
    func testEngineBases() {
        let engine = ChainLayout.Bases.engine
        XCTAssertLessThan(0, engine.source)
        XCTAssertLessThanOrEqual(engine.source, engine.mix)
        XCTAssertLessThanOrEqual(engine.mix + engine.maxMixes, engine.post)
        XCTAssertGreaterThan(engine.maxPostPairs, 0)
        XCTAssertEqual(ChainLayout.postChainKey(3), "post:3")
    }
}
