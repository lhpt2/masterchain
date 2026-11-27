import XCTest
@testable import MasterChainCore

final class SceneTests: XCTestCase {
    private func scene(capture: MasterChainScene.Capture?) -> MasterChainScene {
        MasterChainScene(name: "s", deviceName: "d", routes: [1, 2, 64], volumes: [PairVolume()],
                         chains: [], chainBypassed: [false], autoGain: [false],
                         colorCoding: false, pairColors: [:], capture: capture)
    }

    func testCaptureIsSaved() throws {
        let saved = scene(capture: .init(uid: "BlackHole16ch_UID", name: "BlackHole 16ch"))
        XCTAssertEqual(try MasterChainScene.decode(saved.encoded()), saved)
        XCTAssertEqual(try MasterChainScene.decode(scene(capture: .init(uid: "", name: "")).encoded()).capture?.uid, "")
    }

    func testScenesOfEarlierVersionsHaveNoCapture() throws {
        let json = String(decoding: try scene(capture: nil).encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("capture"))
        XCTAssertNil(try MasterChainScene.decode(Data(json.utf8)).capture)
    }
}
