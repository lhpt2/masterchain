import XCTest
@testable import MasterChainCore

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

    /// A CLAP effect as the Linux version saves it (`{"clap": {"id", "name", "params", "state"}}`)
    /// reads back, and is written the same way.
    func testCLAPInTheLinuxFormat() throws {
        let json = #"{"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F11","kind":{"clap":{"id":"org.x","name":"X","params":{"7":0.25},"state":"AQL/"}},"bypassed":false,"inputGain":0,"outputGain":0}"#
        let slot = try JSONDecoder().decode(EffectSlot.self, from: Data(json.utf8))
        XCTAssertEqual(slot.kind, .clap(id: "org.x", name: "X", params: [7: 0.25], state: Data([1, 2, 255])))
        XCTAssertEqual(slot.clapID, "org.x")
        let again = try JSONDecoder().decode(EffectSlot.self, from: JSONEncoder().encode(slot))
        XCTAssertEqual(again, slot)
        let text = String(decoding: try JSONEncoder().encode(slot), as: UTF8.self)
        XCTAssertTrue(text.contains(#""clap":{"#), text)
        // In a saved chain too.
        let preset = ChainPreset(name: "c", chain: [slot], profiles: [])
        XCTAssertEqual(try ChainPreset.decode(preset.encoded()).instantiate().slots.first?.kind, slot.kind)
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

    func testGainStagingIsStoredAndDefaultsToZero() throws {
        let slot = EffectSlot(kind: .eq(profileID: a), inputGain: -6, outputGain: 3)
        let decoded = EffectStorage.decode(EffectStorage.encode([[slot]]), pairCount: 1, validProfileIDs: [a])
        XCTAssertEqual(decoded?[0][0].inputGain, -6)
        XCTAssertEqual(decoded?[0][0].outputGain, 3)

        // Saved before gain staging existed.
        let old = """
        [[{"id":"\(UUID().uuidString)","bypassed":true,"kind":{"eq":{"profileID":"\(a.uuidString)"}}}]]
        """
        let oldSlot = try XCTUnwrap(EffectStorage.decode(Data(old.utf8), pairCount: 1, validProfileIDs: [a])?[0].first)
        XCTAssertEqual(oldSlot.inputGain, 0)
        XCTAssertEqual(oldSlot.outputGain, 0)
        XCTAssertTrue(oldSlot.bypassed)
    }

    func testLevelMeter() {
        let samples: [Float] = [0.1, -0.5, 0.25]
        XCTAssertEqual(LevelMeter.decibels(1), 0, accuracy: 1e-9)
        XCTAssertEqual(LevelMeter.decibels(0.5), -6.02, accuracy: 0.01)
        XCTAssertEqual(LevelMeter.decibels(0), -60)
        XCTAssertEqual(LevelMeter.meterPosition(1), 60.0 / 66, accuracy: 1e-9)
        XCTAssertEqual(LevelMeter.meterPosition(4), 1) // above +6 dB
        // New peak wins; otherwise falls 20 dB per second.
    }

    func testSharedEQProfilesBecomeOwnSettings() {
        let shared = EQProfile(name: "Shared", gains: EQCurve.loudness.gains)
        let a = EffectSlot(kind: .eq(profileID: shared.id))
        let b = EffectSlot(kind: .eq(profileID: shared.id))
        let comp = EffectSlot(kind: .jsfx(path: "/fx/comp", sliders: [:]))
        let result = EffectChain.ownEQSettings([[a, comp], [b]], profiles: [shared])
        XCTAssertEqual(result.chains[0][0].eqProfileID, a.id)
        XCTAssertEqual(result.chains[1][0].eqProfileID, b.id)
        XCTAssertEqual(result.chains[0][1], comp)
        XCTAssertEqual(Set(result.added.map(\.id)), [a.id, b.id])
        XCTAssertTrue(result.added.allSatisfy { $0.gains == shared.gains })

        // Already own settings: nothing to do.
        let again = EffectChain.ownEQSettings(result.chains, profiles: [shared] + result.added)
        XCTAssertEqual(again.chains, result.chains)
        XCTAssertTrue(again.added.isEmpty)
    }
}
