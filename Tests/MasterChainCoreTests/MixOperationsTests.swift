@testable import MasterChainCore
import XCTest

final class MixOperationsTests: XCTestCase {
    private let app = MixSource.Kind.app(bundleID: "com.example.player", name: "Player")

    func testAddKeepsSourcesUnique() {
        var mix = InputMix(name: "A")
        XCTAssertTrue(mix.add(MixSource(kind: app)))
        XCTAssertFalse(mix.add(MixSource(kind: app)))
        XCTAssertEqual(mix.sources.count, 1)
    }

    func testPlayingOnAPair() {
        var mix = InputMix(name: "A", outputPairs: [2])
        mix.setPlaying(onPair: 0, true)
        XCTAssertEqual(mix.outputPairs, [0, 2])
        mix.setRoutes(InputMix.RouteBit.swapped, onPair: 2)
        mix.setPlaying(onPair: 2, false)
        XCTAssertEqual(mix.outputPairs, [0])
        XCTAssertEqual(mix.outputs, [[0], [1]])
    }

    func testMovingASource() {
        let source = MixSource(kind: app)
        let a = InputMix(name: "A", sources: [source]), b = InputMix(name: "B")
        let moved = [a, b].moving(source: source.id, from: a.id, to: b.id)
        XCTAssertTrue(moved[0].sources.isEmpty)
        XCTAssertEqual(moved[1].sources.map(\.id), [source.id])
        // Into a mix that has it already: only taken out of the first.
        let both = [a, InputMix(name: "C", sources: [MixSource(kind: app)])]
        let once = both.moving(source: source.id, from: a.id, to: both[1].id)
        XCTAssertTrue(once[0].sources.isEmpty)
        XCTAssertEqual(once[1].sources.count, 1)
    }

    func testOrder() {
        let mixes = [InputMix(name: "A"), InputMix(name: "B"), InputMix(name: "C")]
        let ids = mixes.map(\.id)
        XCTAssertEqual(mixes.order(moving: ids[0], by: 1), [ids[1], ids[0], ids[2]])
        XCTAssertNil(mixes.order(moving: ids[0], by: -1))
        XCTAssertEqual(mixes.order(moving: ids[2], before: ids[0]), [ids[2], ids[0], ids[1]])
        XCTAssertEqual(mixes.order(moving: ids[0], before: nil), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(mixes.ordered([ids[2], ids[1]]).map(\.id), [ids[2], ids[1]])
    }

    func testLinkedGainFollows() {
        var moved = MixSource(kind: app)
        moved.linkedGain = true
        moved.gainDB = -6
        var other = MixSource(kind: app)
        other.linkedGain = true
        var unlinked = MixSource(kind: app)
        unlinked.linkedGain = false
        let a = InputMix(name: "A", sources: [moved]), b = InputMix(name: "B", sources: [other]), c = InputMix(name: "C", sources: [unlinked])
        let result = [a, b, c].followingLinkedGain(of: moved, in: a.id)
        XCTAssertEqual(result[1].sources[0].gainDB, -6)
        XCTAssertEqual(result[2].sources[0].gainDB, 0)
        XCTAssertEqual(result.linkedGain(for: app.key, except: other.id), -6)
    }

    func testRemovingAMixShiftsTheRoutes() {
        let routes: [ChannelSource] = [.mix(0, right: false), .mix(1, right: true), .mix(2, right: false), .off]
        XCTAssertEqual(routes.removingMix(at: 1), [.mix(0, right: false), .off, .mix(1, right: false), .off])
    }
}
