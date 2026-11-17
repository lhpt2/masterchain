import XCTest
@testable import MasterChainCore

final class RPLTests: XCTestCase {
    func testRoundTrip() {
        var bank = RPL.Bank(name: "MasterChain 10-band EQ")
        bank.set(RPL.Preset(name: "Warm", sliders: [0: 3, 1: 2.5, 10: 1.41, 20: -1.5]))
        bank.set(RPL.Preset(name: "Bass 'n' \"Treble\"", sliders: [0: -12, 9: 12]))
        let text = RPL.serialize(bank)
        XCTAssertTrue(text.hasPrefix("<REAPER_PRESET_LIBRARY \"MasterChain 10-band EQ\"\n"))
        XCTAssertEqual(RPL.parse(text), bank)
    }

    func testSetReplacesByNameAndRemove() {
        var bank = RPL.Bank(name: "b", presets: [RPL.Preset(name: "A", sliders: [0: 1]), RPL.Preset(name: "B", sliders: [:])])
        bank.set(RPL.Preset(name: "A", sliders: [0: 2]))
        XCTAssertEqual(bank.presets.map(\.name), ["A", "B"])
        XCTAssertEqual(bank.presets[0].sliders, [0: 2])
        bank.remove(named: "A")
        XCTAssertEqual(bank.presets.map(\.name), ["B"])
    }

    func testBlobLayoutMatchesYSFX() {
        // 64 values, the name, then 192 more; missing sliders are "-"; NUL at the end.
        let blob = RPL.blob(for: RPL.Preset(name: "My EQ", sliders: [0: 1.5, 64: 2]))
        XCTAssertEqual(blob.last, 0)
        let fields = RPL.tokenize(String(decoding: blob.dropLast(), as: UTF8.self))
        XCTAssertEqual(fields.count, 257)
        XCTAssertEqual(fields[0], "1.5")
        XCTAssertEqual(fields[1], "-")
        XCTAssertEqual(fields[64], "My EQ")
        XCTAssertEqual(fields[65], "2")
    }

    func testReadsREAPERStyleLibrary() {
        // As REAPER writes it: line breaks inside the base64, a name in backticks, and binary
        // serialized data after the NUL byte.
        let text = "3 - 0.25 " + Array(repeating: "-", count: 61).joined(separator: " ") + " Preset"
        let data = Data(text.utf8) + Data([0, 1, 2, 3])
        let base64 = data.base64EncodedString()
        let middle = base64.index(base64.startIndex, offsetBy: 40)
        let library = """
        <REAPER_PRESET_LIBRARY `JS: Some plugin`
          <PRESET `Preset`
            \(base64[..<middle])
            \(base64[middle...])
          >
        >
        """
        let bank = RPL.parse(library)
        XCTAssertEqual(bank?.name, "JS: Some plugin")
        XCTAssertEqual(bank?.presets.first?.name, "Preset")
        XCTAssertEqual(bank?.presets.first?.sliders, [0: 3, 2: 0.25])
    }

    func testNotALibrary() {
        XCTAssertNil(RPL.parse("hello"))
        XCTAssertNil(RPL.parse(""))
    }

    func testNumbers() {
        XCTAssertEqual(RPL.number(1), "1")
        XCTAssertEqual(RPL.number(-0.5), "-0.5")
        XCTAssertEqual(RPL.number(1.41), "1.41")
        XCTAssertEqual(RPL.number(-0.0), "0")
    }

    func testEQPresetSurvivesTheFile() {
        let profile = EQProfile(name: "x", gains: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], preamp: -3)
        let bank = RPL.Bank(name: "EQ", presets: [RPL.Preset(name: "p", sliders: EQPresetSliders.sliders(of: profile))])
        var loaded = EQProfile(name: "y")
        EQPresetSliders.apply(RPL.parse(RPL.serialize(bank))!.presets[0].sliders, to: &loaded)
        XCTAssertEqual(loaded.gains, profile.gains)
        XCTAssertEqual(loaded.qs, profile.qs)
        XCTAssertEqual(loaded.preamp, -3)
    }
}
