@testable import MasterChainCore
import XCTest

final class JSFXScannerTests: XCTestCase {
    /// Finding and analyzing plugins is tested in the Rust foundation (core/src/jsfx.rs); here
    /// reading its result and the browser's lists.
    func testEntriesFromScan() {
        let text = "/a/Comp.jsfx\tCompressor\t\tdynamics comp\t3\t0\t0\t0\n/a/Utility/gain\tGain\tUtility\t\t1\t1\t0\t1\n"
        let entries = JSFXScanner.entries(fromScan: text)
        XCTAssertEqual(entries.map(\.name), ["Compressor", "Gain"])
        XCTAssertEqual(entries.map(\.folder), ["", "Utility"])
        XCTAssertEqual(entries[0].tags, ["dynamics", "comp"])
        XCTAssertEqual(entries[0].visibleSliderCount, 3)
        XCTAssertTrue(entries[1].hasGraphics)
        XCTAssertTrue(entries[1].isInstrument)
        XCTAssertFalse(entries[1].isAudioEffect)
        XCTAssertEqual(JSFXScanner.entries(fromScan: "").count, 0)
    }

    func testNeedsGraphics() {
        XCTAssertTrue(JSFXPluginEntry(path: "/x", name: "Scope", folder: "", visibleSliderCount: 0, hasGraphics: true).needsGraphics)
        XCTAssertFalse(JSFXPluginEntry(path: "/x", name: "EQ", folder: "", visibleSliderCount: 2, hasGraphics: true).needsGraphics)
    }

    func testReaperFolder() {
        let home = URL(fileURLWithPath: "/Users/test")
        XCTAssertEqual(JSFXScanner.reaperEffectsFolder(home: home), "/Users/test/Library/Application Support/REAPER/Effects")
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

    func testCategoriesAndFolders() {
        let entries = [
            JSFXPluginEntry(path: "/a", name: "A", folder: "Saike", tags: ["Dynamics", "compressor"]),
            JSFXPluginEntry(path: "/b", name: "B", folder: "Saike", tags: ["dynamics"]),
            JSFXPluginEntry(path: "/c", name: "C", folder: "", tags: ["eq"]),
        ]
        let categories = JSFXScanner.categories(of: entries)
        XCTAssertEqual(categories.first?.name, "dynamics")
        XCTAssertEqual(categories.first?.count, 2)
        XCTAssertEqual(Set(categories.map(\.name)), ["dynamics", "compressor", "eq"])
        XCTAssertEqual(JSFXScanner.folders(of: entries).map(\.name), ["", "Saike"])
        XCTAssertEqual(JSFXScanner.folders(of: entries).last?.count, 2)
    }
}
