import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// Reading the meters: each reader (the windows, remote control) gets the highest peak since its own
/// last read.
extension StereoRouter {
    /// Fresh peaks of a meter given to every reader; the asking reader's highest since its last
    /// read returned (and cleared).
    private func share(_ key: String, _ peaks: (left: Float, right: Float), with reader: MeterReader) -> (left: Float, right: Float) {
        for r in MeterReader.allCases {
            let old = meterBacklog[r]?[key] ?? (0, 0)
            meterBacklog[r, default: [:]][key] = (max(old.left, peaks.left), max(old.right, peaks.right))
        }
        let mine = meterBacklog[reader]?[key] ?? (0, 0)
        meterBacklog[reader]?[key] = (0, 0)
        return mine
    }

    /// Main thread: a capture's peaks as captured (by its key) since the reader's last call.
    package func takeCaptureMeters(_ key: String, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine, let index = capturedApps.firstIndex(of: key) else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_app_meters(rustEngine, index, &left, &right)
        return share("capture:" + key, (left, right), with: reader)
    }

    /// Main thread: the channels of a capture (by its key) that played since the last call.
    package func takeCaptureChannels(_ key: String) -> UInt32 {
        guard let rustEngine, let index = capturedApps.firstIndex(of: key) else { return 0 }
        return mc_engine_take_app_channels(rustEngine, index)
    }

    /// Main thread: a mix source's peaks after its chain (left, right, linear) since the
    /// reader's last call (index in `InputMixStorage.sources`).
    package func takeSourceMeters(_ index: Int, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_source_meters(rustEngine, index, &left, &right)
        return share("source:\(index)", (left, right), with: reader)
    }

    /// Main thread: every output channel's peak (after its volume, linear) since the reader's
    /// last call.
    package func takeChannelMeters(reader: MeterReader = .interface) -> [Float] {
        guard let rustEngine else { return [] }
        var peaks = [Float](repeating: 0, count: Self.maxChannels)
        let n = peaks.withUnsafeMutableBufferPointer { mc_engine_take_channel_meters(rustEngine, $0.baseAddress, $0.count) }
        return (0 ..< n).map { share("channel:\($0)", (peaks[$0], peaks[$0]), with: reader).left }
    }

    /// Main thread: every output channel's RMS level (after its volume, linear, ~300 ms).
    package func channelRMS() -> [Float] {
        guard let rustEngine else { return [] }
        var rms = [Float](repeating: 0, count: Self.maxChannels)
        let n = rms.withUnsafeMutableBufferPointer { mc_engine_channel_rms(rustEngine, $0.baseAddress, $0.count) }
        return Array(rms.prefix(n))
    }

    /// Main thread: an input mix's RMS level (left, right, linear, ~300 ms).
    package func mixRMS(_ index: Int) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_mix_rms(rustEngine, index, &left, &right)
        return (left, right)
    }

    /// Main thread: an input mix's peaks (left, right, linear) since the reader's last call.
    package func takeMixMeters(_ index: Int, reader: MeterReader = .interface) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_take_mix_meters(rustEngine, index, &left, &right)
        return share("mix:\(index)", (left, right), with: reader)
    }

    /// Main thread: loudness in LUFS (momentary 400 ms, short-term 3 s; nil while silent) of an
    /// output pair after its volume, or of an input mix after its gain.
    package func pairLoudness(_ pair: Int) -> (momentary: Float?, shortTerm: Float?) {
        guard let rustEngine else { return (nil, nil) }
        var momentary = Float.nan
        var shortTerm = Float.nan
        mc_engine_pair_loudness(rustEngine, pair, &momentary, &shortTerm)
        return (momentary.isNaN ? nil : momentary, shortTerm.isNaN ? nil : shortTerm)
    }

    /// A mix source's RMS (after its chain; measured while `sourceDetail` is on).
    package func sourceRMS(_ index: Int) -> (left: Float, right: Float) {
        guard let rustEngine else { return (0, 0) }
        var left: Float = 0
        var right: Float = 0
        mc_engine_source_rms(rustEngine, index, &left, &right)
        return (left, right)
    }

    package func sourceLoudness(_ index: Int) -> (momentary: Float?, shortTerm: Float?) {
        guard let rustEngine else { return (nil, nil) }
        var momentary = Float.nan
        var shortTerm = Float.nan
        mc_engine_source_loudness(rustEngine, index, &momentary, &shortTerm)
        return (momentary.isNaN ? nil : momentary, shortTerm.isNaN ? nil : shortTerm)
    }

    package func mixLoudness(_ index: Int) -> (momentary: Float?, shortTerm: Float?) {
        guard let rustEngine else { return (nil, nil) }
        var momentary = Float.nan
        var shortTerm = Float.nan
        mc_engine_mix_loudness(rustEngine, index, &momentary, &shortTerm)
        return (momentary.isNaN ? nil : momentary, shortTerm.isNaN ? nil : shortTerm)
    }
}
