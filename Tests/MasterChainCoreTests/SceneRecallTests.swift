@testable import MasterChainCore
import XCTest

final class SceneRecallTests: XCTestCase {
    /// Safe ones keep theirs, the others take the scene's, missing ones the fallback.
    func testMerged() {
        let merged = SceneRecall.merged(count: 4, safe: { $0 == 1 }, current: { "now\($0)" }, saved: ["a", "b", "c"], fallback: "-")
        XCTAssertEqual(merged, ["a", "now1", "c", "-"])
    }

    /// A safe one without a value now takes the scene's.
    func testMergedSafeWithoutCurrent() {
        let merged = SceneRecall.merged(count: 2, safe: { _ in true }, current: { $0 == 0 ? 7 : nil }, saved: [1, 2], fallback: 0)
        XCTAssertEqual(merged, [7, 2])
    }

    func testUnavailable() {
        let au = EffectSlot(kind: .audioUnit(AUComponent(type: 1, subtype: 2, manufacturer: 3, name: "AU", manufacturerName: "M"), state: nil))
        let slots = [au, au, EffectSlot(kind: .eq(profileID: UUID()))]
        XCTAssertEqual(SceneRecall.Unavailable(slots, audioUnits: false, clap: false, jsfx: false), SceneRecall.Unavailable(audioUnits: 2))
        XCTAssertTrue(SceneRecall.Unavailable(slots, audioUnits: true, clap: false, jsfx: false).isEmpty)
    }

    func testMixChainKeys() {
        let id = UUID()
        XCTAssertEqual(InputMix.chainKey(id), "mix:" + id.uuidString)
        XCTAssertEqual(InputMix.postChainKey(id), "mixpost:" + id.uuidString)
        let source = MixSource(kind: .input(channel: 0))
        let mix = InputMix(id: id, name: "", sources: [source])
        XCTAssertEqual(MasterChainScene.Mixer.chainKeys(of: [mix], others: ["post:0"]),
                       [source.chainKey, InputMix.chainKey(id), InputMix.postChainKey(id), "post:0"])
    }

    func testMixerChoices() {
        let here = UUID(), gone = UUID()
        var mixer = MasterChainScene.Mixer(mixes: [], chains: [])
        mixer.newApplicationsTo = nil
        mixer.dockedMix = nil
        mixer.invertedSources = nil
        // The scene says nothing: all stay.
        XCTAssertNil(mixer.newAppMixes(among: [here]))
        XCTAssertEqual(mixer.docked(among: [here]), UUID??.none)
        XCTAssertNil(mixer.invertedSources(over: ["x"], replacing: []))

        mixer.newApplicationsTo = [gone, here]
        mixer.dockedMix = gone.uuidString
        mixer.invertedSources = ["b"]
        XCTAssertEqual(mixer.newAppMixes(among: [here]), [here])
        // Docked: one that's gone docks none.
        XCTAssertEqual(mixer.docked(among: [here]), .some(nil))
        mixer.dockedMix = here.uuidString
        XCTAssertEqual(mixer.docked(among: [here]), .some(here))
        // The scene's sources take its polarity, the others keep theirs.
        XCTAssertEqual(mixer.invertedSources(over: ["a", "c"], replacing: ["a", "b"]), ["b", "c"])
    }
}
