import XCTest
@testable import MasterChainCore

final class ChainPresetTests: XCTestCase {
    private let sub = EQProfile(name: "Sub", gains: EQCurve.bassBoost.gains, preamp: -3)

    private var chain: [EffectSlot] {
        [EffectSlot(kind: .eq(profileID: sub.id), inputGain: -2),
         EffectSlot(kind: .jsfx(path: "/fx/comp", sliders: [0: -12, 2: 4]), bypassed: true, outputGain: 1.5)]
    }

    func testCaptureEmbedsProfilesAndDropsMissingOnes() {
        let missing = EffectSlot(kind: .eq(profileID: UUID()))
        let preset = ChainPreset(name: "Monitors", chain: chain + [missing], profiles: [sub])
        XCTAssertEqual(preset.slots.count, 2)
        XCTAssertEqual(preset.slots[0].effect, .eq(sub))
        XCTAssertEqual(preset.slots[0].inputGain, -2)
        XCTAssertEqual(preset.slots[1].effect, .jsfx(path: "/fx/comp", sliders: [0: -12, 2: 4]))
        XCTAssertTrue(preset.slots[1].bypassed)
        XCTAssertEqual(preset.slots[1].outputGain, 1.5)
    }

    func testFileRoundTrip() throws {
        let preset = ChainPreset(name: "Monitors", chain: chain, profiles: [sub])
        XCTAssertEqual(try ChainPreset.decode(preset.encoded()), preset)
    }

    func testInstantiateGivesEachEQItsOwnSettings() {
        let preset = ChainPreset(name: "x", chain: chain, profiles: [sub])
        let result = preset.instantiate()
        XCTAssertEqual(result.slots[1].jsfxPath, "/fx/comp")
        // Fresh slot IDs, so the same chain can be loaded twice.
        XCTAssertNotEqual(result.slots[0].id, chain[0].id)
        // The EQ's settings are a copy under the new slot's ID.
        XCTAssertEqual(result.newProfiles.count, 1)
        XCTAssertEqual(result.newProfiles[0].id, result.slots[0].id)
        XCTAssertEqual(result.slots[0].eqProfileID, result.slots[0].id)
        XCTAssertTrue(result.newProfiles[0].hasSameSettings(as: sub))
        // Loading twice gives independent EQs.
        XCTAssertNotEqual(preset.instantiate().newProfiles[0].id, result.newProfiles[0].id)
    }

    func testFileName() {
        XCTAssertEqual(ChainPreset.fileName(for: "Bass / Sub: v2"), "Bass - Sub- v2.msfxchain")
        XCTAssertEqual(ChainPreset.fileName(for: "  "), "Chain.msfxchain")
    }

    func testWindowStatesAreSavedAndOptional() throws {
        let window = ChainPreset.WindowState(x: 100, y: 200, width: 640, height: 400, placement: "floating", showsGainStaging: true)
        let chain = self.chain // one set of slots: each access makes new slot IDs
        let jsfxID = chain[1].id
        let preset = ChainPreset(name: "w", chain: chain, profiles: [sub]) { $0 == jsfxID ? window : nil }
        XCTAssertNil(preset.slots[0].window)
        XCTAssertEqual(preset.slots[1].window, window)
        XCTAssertEqual(try ChainPreset.decode(preset.encoded()).slots[1].window, window)

        // Saved before windows could be stored: no "window" key at all.
        let old = ChainPreset(name: "old", chain: chain, profiles: [sub])
        let json = String(decoding: try old.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("window"))
        XCTAssertNil(try ChainPreset.decode(Data(json.utf8)).slots[1].window)
    }

    func testRackWindowAndRackZoomAreSavedAndOptional() throws {
        let rack = ChainPreset.RackWindowState(x: 10, y: 20, width: 400, height: 700, placement: "desktop")
        let chain = self.chain // one set of slots: each access makes new slot IDs
        let eqID = chain[0].id
        let preset = ChainPreset(name: "r", chain: chain, profiles: [sub],
                                 rackZoom: { $0 == eqID ? 2.5 : nil }, rack: rack)
        let decoded = try ChainPreset.decode(preset.encoded())
        XCTAssertEqual(decoded.rack, rack)
        XCTAssertEqual(decoded.slots[0].rackZoom, 2.5)
        XCTAssertNil(decoded.slots[1].rackZoom)

        // Saved without rack windows: no rack keys, loads fine.
        let plain = ChainPreset(name: "p", chain: chain, profiles: [sub])
        let json = String(decoding: try plain.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("rack"))
        XCTAssertNil(try ChainPreset.decode(Data(json.utf8)).rack)
    }
}
