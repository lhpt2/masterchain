@testable import MasterChainCore
import XCTest

final class PairColoringTests: XCTestCase {
    func testStandardGoesRound() {
        XCTAssertEqual(PairColoring.standard(for: 0), "blue")
        XCTAssertEqual(PairColoring.standard(for: 7), "red")
        XCTAssertEqual(PairColoring.standard(for: 8), "blue")
        XCTAssertEqual(PairColoring.standard(for: -1), "red")
    }

    func testAutomaticWithoutDistinctIsThePresetInTurn() {
        XCTAssertEqual(PairColoring.automatic(index: 2, count: 4, distinct: false), .preset("green"))
    }

    /// Neighbours half the wheel apart: 0, ½, ¼, ¾ for four.
    func testAutomaticDistinctSpreadsTheHues() {
        let hues = (0 ..< 4).map { index -> Double in
            guard case let .hsb(hue, saturation, brightness) = PairColoring.automatic(index: index, count: 4, distinct: true)
            else { XCTFail("not hsb"); return -1 }
            XCTAssertEqual(saturation, 0.7)
            XCTAssertEqual(brightness, 0.9)
            return hue
        }
        XCTAssertEqual(hues, [0, 0.5, 0.25, 0.75])
        XCTAssertEqual(PairColoring.automatic(index: 1, count: 5, distinct: true), .hsb(hue: 0.6, saturation: 0.7, brightness: 0.9))
    }

    /// Past twelve, every third is darker.
    func testAutomaticDistinctDarkerRound() {
        XCTAssertEqual(PairColoring.automatic(index: 2, count: 13, distinct: true),
                       .hsb(hue: 1.0 / 13, saturation: 0.85, brightness: 0.65))
        XCTAssertEqual(PairColoring.automatic(index: 3, count: 13, distinct: true),
                       .hsb(hue: 8.0 / 13, saturation: 0.7, brightness: 0.9))
        XCTAssertEqual(PairColoring.automatic(index: 2, count: 12, distinct: true),
                       .hsb(hue: 1.0 / 12, saturation: 0.7, brightness: 0.9))
    }

    func testAutomaticWithNoEntitiesDoesNotDivideByZero() {
        XCTAssertEqual(PairColoring.automatic(index: 0, count: 0, distinct: true), .hsb(hue: 0, saturation: 0.7, brightness: 0.9))
    }

    func testShadeCustomPresetOrAutomatic() {
        XCTAssertEqual(PairColoring.shade(saved: "#FF0080", index: 0, count: 1, distinct: false),
                       .rgb(red: 1, green: 0, blue: 128.0 / 255))
        XCTAssertEqual(PairColoring.shade(saved: "teal", index: 0, count: 1, distinct: true), .preset("teal"))
        XCTAssertEqual(PairColoring.shade(saved: nil, index: 1, count: 3, distinct: false), .preset("orange"))
        // Something unknown saved (an older or broken file): automatic.
        XCTAssertEqual(PairColoring.shade(saved: "mauve", index: 1, count: 3, distinct: false), .preset("orange"))
    }

    func testPresetChoice() {
        XCTAssertEqual(PairColoring.presetChoice(saved: nil, index: 3, distinct: false), "pink")
        XCTAssertNil(PairColoring.presetChoice(saved: nil, index: 3, distinct: true))
        XCTAssertEqual(PairColoring.presetChoice(saved: "red", index: 3, distinct: true), "red")
        XCTAssertNil(PairColoring.presetChoice(saved: "#112233", index: 3, distinct: false))
    }

    func testHexRoundTrip() {
        XCTAssertEqual(PairColoring.hex(red: 1, green: 0.5, blue: 0), "#FF8000")
        XCTAssertEqual(PairColoring.hex(red: 1.2, green: -0.1, blue: 0), "#FF0000")
        let rgb = PairColoring.rgb(hex: "#1A2B3C")
        XCTAssertEqual(rgb?.red, 0x1A / 255.0)
        XCTAssertEqual(rgb?.green, 0x2B / 255.0)
        XCTAssertEqual(rgb?.blue, 0x3C / 255.0)
        XCTAssertEqual(PairColoring.hex(red: rgb!.red, green: rgb!.green, blue: rgb!.blue), "#1A2B3C")
    }

    func testHexRejectsOtherText() {
        for text in ["blue", "#12345", "#1234567", "123456", "#12345G", "#+12345"] {
            XCTAssertNil(PairColoring.rgb(hex: text), text)
        }
    }
}
