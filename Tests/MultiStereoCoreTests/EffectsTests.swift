import XCTest
@testable import MultiStereoCore

final class EffectsTests: XCTestCase {
    private let a = UUID(), b = UUID()

    func testMove() {
        let chain = [EffectSlot(kind: .eq(profileID: a)), EffectSlot(kind: .eq(profileID: b))]
        XCTAssertEqual(EffectChain.move(chain, index: 1, by: -1).map(\.eqProfileID), [b, a])
        XCTAssertEqual(EffectChain.move(chain, index: 0, by: 1).map(\.eqProfileID), [b, a])
        XCTAssertEqual(EffectChain.move(chain, index: 0, by: -1), chain)
        XCTAssertEqual(EffectChain.move(chain, index: 1, by: 1), chain)
        XCTAssertEqual(EffectChain.move(chain, index: 5, by: 1), chain)
    }

    func testSanitizeDropsUnknownProfilesAndLimitsLength() {
        let unknown = UUID()
        let chain = [EffectSlot(kind: .eq(profileID: unknown))]
            + (0..<12).map { _ in EffectSlot(kind: .eq(profileID: a)) }
        let result = EffectChain.sanitize(chain, validProfileIDs: [a])
        XCTAssertEqual(result.count, EffectChain.maxSlotsPerPair)
        XCTAssertTrue(result.allSatisfy { $0.eqProfileID == a })
    }

    func testStorageRoundTripAndResize() {
        let chains = [[EffectSlot(kind: .eq(profileID: a), bypassed: true), EffectSlot(kind: .eq(profileID: b))], []]
        let data = EffectStorage.encode(chains)
        XCTAssertEqual(EffectStorage.decode(data, pairCount: 2, validProfileIDs: [a, b]), chains)
        XCTAssertEqual(EffectStorage.decode(data, pairCount: 3, validProfileIDs: [a, b]), chains + [[]])
        XCTAssertEqual(EffectStorage.decode(data, pairCount: 1, validProfileIDs: [b])?.first?.map(\.eqProfileID), [b])
        XCTAssertNil(EffectStorage.decode(nil, pairCount: 2, validProfileIDs: []))
        XCTAssertNil(EffectStorage.decode(Data("x".utf8), pairCount: 2, validProfileIDs: []))
    }

    func testMigrationFromSingleEQAssignment() {
        let old = EQStorage.encodeAssignments([a, nil])
        let chains = EffectStorage.migrate(eqAssignments: old, pairCount: 2, validProfileIDs: [a])
        XCTAssertEqual(chains.map { $0.map(\.eqProfileID) }, [[a], []])
    }

    func testUnknownEffectTypesAreSkipped() throws {
        // A chain saved by a build with JSFX support: the JSFX slot is dropped, the EQ kept.
        let json = """
        [[{"id":"\(UUID().uuidString)","bypassed":false,"kind":{"jsfx":{"path":"/x","sliders":[]}}},
          {"id":"\(UUID().uuidString)","bypassed":false,"kind":{"eq":{"profileID":"\(a.uuidString)"}}}]]
        """
        let chains = try XCTUnwrap(EffectStorage.decode(Data(json.utf8), pairCount: 1, validProfileIDs: [a]))
        XCTAssertEqual(chains[0].map(\.eqProfileID), [a])
    }
}
