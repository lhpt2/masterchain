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

    func testAnalyzeAudioPluginWithSliders() {
        let info = JSFXScanner.analyze("""
        desc:Gain
        slider1:0<-24,24,0.1>Gain (dB)
        slider2:0<0,1,1>-Hidden
        slider3:/presets:none:File
        slider4:mode=0<0,2,1{A,B,C}>Mode
        @sample
        x = a/b; spl0 *= x; // spl comment
        """)
        XCTAssertEqual(info?.visibleSliderCount, 2)
        XCTAssertEqual(info?.hasGraphics, false)
        XCTAssertEqual(info?.isMIDIOnly, false)
    }

    func testAnalyzeGraphicsOnlyPlugin() throws {
        let info = try XCTUnwrap(JSFXScanner.analyze("desc:Scope\n@gfx 400 300\ngfx_line(0,0,1,1);\n@sample\nspl0;"))
        XCTAssertTrue(info.hasGraphics)
        XCTAssertEqual(info.visibleSliderCount, 0)
        let entry = JSFXPluginEntry(path: "/x", name: info.name, folder: "", visibleSliderCount: info.visibleSliderCount,
                                    hasGraphics: info.hasGraphics)
        XCTAssertTrue(entry.needsGraphics)
    }

    func testAnalyzeMIDIOnlyPlugin() {
        let midi = JSFXScanner.analyze("""
        desc:MIDI Transpose
        slider1:0<-12,12,1>Semitones
        @block
        while (midirecv(offs, m1, m2, m3)) ( midisend(offs, m1, m2 + slider1, m3); );
        """)
        XCTAssertEqual(midi?.isMIDIOnly, true)

        let synth = JSFXScanner.analyze("desc:Synth\n@block\nmidirecv(a,b,c,d);\n@sample\nspl0 = osc;")
        XCTAssertEqual(synth?.isMIDIOnly, false)
    }

    func testAudioAccessDetection() {
        XCTAssertTrue(JSFXScanner.containsAudioAccess("spl0 = 1"))
        XCTAssertTrue(JSFXScanner.containsAudioAccess("x = spl(ch)"))
        XCTAssertTrue(JSFXScanner.containsAudioAccess("a+spl12"))
        XCTAssertFalse(JSFXScanner.containsAudioAccess("splitter = 1"))
        XCTAssertFalse(JSFXScanner.containsAudioAccess("myspl0 = 1"))
        XCTAssertFalse(JSFXScanner.containsAudioAccess("obj.spl0 = 1"))
    }
}
