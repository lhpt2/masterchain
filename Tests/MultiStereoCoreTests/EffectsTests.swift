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

    func testJSFXSlotsSurviveStorageAndSanitizing() {
        let jsfx = EffectSlot(kind: .jsfx(path: "/tmp/missing.jsfx", sliders: [0: -6, 3: 1]))
        let chains = [[EffectSlot(kind: .eq(profileID: a)), jsfx]]
        let decoded = EffectStorage.decode(EffectStorage.encode(chains), pairCount: 1, validProfileIDs: [a])
        XCTAssertEqual(decoded, chains)
        XCTAssertEqual(decoded?[0][1].jsfxPath, "/tmp/missing.jsfx")
        XCTAssertNil(decoded?[0][1].eqProfileID)
    }

    func testSliderConstrain() {
        let s = JSFXSlider(index: 0, name: "Gain", defaultValue: 0, min: -24, max: 24, step: 0.5)
        XCTAssertEqual(s.constrain(100), 24)
        XCTAssertEqual(s.constrain(-100), -24)
        XCTAssertEqual(s.constrain(1.3), 1.5)
        XCTAssertEqual(s.constrain(.nan), 0)
        let continuous = JSFXSlider(index: 1, name: "x", defaultValue: 0, min: 0, max: 1, step: 0)
        XCTAssertEqual(continuous.constrain(0.1234), 0.1234)
        // Ranges declared backwards still work.
        let reversed = JSFXSlider(index: 2, name: "y", defaultValue: 0, min: 10, max: 0, step: 1)
        XCTAssertEqual(reversed.constrain(20), 10)
    }
}
