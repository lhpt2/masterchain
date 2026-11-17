import XCTest
@testable import MultiStereoCore

final class JSFXScannerTests: XCTestCase {
    func testParseHeader() {
        let text = """
        // (C) someone
        desc: Simple Gain
        tags: utility gain
        slider1:0<-24,24,0.1>Gain (dB)
        @init
        desc:not a header
        """
        let parsed = JSFXScanner.parseHeader(text)
        XCTAssertEqual(parsed?.name, "Simple Gain")
        XCTAssertEqual(parsed?.tags, ["utility", "gain"])
    }

    func testHeaderWithoutDescIsNoPlugin() {
        XCTAssertNil(JSFXScanner.parseHeader("// just a library\nfunction f() ( 1; );"))
        XCTAssertNil(JSFXScanner.parseHeader("desc:\n@init"))
    }

    func testDescAfterCodeSectionIsIgnored() {
        XCTAssertNil(JSFXScanner.parseHeader("@init\ndesc:Late"))
    }

    func testReaperFolder() {
        let home = URL(fileURLWithPath: "/Users/test")
        XCTAssertEqual(JSFXScanner.reaperEffectsFolder(home: home), "/Users/test/Library/Application Support/REAPER/Effects")
    }

    func testScanFindsPluginsAndSkipsOtherFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jsfx-scan-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("Utility")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func write(_ name: String, in dir: URL, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("gain", in: sub, "desc:Gain\n@sample\nspl0*=2;")
        try write("Comp.jsfx", in: root, "desc:Compressor\ntags:dynamics\n@init")
        try write("lib.jsfx-inc", in: root, "desc:Should be skipped\n@init")
        try write("readme", in: root, "Just some text")
        try write(".hidden", in: root, "desc:Hidden\n@init")
        try Data([0, 1, 2, 0x64, 0x65]).write(to: root.appendingPathComponent("binary"))

        // Listing the same folder twice must not duplicate entries; missing folders are skipped.
        let entries = JSFXScanner.scan(folders: [root.path, root.path, root.appendingPathComponent("missing").path])
        XCTAssertEqual(entries.map(\.name), ["Compressor", "Gain"])
        XCTAssertEqual(entries.map(\.folder), ["", "Utility"])
        XCTAssertEqual(entries.first?.tags, ["dynamics"])
    }

    func testFilter() {
        let entries = [
            JSFXPluginEntry(path: "/a/Saike/bass", name: "Bass Enhancer", folder: "Saike", tags: ["eq"]),
            JSFXPluginEntry(path: "/a/Utility/gain", name: "Gain", folder: "Utility"),
        ]
        XCTAssertEqual(JSFXScanner.filter(entries, query: "").count, 2)
        XCTAssertEqual(JSFXScanner.filter(entries, query: "saike").map(\.name), ["Bass Enhancer"])
        XCTAssertEqual(JSFXScanner.filter(entries, query: "EQ bass").map(\.name), ["Bass Enhancer"])
        XCTAssertEqual(JSFXScanner.filter(entries, query: "gain").map(\.name), ["Gain"])
        XCTAssertEqual(JSFXScanner.filter(entries, query: "nothing").count, 0)
    }
}
