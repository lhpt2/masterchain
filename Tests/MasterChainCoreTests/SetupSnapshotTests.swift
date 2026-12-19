@testable import MasterChainCore
import XCTest

final class SetupSnapshotTests: XCTestCase {
    private func snapshot(effects: [[EffectSlot]] = [[]], volumes: [PairVolume] = [PairVolume()],
                          mixes: [InputMix] = [], routes: [ChannelSource] = []) -> SetupSnapshot
    {
        SetupSnapshot(device: "d", routes: routes, pairVolumes: volumes, pairEffects: effects, chainBypassed: [false],
                      chainAutoGain: [false], eqProfiles: [], inputMixes: mixes, sourceChains: [],
                      sourceInputGains: [:], newAppMixIDs: [])
    }

    func testThePartThatChanged() {
        let base = snapshot()
        XCTAssertEqual(snapshot(volumes: [PairVolume(level: 0.5)]).changedPart(from: base), .volume)
        XCTAssertEqual(snapshot(mixes: [InputMix(name: "M")]).changedPart(from: base), .mixer)
        XCTAssertEqual(snapshot(effects: [[EffectSlot(kind: .jsfx(path: "/fx", sliders: [:]))]]).changedPart(from: base), .effects)
    }

    func testPluginsOwnStatesAreNoChange() {
        var slot = EffectSlot(kind: .jsfx(path: "/fx", sliders: [:]))
        let before = snapshot(effects: [[slot]])
        slot.jsfxData = Data([1, 2])
        let after = snapshot(effects: [[slot]])
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(after.comparable, before.comparable)
    }
}
