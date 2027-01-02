@testable import MasterChainCore
import XCTest

/// REAPER's files through the Rust foundation: what goes out comes back.
final class ReaperTests: XCTestCase {
    private let warm = EQProfile(name: "Warm", gains: [6, 4, 2, 0, 0, -1, -2, 0, 1, 3], preamp: -4.5)

    func testChainThroughAnRfxChain() throws {
        let preset = ChainPreset(name: "Vocal", slots: [
            .init(effect: .eq(warm)),
            .init(effect: .jsfx(path: "/Users/me/Library/Application Support/REAPER/Effects/loser/3BandEQ", sliders: [0: -12, 2: 4.5]), bypassed: true),
        ])
        let text = try XCTUnwrap(Reaper.rfx(for: preset))
        XCTAssertTrue(text.contains("<JS \"MasterChain/10-band EQ\""))
        XCTAssertTrue(text.contains("<JS loser/3BandEQ"))
        let back = try XCTUnwrap(Reaper.chain(fromRfx: text, name: "Vocal"))
        XCTAssertEqual(back.skipped, 0)
        XCTAssertEqual(back.chain.slots.count, 2)
        guard case let .eq(profile) = back.chain.slots[0].effect else { return XCTFail("no EQ") }
        XCTAssertEqual(profile.gains, warm.gains)
        XCTAssertEqual(profile.preamp, warm.preamp)
        XCTAssertEqual(back.chain.slots[1].effect, preset.slots[1].effect)
        XCTAssertTrue(back.chain.slots[1].bypassed)
    }

    func testEQAsJSFX() {
        XCTAssertTrue(Reaper.eqJSFX.hasPrefix("desc:MasterChain 10-band EQ"))
    }

    func testJSFXFoundInAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReaperTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("loser"), withIntermediateDirectories: true)
        try Data("desc:x".utf8).write(to: folder.appendingPathComponent("loser/3BandEQ"))
        XCTAssertEqual(Reaper.resolveJSFX("loser/3BandEQ", in: ["/nowhere", folder.path]), folder.appendingPathComponent("loser/3BandEQ").path)
        XCTAssertEqual(Reaper.resolveJSFX("other/x", in: [folder.path]), "other/x")
    }
}
