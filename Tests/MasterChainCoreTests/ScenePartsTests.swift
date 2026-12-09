@testable import MasterChainCore
import XCTest

final class ScenePartsTests: XCTestCase {
    private func scene(capture uid: String = "A") -> MasterChainScene {
        var scene = MasterChainScene(name: "s", deviceName: "d", routes: [], volumes: [], chains: [],
                                     chainBypassed: [], autoGain: [], colorCoding: false, pairColors: [:],
                                     racks: ["0": .init(x: 0, y: 0, width: 1, height: 1, placement: "floating")],
                                     display: .init(glassWindows: true, minimalTitleBars: false, reduceGraphics: false,
                                                    showGainStaging: false, menuEffectsMode: "list"),
                                     capture: .init(uid: uid, name: uid))
        scene.allSettings = ["safetyMute": .bool(true)]
        scene.parts = [ScenePart.settings, .capture, .display, .windows, .chains].map(\.rawValue)
        return scene
    }

    func testAllOfItFollowsTheDisplayAndWindowSettings() {
        let parts = scene().partsToLoad(chosen: nil, includesDisplay: false, includesWindows: true,
                                        withoutRestart: false, runningCapture: nil)
        XCTAssertEqual(parts, [.settings, .capture, .windows, .chains])
    }

    func testChosenPartsAreTakenAsChosen() {
        let parts = scene().partsToLoad(chosen: [.display, .chains, .mixer], includesDisplay: false,
                                        includesWindows: false, withoutRestart: false, runningCapture: nil)
        XCTAssertEqual(parts, [.display, .chains])
    }

    func testWithoutRestartKeepsSettingsAndOtherCaptureOut() {
        let other = scene(capture: "B").partsToLoad(chosen: nil, includesDisplay: true, includesWindows: true,
                                                    withoutRestart: true, runningCapture: "A")
        XCTAssertEqual(other, [.display, .windows, .chains])
        let same = scene().partsToLoad(chosen: nil, includesDisplay: true, includesWindows: true,
                                       withoutRestart: true, runningCapture: "A")
        XCTAssertTrue(same.contains(.capture))
        let stopped = scene(capture: "B").partsToLoad(chosen: nil, includesDisplay: true, includesWindows: true,
                                                      withoutRestart: true, runningCapture: nil)
        XCTAssertTrue(stopped.contains(.capture))
    }
}
