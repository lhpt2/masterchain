import XCTest
@testable import MasterChainCore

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
        guard case .eq(let profile) = back.chain.slots[0].effect else { return XCTFail("no EQ") }
        XCTAssertEqual(profile.gains, warm.gains)
        XCTAssertEqual(profile.preamp, warm.preamp)
        XCTAssertEqual(back.chain.slots[1].effect, .jsfx(path: "loser/3BandEQ", sliders: [0: -12, 2: 4.5]))
        XCTAssertTrue(back.chain.slots[1].bypassed)
    }

    func testMixerThroughATrackTemplate() throws {
        let mic = MixSource(kind: .input(channel: 0), gainDB: 2, muted: true)
        let music = MixSource(kind: .app(bundleID: "com.apple.Music", name: "Music"), gainDB: -3, pan: -0.25)
        let mix = InputMix(name: "Stream", sources: [mic, music], volumeDB: -6, outputPairs: [0, 2])
        let chain = MasterChainScene.SourceChainPreset(key: "input:0", chain: ChainPreset(name: "Mic", slots: [.init(effect: .eq(warm))]),
                                                       bypassed: false, autoGain: true)
        let mixer = MasterChainScene.Mixer(mixes: [mix], chains: [chain], inputGains: ["input:0": 4.5])
        let text = try XCTUnwrap(Reaper.tracks(for: mixer, project: false))
        XCTAssertTrue(text.contains("ISBUS 1 1"))
        let back = try XCTUnwrap(Reaper.mixer(fromTracks: text, name: "REAPER"))
        XCTAssertEqual(back.skippedEffects, 0)
        XCTAssertEqual(back.mixer.mixes.count, 1)
        let read = back.mixer.mixes[0]
        XCTAssertEqual(read.id, mix.id)
        XCTAssertEqual(read.name, "Stream")
        XCTAssertEqual(read.volumeDB, -6, accuracy: 1e-6)
        XCTAssertEqual(read.outputPairs, [0, 2])
        XCTAssertEqual(read.sources.map(\.kind), [mic.kind, music.kind])
        XCTAssertTrue(read.sources[0].muted)
        XCTAssertEqual(back.mixer.inputGains["input:0"], 4.5)
        XCTAssertEqual(back.mixer.chains.first { $0.key == "input:0" }?.autoGain, true)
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
