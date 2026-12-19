@testable import MasterChainCore
import XCTest

final class SceneMixerTests: XCTestCase {
    private let music = MixSource(kind: .app(bundleID: "com.apple.Music", name: "Music"))
    private let mic = MixSource(kind: .input(channel: 0))

    func testSafeMixesStayInPlaceOrAreAdded() {
        let a = InputMix(name: "A")
        let b = InputMix(name: "B")
        var safeA = a
        safeA.name = "A kept"
        let safeC = InputMix(name: "C")
        let mixer = MasterChainScene.Mixer(mixes: [a, b], chains: [], inputGains: [:])
        XCTAssertEqual(mixer.mixes(keeping: [safeA, safeC]).map(\.name), ["A kept", "B", "C"])
        XCTAssertEqual(mixer.mixes(keeping: []).map(\.name), ["A", "B"])
    }

    func testInputGainsReplaceOnlyTheScenesSources() {
        let mixer = MasterChainScene.Mixer(mixes: [InputMix(name: "A", sources: [music, mic])], chains: [],
                                           inputGains: [music.chainKey: -3, mic.chainKey: 0.01])
        XCTAssertEqual(mixer.sourceKeys, [music.chainKey, mic.chainKey])
        let gains = mixer.inputGains(over: [mic.chainKey: 6, "other": 2], replacing: mixer.sourceKeys)
        XCTAssertEqual(gains, [music.chainKey: -3, "other": 2])
    }

    func testWithoutUnitStates() {
        let unit = AUComponent(type: 1, subtype: 2, manufacturer: 3, name: "U", manufacturerName: "M")
        let preset = ChainPreset(name: "c", slots: [.init(effect: .audioUnit(unit, state: Data([1, 2])))])
        let cleared = preset.withoutUnitStates()
        guard case let .audioUnit(component, state) = cleared.slots[0].effect else { return XCTFail() }
        XCTAssertEqual(component, unit)
        XCTAssertNil(state)
    }
}
