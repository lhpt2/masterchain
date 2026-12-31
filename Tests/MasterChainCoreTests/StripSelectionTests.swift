@testable import MasterChainCore
import XCTest

final class StripSelectionTests: XCTestCase {
    private let mic = MixSource(kind: .input(channel: 0))
    private let others = MixSource(kind: .others)
    private let guitar = MixSource(kind: .input(channel: 1))
    private lazy var mix = InputMix(name: "Band", sources: [mic, others, guitar])
    private lazy var order = StripRef.order(mixes: [mix], outputs: [0, 1])

    func testOrderLeavesOutOthers() {
        XCTAssertEqual(order, [.source(mix: mix.id, source: mic.id, strip: nil), .source(mix: mix.id, source: guitar.id, strip: nil),
                               .mix(mix.id), .output(0), .output(1)])
    }

    func testGroupMember() {
        XCTAssertEqual(StripRef.source(mix: mix.id, source: mic.id, strip: nil).groupMember, mic.id)
        XCTAssertEqual(StripRef.mix(mix.id).groupMember, mix.id)
        XCTAssertEqual(StripRef.output(2).groupMember, OutputStripID.id(2))
    }

    func testPlainClickMarksOnlyItUnseen() {
        var selection = StripSelection(strips: [.output(0), .output(1)])
        selection.click([.mix(mix.id)], command: false, shift: false, order: order)
        XCTAssertEqual(selection.strips, [.mix(mix.id)])
        XCTAssertEqual(selection.anchor, .mix(mix.id))
        XCTAssertFalse(selection.shows(.mix(mix.id)))
    }

    func testCommandClickAddsAndTakesOut() {
        var selection = StripSelection()
        selection.click([.output(0)], command: false, shift: false, order: order)
        selection.click([.output(1)], command: true, shift: false, order: order)
        XCTAssertEqual(selection.strips, [.output(0), .output(1)])
        XCTAssertTrue(selection.shows(.output(0)))
        selection.click([.output(0)], command: true, shift: false, order: order)
        XCTAssertEqual(selection.strips, [.output(1)])
        XCTAssertEqual(selection.anchor, .output(0))
    }

    /// ⇧ marks the range from the anchor, either way, and keeps the anchor.
    func testShiftClickMarksTheRange() {
        var selection = StripSelection()
        selection.click([.output(1)], command: false, shift: false, order: order)
        selection.click([.source(mix: mix.id, source: guitar.id, strip: nil)], command: false, shift: true, order: order)
        XCTAssertEqual(selection.strips, [.source(mix: mix.id, source: guitar.id, strip: nil), .mix(mix.id), .output(0), .output(1)])
        XCTAssertEqual(selection.anchor, .output(1))
        XCTAssertEqual(selection.ordered(order).first, .source(mix: mix.id, source: guitar.id, strip: nil))
    }

    /// Without an anchor (or one that's gone), ⇧ is a plain click.
    func testShiftClickWithoutAnchor() {
        var selection = StripSelection(strips: [.output(0)], anchor: .mix(UUID()))
        selection.click([.output(1)], command: false, shift: true, order: order)
        XCTAssertEqual(selection.strips, [.output(1)])
    }

    /// A multichannel source: a strip per column, no place in a group for one.
    func testOrderOfAMultichannelSource() {
        var surround = MixSource(kind: .input(channel: 2))
        surround.chosenChannels = 4
        let band = InputMix(name: "Surround", sources: [surround])
        let columns = (0 ..< 4).map { StripRef.source(mix: band.id, source: surround.id, strip: $0) }
        XCTAssertEqual(StripRef.order(mixes: [band], outputs: []), columns + [.mix(band.id)])
        XCTAssertNil(columns[0].groupMember)
    }

    /// ⌘ on a multichannel source's head: all its columns, or (all marked) none of them.
    func testCommandClickOnSeveral() {
        let a = StripRef.source(mix: mix.id, source: mic.id, strip: 0), b = StripRef.source(mix: mix.id, source: mic.id, strip: 1)
        var selection = StripSelection(strips: [a])
        selection.click([a, b], command: true, shift: false, order: [a, b])
        XCTAssertEqual(selection.strips, [a, b])
        XCTAssertEqual(selection.anchor, b)
        selection.click([a, b], command: true, shift: false, order: [a, b])
        XCTAssertEqual(selection.strips, [])
    }

    func testColumnChange() {
        var before = MixSource(kind: .input(channel: 2))
        before.chosenChannels = 4
        var after = before
        after.setStripGainDB(1, -5)
        after.toggleStripMute(1)
        XCTAssertEqual(StripChange.between(before, after, strip: 1), StripChange(db: -5, mute: true))
        XCTAssertNil(StripChange.between(before, after, strip: 2))

        var other = before
        StripChange(db: 100, mute: true).apply(to: &other, strip: 3)
        XCTAssertEqual(other.stripGainDB(3), MixSource.gainRange.upperBound)
        XCTAssertEqual(other.mutedStrips, [3])
        // Muting what is muted already doesn't turn it on again.
        StripChange(mute: true).apply(to: &other, strip: 3)
        XCTAssertEqual(other.mutedStrips, [3])
        XCTAssertEqual(other.gainDB, before.gainDB)
    }

    func testChangeBetweenSources() {
        var after = mic
        XCTAssertNil(StripChange.between(mic, after))
        after.gainDB = mic.gainDB - 4
        after.muted = true
        XCTAssertEqual(StripChange.between(mic, after), StripChange(db: -4, mute: true))
    }

    func testChangeBetweenMixesAndOutputs() {
        var after = mix
        after.pan = 0.5
        after.solo = true
        XCTAssertEqual(StripChange.between(mix, after), StripChange(solo: true, pan: 0.5))
        let before = PairVolume(level: Volume.level(forDecibels: -10))
        var louder = before
        louder.level = Volume.level(forDecibels: -4)
        louder.mono = true
        let change = StripChange.between(before, louder)
        XCTAssertEqual(change?.db ?? 0, 6, accuracy: 1e-9)
        XCTAssertEqual(change?.mono, true)
        XCTAssertNil(change?.mute)
    }

    /// The level moves by the same dB, each within its own range; the rest is set.
    func testApply() {
        let change = StripChange(db: 20, mute: true, solo: true, pan: -1, mono: true)
        var source = MixSource(kind: .input(channel: 0), gainDB: 0)
        change.apply(to: &source)
        XCTAssertEqual(source.gainDB, MixSource.gainRange.upperBound)
        XCTAssertTrue(source.muted && source.solo)
        XCTAssertEqual(source.pan, -1)

        var band = InputMix(name: "Band", volumeDB: -30)
        change.apply(to: &band)
        XCTAssertEqual(band.volumeDB, -10)
        XCTAssertTrue(band.muted && band.solo)

        var volume = PairVolume(level: Volume.level(forDecibels: -6))
        change.apply(to: &volume)
        XCTAssertEqual(volume.level, Volume.level(forDecibels: Volume.decibelRange.upperBound))
        XCTAssertTrue(volume.muted && volume.mono)
    }

    func testEmptyChangeDoesNothing() {
        var band = mix
        StripChange().apply(to: &band)
        XCTAssertEqual(band, mix)
        XCTAssertTrue(StripChange().isEmpty)
    }
}
