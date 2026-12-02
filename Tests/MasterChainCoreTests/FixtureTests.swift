import XCTest
@testable import MasterChainCore

/// The files in Tests/Fixtures, which the Rust tests (core/tests/fixtures.rs) read as well:
/// what one version writes, the other must read – scenes, chains, REAPER preset libraries.
final class FixtureTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(name)
        return try Data(contentsOf: url)
    }

    private func checkChain(_ chain: ChainPreset, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(chain.slots.count, 3, file: file, line: line)
        guard chain.slots.count == 3 else { return }
        guard case .eq(let profile) = chain.slots[0].effect else { return XCTFail("not an EQ", file: file, line: line) }
        XCTAssertEqual(profile.name, "Warm")
        XCTAssertEqual(profile.gains[0], 6)
        XCTAssertEqual(profile.qs[9], 2)
        XCTAssertEqual(profile.preamp, -3)
        XCTAssertEqual(chain.slots[0].inputGain, -2)
        guard case .jsfx(let path, let sliders) = chain.slots[1].effect else { return XCTFail("not JSFX", file: file, line: line) }
        XCTAssertTrue(path.hasSuffix("loser/3BandEQ"))
        XCTAssertEqual(sliders, [0: -12, 2: 4.5])
        XCTAssertTrue(chain.slots[1].bypassed)
        XCTAssertEqual(chain.slots[1].window?.showsGainStaging, true)
        guard case .audioUnit(let component, let state) = chain.slots[2].effect else {
            return XCTFail("not an Audio Unit", file: file, line: line)
        }
        XCTAssertEqual(component.name, "AUDelay")
        XCTAssertEqual(component.type, 1_635_083_896)
        XCTAssertEqual(state, Data([1, 2, 3, 4]))
        XCTAssertEqual(chain.rack?.placement, "desktop")
    }

    func testScene() throws {
        let scene = try MasterChainScene.decode(fixture("Live.mcscene"))
        XCTAssertEqual(scene.name, "Live")
        XCTAssertEqual(scene.deviceName, "Scarlett 4i4 USB")
        let routes = scene.routes.map { ChannelSource(rawValue: UInt8($0)) }
        XCTAssertEqual(routes, [.left, .right, .input(0), .input(0)])
        XCTAssertEqual(scene.volumes[1].muted, true)
        XCTAssertEqual(scene.chainBypassed, [false, true])
        XCTAssertEqual(scene.autoGain, [true, false])
        XCTAssertEqual(scene.pairColors["1"], "#3366CC")
        XCTAssertEqual(scene.capture?.uid, "BlackHole16ch_UID")
        XCTAssertEqual(scene.display?.menuEffectsMode, "list")
        XCTAssertEqual(scene.racks?["pair-0"]?.width, 400)
        checkChain(scene.chains[0])
        XCTAssertTrue(scene.chains[1].slots.isEmpty)
        XCTAssertEqual(try MasterChainScene.decode(scene.encoded()), scene)
    }

    func testCurrentScene() throws {
        // The macOS app's current setup as a scene (the Rust side reads the same file).
        let scene = try MasterChainScene.decode(fixture("Current.mcscene"))
        XCTAssertEqual(scene.outputs?.count, 2)
        XCTAssertEqual(scene.outputs?[1], MasterChainScene.OutputHint(device: "Scarlett 4i4 USB", channel: 2,
                                                                      uid: "AppleUSBAudioEngine:Focusrite:Scarlett:1"))
        XCTAssertEqual(scene.launch, MasterChainScene.Launch(scene: "Live.mcscene", chains: ["0": "Vocal.RfxChain"]))
        XCTAssertEqual(scene.state?["app"]?.plain as? [String: String], ["current_scene": "Live"])
        let mixer = try XCTUnwrap(scene.mixer)
        XCTAssertEqual(mixer.newApplicationsTo?.count, 1)
        XCTAssertEqual(mixer.dockedMix, mixer.mixes[0].id.uuidString)
        XCTAssertEqual(mixer.invertedSources, ["input:0"])
        XCTAssertTrue(scene.savedParts.contains(.outputs) && scene.savedParts.contains(.launch) == true)
        XCTAssertEqual(try MasterChainScene.decode(scene.encoded()), scene)
    }

    func testChain() throws {
        // A REAPER FX chain as MasterChain writes it (REAPER reads it too).
        let read = try XCTUnwrap(Reaper.chain(fromRfx: String(decoding: fixture("Vocal.RfxChain"), as: UTF8.self), name: "Vocal"))
        XCTAssertEqual(read.skipped, 0)
        XCTAssertEqual(read.chain.name, "Vocal")
        checkChain(read.chain)
        let again = try XCTUnwrap(Reaper.chain(fromRfx: try XCTUnwrap(Reaper.rfx(for: read.chain)), name: "Vocal"))
        checkChain(again.chain)
    }

    func testPresetLibrary() throws {
        let bank = try XCTUnwrap(RPL.parse(String(decoding: fixture("3BandEQ.rpl"), as: UTF8.self)))
        XCTAssertEqual(bank.name, "JS: loser/3BandEQ")
        XCTAssertEqual(bank.presets.map(\.name), ["Gentle", "Hard knee"])
        XCTAssertEqual(bank.presets[0].sliders, [0: 3, 2: 0.25])
        XCTAssertEqual(bank.presets[1].sliders, [0: -6])
        XCTAssertEqual(RPL.parse(RPL.serialize(bank)), bank)
    }
}
