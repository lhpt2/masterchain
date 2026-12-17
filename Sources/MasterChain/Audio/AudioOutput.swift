import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// Where the engine's outputs play (docs/OWN_AGGREGATE.md). `StereoRouter` and the model know
/// only this: the aggregate device plays them itself (`AggregateOutput`), or each interface
/// of the combination on its own clock (`StreamsOutput`).
protocol AudioOutput: AnyObject, Sendable {
    /// The interfaces play through `streams`: the aggregate holds only the taps.
    var ownStreams: Bool { get }
    /// The streams playing now (status, latencies).
    var streams: [InterfaceStream] { get }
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
    var ownStreams: Bool { false }
    var streams: [InterfaceStream] { [] }
    func prepare(engineRate _: Double, engineFrames _: Int) {}
    func start() {}
    func push(_: UnsafeMutablePointer<McOutput>, count _: Int, frames _: Int, hostTime _: UInt64) {}
    func pull(into _: UnsafeMutablePointer<Float>, frames _: Int, hostTime _: UInt64) {}
    func devicesChanged(then _: @escaping @MainActor () -> Void) -> Bool { false }
    func stop() {}
}

/// The aggregate device plays the outputs (its sub-devices drift-compensated by Core Audio).
final class AggregateOutput: AudioOutput {}

/// Each interface of the combination with a stream of its own (none there: the stand-in
/// plays everything); they come and go while the engine plays on.
final class StreamsOutput: AudioOutput, @unchecked Sendable {
    let combination: InterfaceCombination
    private let table = StreamTable()
    /// Setup queue only: the engine's rate and the bridges' fill; nil once stopped.
    private var setup: (rate: Double, target: Int)?

    init(combination: InterfaceCombination) {
        self.combination = combination
    }

    var ownStreams: Bool { true }
    var streams: [InterfaceStream] { table.streams }

    func prepare(engineRate: Double, engineFrames: Int) {
        setup = (engineRate, InterfaceStream.target(for: combination, engineRate: engineRate, engineFrames: engineFrames))
    }

    func start() {
        sync()
    }

    func push(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, frames: Int, hostTime: UInt64) {
        table.push(outputs, count: count, frames: frames, hostTime: hostTime)
    }

    func pull(into buffers: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64) {
        table.pull(into: buffers, frames: frames, hostTime: hostTime)
    }

    func devicesChanged(then done: @escaping @MainActor () -> Void) -> Bool {
        StereoRouter.setupQueue.async { [self] in
            sync()
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
        return true
    }

    func stop() {
        setup = nil
        // The engine writes into them no more: their own I/O stops, then they go.
        for stream in table.takeAll() {
            stream.stop()
            stream.free()
        }
    }

    /// Setup queue: the interfaces there now get their streams, the gone ones lose theirs
    /// (also back under another device ID: unplugged and plugged in again); the stand-in
    /// only while none is there.
    private func sync() {
        guard let setup else { return }
        let present = combination.presentUIDs
        let gone = table.remove(table.streams.filter {
            $0.fold ? !present.isEmpty : !present.contains($0.uid) || CA.deviceID(forUID: $0.uid) != $0.deviceID
        })
        if !gone.isEmpty {
            StreamTable.settle()
            for stream in gone {
                stream.stop()
                stream.free()
            }
        }
        let playing = Set(table.streams.map(\.uid))
        var new = present.filter { !playing.contains($0) }
            .compactMap { InterfaceStream.make(uid: $0, combination: combination, engineRate: setup.rate, target: setup.target) }
        if present.isEmpty, !table.streams.contains(where: \.fold),
           let standIn = InterfaceStream.standIn(engineRate: setup.rate, target: setup.target)
        {
            new.append(standIn)
        }
        // Each on its own: one that won't start stays out, the others play.
        for stream in new {
            do {
                try stream.start()
                table.insert(stream)
            } catch {
                stream.stop()
                stream.free()
                Log.audio.note("the stream of %@ did not start: %@", stream.uid, error.localizedDescription)
            }
        }
        Log.audio.note("own output streams now: %ld interfaces", table.streams.count)
    }
}
