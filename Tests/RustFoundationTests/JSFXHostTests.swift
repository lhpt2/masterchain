import MasterChainCore
import MasterChainRust
import XCTest

final class JSFXHostTests: XCTestCase {
    private func write(_ name: String, _ code: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString)-\(name)")
        try code.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testLoadProcessSliders() throws {
        let url = try write("gain.jsfx", "desc:Half\nslider1:0.5<0,1,0.01>Gain\n@gfx 300 200\n@sample\nspl0 *= slider1;\nspl1 *= slider1;\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var error = [CChar](repeating: 0, count: 1024)
        let fx = try XCTUnwrap(mc_jsfx_load(url.path, 48_000, 64, &error, error.count))
        defer { mc_jsfx_free(fx) }
        let handle = try XCTUnwrap(mc_jsfx_handle(fx))
        XCTAssertEqual(String(cString: ysfx_get_name(handle)), "Half")
        XCTAssertTrue(ysfx_slider_exists(handle, 0))
        XCTAssertTrue(ysfx_has_section(handle, ysfx_section_gfx.rawValue))

        var left = [Float](repeating: 1, count: 100)
        var right = [Float](repeating: -1, count: 100)
        mc_jsfx_process(fx, &left, &right, 100)
        XCTAssertEqual(left[99], 0.5, accuracy: 1e-6)
        XCTAssertEqual(right[99], -0.5, accuracy: 1e-6)
        mc_jsfx_set_slider(fx, 0, 0.25)
        mc_jsfx_process(fx, &left, &right, 100)
        XCTAssertEqual(left[0], 0.125, accuracy: 1e-6)
    }

    func testErrorsComeBack() throws {
        let url = try write("bad.jsfx", "desc:Bad\n@sample\nspl0 = (;\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var error = [CChar](repeating: 0, count: 1024)
        XCTAssertNil(mc_jsfx_load(url.path, 48_000, 64, &error, error.count))
        XCTAssertFalse(String(cString: error).isEmpty)
    }

    /// The scan the app uses (`mc_jsfx_scan`), read as the browser reads it.
    func testScanThroughTheCInterface() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mc-scan-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("Utility")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "desc:Gain\n@sample\nspl0*=2;".write(to: sub.appendingPathComponent("gain"), atomically: true, encoding: .utf8)
        try "desc:Compressor\ntags:dynamics\n@init".write(to: root.appendingPathComponent("Comp.jsfx"), atomically: true, encoding: .utf8)
        try "desc:Skipped\n@init".write(to: root.appendingPathComponent("lib.jsfx-inc"), atomically: true, encoding: .utf8)
        let text = try XCTUnwrap(mc_jsfx_scan(root.path + "\n" + root.path, 20_000))
        defer { mc_string_free(text) }
        let entries = JSFXScanner.entries(fromScan: String(cString: text))
        XCTAssertEqual(entries.map(\.name), ["Compressor", "Gain"])
        XCTAssertEqual(entries.map(\.folder), ["", "Utility"])
        XCTAssertEqual(entries.first?.tags, ["dynamics"])
    }
}
