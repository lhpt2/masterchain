@testable import MasterChainCore
import XCTest

final class OutputNamesTests: XCTestCase {
    private func name(_ pair: Int, _ names: [String]) -> String? {
        OutputNames.pairName(pair, channelNames: names) { "Output \($0)" }
    }

    /// Only numbered: no name.
    func testNumberedOnly() {
        XCTAssertNil(name(0, ["Output 1", "Output 2"]))
        XCTAssertNil(name(0, []))
    }

    /// A shared beginning up to a word's end: once.
    func testSharedBeginning() {
        XCTAssertEqual(name(0, ["1: Main L", "2: Main R"]), "Main L/R")
        XCTAssertEqual(name(1, ["1: a", "2: b", "3: Monitor Left", "4: Monitor Right"]), "Monitor Left/Right")
    }

    /// The same mark after both (an interface not there): once, at the end.
    func testSharedMark() {
        XCTAssertEqual(name(0, ["1: HDMI L (not there)", "2: HDMI R (not there)"]), "HDMI L/R (not there)")
        XCTAssertEqual(name(0, ["1: Out (not there)", "2: Out (not there)"]), "Out / Out (not there)")
        // Only numbered: the mark alone (the pair's numbers go in front of it).
        XCTAssertEqual(name(1, ["a", "b", "Output 3 (placeholder)", "Output 4 (placeholder)"]), "(placeholder)")
    }

    /// A mono output: its left channel's name alone.
    func testMono() {
        XCTAssertEqual(OutputNames.pairName(1, channelNames: ["1: a", "2: b", "3: Sub", "Output 4"], mono: true) { "Output \($0)" }, "Sub")
        XCTAssertNil(OutputNames.pairName(0, channelNames: ["Output 1", "2: Placeholder"], mono: true) { "Output \($0)" })
    }

    /// Not cut inside a word, nor after a beginning too short.
    func testNoSharedWord() {
        XCTAssertEqual(name(0, ["Left", "Lefty"]), "Left / Lefty")
        XCTAssertEqual(name(0, ["A L", "A R"]), "A L / A R")
    }

    /// One named, the other by its number; an odd last channel alone.
    func testPartlyNamedAndOdd() {
        XCTAssertEqual(name(0, ["1: Sub", "Output 2"]), "Sub / 2")
        XCTAssertEqual(name(1, ["Output 1", "Output 2", "3: Center"]), "Center")
    }

    func testMirroredPoints() {
        typealias Bit = InputMix.RouteBit
        XCTAssertEqual(Bit.mirrored(Bit.straight), Bit.swapped)
        XCTAssertEqual(Bit.mirrored(Bit.swapped), Bit.straight)
        XCTAssertEqual(Bit.mirrored(Bit.leftToLeft | Bit.rightToLeft), Bit.leftToRight | Bit.rightToRight)
        XCTAssertEqual(Bit.mirrored(0), 0)
    }
}
