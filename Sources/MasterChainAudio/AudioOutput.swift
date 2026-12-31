import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// Where the engine's outputs play (docs/OWN_AGGREGATE.md). `StereoRouter` and the model know
/// only this: the aggregate device plays them itself (`AggregateOutput`), or each interface
/// of the combination on its own clock (`StreamsOutput`).
package protocol AudioOutput: AnyObject, Sendable {
    /// The interfaces play through `streams`: the aggregate holds only the taps.
    var ownStreams: Bool { get }
    #if OWN_STREAMS
        /// The streams playing now (status, latencies).
        var streams: [InterfaceStream] { get }
    #endif
    /// Setup queue, the aggregate made.
    func prepare(engineRate: Double, engineFrames: Int)
    /// Setup queue, the aggregate's I/O started.
    func start()
    /// Engine's audio thread: this cycle's outputs.
    func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64)
    /// Engine's audio thread, before the engine: the interfaces' inputs into `buffers` (one of
    /// `ChannelMaps.discardFrames` per input of the combination).
    func pull(into buffers: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64)
    /// Main thread: interfaces came or went. False: audio has to be set up anew.
    func devicesChanged(then done: @escaping @MainActor () -> Void) -> Bool
    /// Setup queue, the I/O stopped.
    func stop()
}

extension AudioOutput {
    package var ownStreams: Bool { false }
    #if OWN_STREAMS
        package var streams: [InterfaceStream] { [] }
    #endif
    package func prepare(engineRate _: Double, engineFrames _: Int) {}
    package func start() {}
    package func push(_: UnsafeMutablePointer<McOutput>, count _: Int, frames _: Int, hostTime _: UInt64) {}
    package func pull(into _: UnsafeMutablePointer<Float>, frames _: Int, hostTime _: UInt64) {}
    package func devicesChanged(then _: @escaping @MainActor () -> Void) -> Bool { false }
    package func stop() {}
}

/// The aggregate device plays the outputs (its sub-devices drift-compensated by Core Audio).
package final class AggregateOutput: AudioOutput {}
