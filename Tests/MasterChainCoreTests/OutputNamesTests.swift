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
        XCTAssertEqual(name(0, ["1: HDMI L (n/a)", "2: HDMI R (n/a)"]), "HDMI L/R (n/a)")
        XCTAssertEqual(name(0, ["1: Out (n/a)", "2: Out (n/a)"]), "Out / Out (n/a)")
        // A channel only numbered by the driver: the interface's name and the number.
        XCTAssertEqual(name(0, ["1: Scarlett 1 (n/a)", "2: Scarlett 2 (n/a)"]), "Scarlett 1/2 (n/a)")
        // Only numbered: the mark alone (the pair's numbers go in front of it).
        XCTAssertEqual(name(1, ["a", "b", "Output 3 (empty)", "Output 4 (empty)"]), "(empty)")
        // One of them: each side as it is, a mark with its channel's number.
        XCTAssertEqual(name(0, ["1: Main L", "Output 2 (empty)"]), "Main L / 2 (empty)")
        XCTAssertEqual(name(0, ["Output 1 (n/a)", "Output 2"]), "1 (n/a) / 2")
        XCTAssertEqual(name(0, ["1: HDMI L (n/a)", "2: Studio R"]), "HDMI L (n/a) / Studio R")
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
