import MasterChainCore
import MasterChainRust
import XCTest

/// The Rust EQ against the Swift one (GraphicEQ): same settings and signal, same output.
final class EQComparisonTests: XCTestCase {
    private let frames = 4096

    /// A test signal: a few sines and some noise-like content, in -1…1.
    private func signal(seed: Int) -> [Float] {
        (0..<frames).map { i in
            let t = Float(i)
            return 0.4 * sin(t * 0.013 + Float(seed)) + 0.3 * sin(t * 0.21) + 0.2 * sin(t * 1.7 + Float(seed) * 0.5)
        }
    }

    private func swiftEQ(_ data: [Float], gains: [Double], qs: [Double], preamp: Double, sampleRate: Double) -> [Float] {
        let sections = GraphicEQ.sections(gains: gains, qs: qs, sampleRate: sampleRate)
        var out = data
        var state = [BiquadState](repeating: BiquadState(), count: sections.count)
        out.withUnsafeMutableBufferPointer { buffer in
            GraphicEQ.process(buffer.baseAddress!, stride: 1, frames: buffer.count, sections: sections,
                              state: &state, count: sections.count, preamp: GraphicEQ.decibelsToGain(preamp))
        }
        return out
    }

    private func rustEQ(_ left: [Float], _ right: [Float], gains: [Double], qs: [Double], preamp: Double,
                        sampleRate: Double) -> ([Float], [Float]) {
        let eq = mc_eq_new(gains, qs, preamp, sampleRate)
        defer { mc_eq_free(eq) }
        var l = left
        var r = right
        l.withUnsafeMutableBufferPointer { lb in
            r.withUnsafeMutableBufferPointer { rb in
                mc_eq_process(eq, lb.baseAddress, rb.baseAddress, lb.count)
            }
        }
        return (l, r)
    }

    private func assertClose(_ a: [Float], _ b: [Float], _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, message, file: file, line: line)
        let worst = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(worst, 1e-5, "\(message): largest difference \(worst)", file: file, line: line)
    }

    func testSameOutputForTheBuiltInCurves() {
        let left = signal(seed: 1)
        let right = signal(seed: 2)
        for sampleRate in [44_100.0, 48_000.0, 96_000.0] {
            for curve in EQCurve.allCases {
                let gains = curve.gains
                let qs = GraphicEQ.defaultQs
                let (l, r) = rustEQ(left, right, gains: gains, qs: qs, preamp: -3, sampleRate: sampleRate)
                assertClose(l, swiftEQ(left, gains: gains, qs: qs, preamp: -3, sampleRate: sampleRate), "\(curve) L @ \(sampleRate)")
                assertClose(r, swiftEQ(right, gains: gains, qs: qs, preamp: -3, sampleRate: sampleRate), "\(curve) R @ \(sampleRate)")
            }
        }
    }

    func testSameOutputWithOwnQsAndExtremeGains() {
        let left = signal(seed: 3)
        let gains: [Double] = [12, -12, 6, -6, 3, -3, 12, -12, 9, -9]
        let qs: [Double] = [0.3, 8, 1, 2, 4, 0.5, 3, 6, 1.41, 0.7]
        let (l, _) = rustEQ(left, left, gains: gains, qs: qs, preamp: 0, sampleRate: 48_000)
        assertClose(l, swiftEQ(left, gains: gains, qs: qs, preamp: 0, sampleRate: 48_000), "own Qs")
    }

    func testVersion() {
        XCTAssertFalse(String(cString: mc_version()).isEmpty)
    }
}

/// A JSFX plugin through the shared host: loads, processes, takes slider changes, reports errors;
/// its ysfx instance answers ysfx's own C API (what the app's windows and presets use).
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
}
