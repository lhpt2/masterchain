@testable import MasterChainCore
import XCTest

final class SceneFadeTests: XCTestCase {
    func testFadersInDBFromTheFloor() {
        XCTAssertEqual(SceneFade.db(-20, 0, 0.5), -10)
        XCTAssertEqual(SceneFade.db(-100, 0, 0.5), -30)
        XCTAssertEqual(SceneFade.db(-20, 0, 1), 0)
        XCTAssertEqual(SceneFade.eased(0.5), 0.5)
        XCTAssertEqual(SceneFade.eased(2), 1)
    }

    func testVolumesAndMutes() {
        let from = [PairVolume(level: 0.2), PairVolume(level: 0.8)]
        let to = [PairVolume(level: 0.6), PairVolume(level: 0.8, muted: true), PairVolume(level: 0.5)]
        let half = SceneFade.volumes(from: from, to: to, t: 0.5)
        XCTAssertEqual(half[0].level, 0.4, accuracy: 1e-9)
        // fading down to the mute, muted only at the end
        XCTAssertEqual(half[1].level, 0.4, accuracy: 1e-9)
        XCTAssertFalse(half[1].muted)
        XCTAssertEqual(half[2], to[2])
        XCTAssertEqual(SceneFade.volumes(from: from, to: to, t: 1), to)
    }

    func testMixesAndSources() {
        let source = MixSource(kind: .input(channel: 0), gainDB: -20)
        var target = source
        target.gainDB = 0
        let mix = InputMix(name: "A", sources: [source], volumeDB: 0, muted: true)
        var goal = mix
        goal.muted = false
        goal.volumeDB = -10
        goal.sources = [target]
        let half = SceneFade.mixes(from: [mix], to: [goal], t: 0.5)[0]
        XCTAssertFalse(half.muted)
        XCTAssertEqual(half.volumeDB, -35) // up from the floor
        XCTAssertEqual(half.sources[0].gainDB, -10)
        XCTAssertEqual(SceneFade.mixes(from: [mix], to: [goal], t: 1), [goal])
        let other = InputMix(name: "new")
        XCTAssertEqual(SceneFade.mixes(from: [mix], to: [other], t: 0.5), [other])
    }

    func testStructureIgnoresLevels() {
        var a = MasterChainScene(name: "a", deviceName: "d", routes: [1, 2], volumes: [PairVolume(level: 1)], chains: [],
                                 chainBypassed: [], autoGain: [], colorCoding: false, pairColors: [:])
        var b = a
        b.volumes = [PairVolume(level: 0.1)]
        XCTAssertEqual(a.structure(of: [.outputs, .chains]), b.structure(of: [.outputs, .chains]))
        b.routes = [2, 1]
        XCTAssertNotEqual(a.structure(of: [.outputs]), b.structure(of: [.outputs]))
        XCTAssertEqual(a.structure(of: [.chains]), b.structure(of: [.chains]))
        a.capture = .init(uid: "x", name: "x")
        XCTAssertNotEqual(a.structure(of: [.capture]), b.structure(of: [.capture]))
    }
}
