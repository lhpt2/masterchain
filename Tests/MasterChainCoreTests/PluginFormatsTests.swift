import XCTest
@testable import MasterChainCore

final class PluginFormatsTests: XCTestCase {
    func testSamePlugin() {
        XCTAssertTrue(PluginFormats.isSamePlugin(name: "TDR Kotelnikov", vendor: "Tokyo Dawn Labs",
                                                 clapName: "TDR Kotelnikov", clapVendor: "Tokyo Dawn Labs", clapID: "com.tokyodawn.kotelnikov"))
        // Not installed (no vendor known): the ID names it.
        XCTAssertTrue(PluginFormats.isSamePlugin(name: "TDR Kotelnikov", vendor: "Tokyo Dawn Labs",
                                                 clapName: "TDR Kotelnikov", clapVendor: nil, clapID: "com.tokyodawn.kotelnikov"))
        XCTAssertTrue(PluginFormats.isSamePlugin(name: "Surge XT Effects", vendor: "Surge Synth Team",
                                                 clapName: "Surge XT Effects", clapVendor: "Surge Synth Team", clapID: "org.surge-synth-team.surge-xt-fx"))
        XCTAssertFalse(PluginFormats.isSamePlugin(name: "Compressor", vendor: "Vendor A",
                                                  clapName: "Compressor", clapVendor: "Vendor B", clapID: "b.compressor"))
        XCTAssertFalse(PluginFormats.isSamePlugin(name: "Reverb", vendor: "X", clapName: "Delay", clapVendor: "X", clapID: "x.delay"))
    }

    func testJUCEStateBothWays() throws {
        let juce = Data([1, 2, 3, 250])
        let au = try XCTUnwrap(PluginFormats.audioUnitState(fromCLAPState: juce, type: 0x6175_6678, subtype: 1, manufacturer: 0xFFFF_FFFF, name: "X"))
        XCTAssertEqual(PluginFormats.clapState(fromAudioUnitState: au), juce)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: au, format: nil) as? [String: Any])
        XCTAssertEqual(plist["version"] as? Int, 0)
        XCTAssertEqual(plist["manufacturer"] as? Int, -1)
        // Not a JUCE plugin's state: nothing to carry over.
        let other = try PropertyListSerialization.data(fromPropertyList: ["version": 0, "data": Data([9])], format: .binary, options: 0)
        XCTAssertNil(PluginFormats.clapState(fromAudioUnitState: other))
        XCTAssertNil(PluginFormats.clapState(fromAudioUnitState: Data("nonsense".utf8)))
    }

    func testParametersByNameAndShare() {
        let source = [PluginFormats.Parameter(name: "Threshold (dB)", min: -60, max: 0, value: -30),
                      PluginFormats.Parameter(name: "Mix", min: 0, max: 100, value: 25)]
        let target = [PluginFormats.Parameter(name: "mix", min: 0, max: 1, value: 1),
                      PluginFormats.Parameter(name: "Threshold dB", min: 0, max: 1, value: 0),
                      PluginFormats.Parameter(name: "Other", min: 0, max: 1, value: 0)]
        XCTAssertEqual(PluginFormats.transfer(from: source, to: target), [0: 0.25, 1: 0.5])
    }
}
