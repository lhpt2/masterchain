@testable import MasterChainCore
import XCTest

final class GroupFadersTests: XCTestCase {
    private let source = MixSource(kind: .input(channel: 0), gainDB: -3)
    private lazy var music = InputMix(name: "Music", sources: [source], volumeDB: -6)
    private let voice = InputMix(name: "Voice", volumeDB: 0)
    private lazy var faders = Faders(mixes: [music, voice], volumes: [PairVolume(level: 1), PairVolume(level: 0.5)])

    func testOutputStripIDRoundTrip() {
        XCTAssertEqual(OutputStripID.id(3).uuidString, "0000FFFF-0000-0000-0000-000000000003")
        XCTAssertEqual(OutputStripID.pair(of: OutputStripID.id(41)), 41)
        XCTAssertNil(OutputStripID.pair(of: UUID()))
    }

    func testFindsStrips() {
        XCTAssertEqual(faders.strip(music.id), .mix(0))
        XCTAssertEqual(faders.strip(voice.id), .mix(1))
        XCTAssertEqual(faders.strip(source.id), .source(mix: 0, index: 0))
        XCTAssertEqual(faders.strip(OutputStripID.id(1)), .output(1))
        // An output pair that isn't there (fewer channels now), something unknown.
        XCTAssertNil(faders.strip(OutputStripID.id(2)))
        XCTAssertNil(faders.strip(UUID()))
    }

    func testDB() {
        XCTAssertEqual(faders.db(of: music.id), -6)
        XCTAssertEqual(faders.db(of: source.id), -3)
        XCTAssertEqual(faders.db(of: OutputStripID.id(0)), Volume.decibels(forLevel: 1))
        XCTAssertNil(faders.db(of: UUID()))
    }

    func testSetDBClampsEachToItsRange() {
        var faders = self.faders
        faders.setDB(-100, of: [music.id, source.id])
        XCTAssertEqual(faders.mixes[0].volumeDB, InputMix.volumeRange.lowerBound)
        XCTAssertEqual(faders.mixes[0].sources[0].gainDB, MixSource.gainRange.lowerBound)
        faders.setDB(40, of: [voice.id])
        XCTAssertEqual(faders.mixes[1].volumeDB, InputMix.volumeRange.upperBound)
    }

    func testSetDBOfAnOutputSetsItsLevel() {
        var faders = self.faders
        faders.setDB(-12, of: [OutputStripID.id(1)])
        XCTAssertEqual(faders.volumes[1].level, Volume.level(forDecibels: -12))
        XCTAssertEqual(faders.volumes[0].level, 1)
    }

    func testSetDBFollowsLinks() {
        let link = MixerGroup(name: "Link 1", kind: .link, members: [music.id, OutputStripID.id(0)])
        let mute = MixerGroup(name: "Mute 1", kind: .mute, members: [music.id, voice.id])
        var faders = self.faders
        faders.setDB(-9, of: music.id, linkedBy: [link, mute])
        XCTAssertEqual(faders.mixes[0].volumeDB, -9)
        XCTAssertEqual(faders.volumes[0].level, Volume.level(forDecibels: -9))
        // A mute group links nothing.
        XCTAssertEqual(faders.mixes[1].volumeDB, 0)
        // Unknown members change nothing.
        let before = faders
        faders.setDB(3, of: UUID(), linkedBy: [link])
        XCTAssertEqual(faders, before)
    }

    func testAVCAFaderMovesTheOthersByAsMuch() {
        var link = MixerGroup(name: "Link 1", kind: .link, members: [music.id, voice.id])
        var groups = [link]
        groups.setVCA(music.id, true)
        XCTAssertTrue(groups.isVCA(music.id))
        XCTAssertFalse(groups.isVCA(voice.id))
        var faders = self.faders
        faders.setDB(-10, of: [voice.id])
        // VCA: music from -6 to -12 moves voice from -10 to -16.
        faders.setDB(-12, of: music.id, linkedBy: groups)
        XCTAssertEqual(faders.mixes[0].volumeDB, -12)
        XCTAssertEqual(faders.mixes[1].volumeDB, -16)
        // Voice (mimic) moved from -16 to -13: music, a VCA fader, follows by as much (-9).
        faders.setDB(-13, of: voice.id, linkedBy: groups)
        XCTAssertEqual(faders.mixes[0].volumeDB, -9)
        // Both mimic: to the same value.
        groups.setVCA(music.id, false)
        faders.setDB(-3, of: voice.id, linkedBy: groups)
        XCTAssertEqual(faders.mixes[0].volumeDB, -3)
        groups.setVCA(music.id, true)
        // Stored and read back with it; a stored group from before it reads as mimic.
        link = groups[0]
        let data = try? JSONEncoder().encode([link])
        XCTAssertEqual(MixerGroup.decodeAll(data), [link])
        let old = Data(#"[{"id":"\#(UUID().uuidString)","name":"L","kind":"link","members":[],"muted":false}]"#.utf8)
        XCTAssertEqual(MixerGroup.decodeAll(old).first?.vcaMembers, [])
    }

    func testOutputStripsInTheOrderDragged() {
        XCTAssertEqual(OutputStripOrder.ordered([0, 1, 2, 3], by: []), [0, 1, 2, 3])
        let order = OutputStripOrder.moving(3, before: 1, in: [0, 1, 2, 3], order: [])
        XCTAssertEqual(OutputStripOrder.ordered([0, 1, 2, 3], by: order), [0, 3, 1, 2])
        // Dragged to the right: after the one dropped on (a neighbour swaps places).
        XCTAssertEqual(OutputStripOrder.moving(0, before: 1, in: [0, 1, 2], order: []), [1, 0, 2])
        // To the end; a pair not shown now keeps its place after them.
        let end = OutputStripOrder.moving(0, before: nil, in: [0, 1, 3], order: order)
        XCTAssertEqual(OutputStripOrder.ordered([0, 1, 2, 3], by: end), [3, 1, 0, 2])
        // New pairs after those ordered.
        XCTAssertEqual(OutputStripOrder.ordered([0, 1, 2, 3, 4], by: [3, 1]), [3, 1, 0, 2, 4])
    }

    func testPlayingMutesMixesAndSources() {
        let groups = [MixerGroup(name: "Mute 1", kind: .mute, members: [voice.id, source.id], muted: true),
                      MixerGroup(name: "Mute 2", kind: .mute, members: [music.id], muted: false)]
        XCTAssertTrue(groups.playing(voice).muted)
        let playing = groups.playing(music)
        XCTAssertFalse(playing.muted)
        XCTAssertTrue(playing.sources[0].muted)
    }

    func testPlayingMutesOutputs() {
        let volumes = [PairVolume(), PairVolume()]
        XCTAssertEqual([MixerGroup]().playing(volumes), volumes)
        let groups = [MixerGroup(name: "Mute 1", kind: .mute, members: [OutputStripID.id(1)], muted: true)]
        XCTAssertEqual(groups.playing(volumes).map(\.muted), [false, true])
        // A link doesn't mute.
        let link = [MixerGroup(name: "Link 1", kind: .link, members: [OutputStripID.id(1)], muted: true)]
        XCTAssertEqual(link.playing(volumes), volumes)
    }
}
