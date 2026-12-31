@testable import MasterChainCore
import XCTest

final class OutputLatencyTests: XCTestCase {
    func testFramesAndMilliseconds() {
        XCTAssertEqual(DelayMath.frames(ms: 2.5, rate: 48000), 120)
        XCTAssertEqual(DelayMath.frames(ms: 0.01, rate: 48000), 0)
        XCTAssertEqual(DelayMath.ms(frames: 480, rate: 48000), 10)
        XCTAssertEqual(DelayMath.ms(frames: 480, rate: 0), 0)
    }

    /// An interface reporting at 44.1 kHz while the engine runs at 48 kHz.
    func testEngineFrames() {
        XCTAssertEqual(DelayMath.engineFrames(441, interfaceRate: 44100, engineRate: 48000), 480)
        XCTAssertEqual(DelayMath.engineFrames(100.6, interfaceRate: nil, engineRate: 48000), 101)
        XCTAssertEqual(DelayMath.engineFrames(441, interfaceRate: 0, engineRate: 48000), 441)
        XCTAssertEqual(DelayMath.engineFrames(441, interfaceRate: 44100, engineRate: 0), 441)
    }

    /// The latest outputs: a whole interface, or some of its outputs.
    func testReferences() {
        let outputs = [DelayMath.Output("a", 0), DelayMath.Output("a", 1), DelayMath.Output("b", 0), DelayMath.Output("b", 1)]
        let delays = [DelayMath.Output("a", 0): 5.0, DelayMath.Output("a", 1): 5, DelayMath.Output("b", 0): 5, DelayMath.Output("b", 1): 8]
        XCTAssertEqual(DelayMath.references(outputs) { delays[$0]! },
                       [DelayMath.Reference(uid: "a", indices: nil), DelayMath.Reference(uid: "b", indices: [0])])
        XCTAssertEqual(DelayMath.references([]) { _ in 0 }, [])
    }

    func testOutputName() {
        XCTAssertEqual(DelayMath.outputName(0, channelNames: ["1 Main L"]), "1 Main L")
        XCTAssertEqual(DelayMath.outputName(1, channelNames: ["L", "R"]), "2 R")
        XCTAssertEqual(DelayMath.outputName(5, channelNames: []), "6")
    }

    func testOutputLatency() {
        let latency = OutputLatency(rate: 48000, inputFrames: 48, bufferFrames: 240, interfaceFrames: 96, pluginsMS: 1.5, delayMS: 2)
        XCTAssertEqual(latency.inputMS, 1)
        XCTAssertEqual(latency.buffersMS, 10)
        XCTAssertEqual(latency.interfaceMS, 2)
        XCTAssertEqual(latency.totalMS, 16.5, accuracy: 1e-9)
        // A buffer size not known yet counts nothing.
        XCTAssertEqual(OutputLatency(rate: 48000, inputFrames: 0, bufferFrames: -1, interfaceFrames: 0, pluginsMS: 0, delayMS: 0).totalMS, 0)
    }
}
