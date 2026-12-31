import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// On the audio thread: the IOProc's buffers handed to the engine.
extension StereoRouter {
    // MARK: - Real-time rendering

    /// Returns pointer + stride for a channel, counted across all buffers.
    @inline(__always)
    package static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int) -> SourceChannel? {
        var base = 0
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if flatIndex < base + channels {
                guard let data = buffer.mData, channels > 0 else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let ptr = UnsafePointer(data.assumingMemoryBound(to: Float.self)) + (flatIndex - base)
                return SourceChannel(data: ptr, stride: channels, frames: frames)
            }
            base += channels
        }
        return nil
    }

    /// Mutable pointer + stride for an output channel, counted across all buffers.
    @inline(__always)
    package static func outputChannel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int)
        -> (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)?
    {
        var base = 0
        for buffer in list {
            let channels = Int(buffer.mNumberChannels)
            if flatIndex < base + channels {
                guard let data = buffer.mData, channels > 0 else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                return (data.assumingMemoryBound(to: Float.self) + (flatIndex - base), channels, frames)
            }
            base += channels
        }
        return nil
    }

    /// The captured applications as the audio thread sees them (see `appCountPtr`).
    package struct AppChannels {
        package let count: UnsafeMutablePointer<Int>
        package let taps: UnsafeMutablePointer<Int>
        package let slots: UnsafeMutablePointer<Int>
        package let widths: UnsafeMutablePointer<Int>
        package let deviceInputs: UnsafeMutablePointer<Int>
        /// Their channel descriptions for the engine (left and right each).
        package let inputs: UnsafeMutablePointer<McInput>
    }

    /// One I/O cycle through the shared engine: it gets the channels where Core Audio has them.
    /// The aggregate's input channels: the device's inputs, the main tap's channels, then the
    /// captures' taps (two channels per application, a device stream's channels).
    /// Returns how many outputs the engine wrote.
    @discardableResult
    package static func render(engine: OpaquePointer,
                       input: UnsafeMutableAudioBufferListPointer,
                       output: UnsafeMutableAudioBufferListPointer,
                       tapChannels: Int,
                       apps: AppChannels,
                       inputs: UnsafeMutablePointer<McInput>,
                       outputs: UnsafeMutablePointer<McOutput>,
                       maps: ChannelMaps) -> Int
    {
        func described(_ channel: SourceChannel?) -> McInput {
            guard let channel else { return McInput(data: nil, stride: 1, frames: 0) }
            return McInput(data: channel.data, stride: channel.stride, frames: channel.frames)
        }

        var allInputChannels = 0
        for buffer in input {
            allInputChannels += Int(buffer.mNumberChannels)
        }
        // The applications' taps come last.
        // The interface's inputs, then the main tap's channels, then the captures' – counted from
        // the start, so a tap list changed live (its channels arriving a moment later) only
        // leaves the captures silent for a moment, never shifts the main tap.
        let inputChannels = min(apps.deviceInputs.pointee + tapChannels, allInputChannels)
        let appChannels = allInputChannels - inputChannels
        let appCount = min(apps.count.pointee, maxApps)
        for app in 0 ..< appCount {
            let first = apps.slots[app]
            let width = apps.widths[app]
            if first >= 0, width > 0, first + width <= appChannels {
                // Left and right: its first two channels (a mono one for both).
                apps.inputs[2 * app] = described(Self.channel(input, inputChannels + first))
                apps.inputs[2 * app + 1] = described(Self.channel(input, inputChannels + first + min(width - 1, 1)))
            } else {
                apps.inputs[2 * app] = McInput(data: nil, stride: 1, frames: 0)
                apps.inputs[2 * app + 1] = McInput(data: nil, stride: 1, frames: 0)
            }
        }
        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels, tapChannels: tapChannels)
        let left = described(indices.flatMap { Self.channel(input, $0.left) })
        let right = described(indices.flatMap { Self.channel(input, $0.right) })
        var deviceInputs = min(Mixer.deviceInputCount(totalInputChannels: inputChannels, tapChannels: tapChannels), maxChannels)
        let inputCount = maps.inputCount.pointee
        if maps.outputCount.pointee > 0 {
            // The combination: its inputs in its numbering (a missing interface's are silent).
            let physical = deviceInputs
            deviceInputs = min(inputCount, maxChannels)
            // Own streams: from their buffers (`AudioOutput.pull`).
            let own = maps.ownStreams.pointee != 0
            let frames = min(Self.channel(input, 0)?.frames ?? 0, ChannelMaps.discardFrames)
            for i in 0 ..< deviceInputs {
                let p = maps.inputs[i]
                inputs[i] = own ? McInput(data: maps.ownInputs + i * ChannelMaps.discardFrames, stride: 1, frames: frames)
                    : p >= 0 && p < physical ? described(Self.channel(input, p)) : McInput(data: nil, stride: 1, frames: 0)
            }
        } else {
            for i in 0 ..< deviceInputs {
                inputs[i] = described(Self.channel(input, i))
            }
        }

        var outputChannels = 0
        for buffer in output {
            outputChannels += Int(buffer.mNumberChannels)
        }
        var frames = 0
        let mapped = maps.outputCount.pointee
        let count = min(mapped > 0 ? mapped : outputChannels, maxChannels)
        // Folded onto a stand-in interface: every output into a buffer of its own, added onto the
        // interface's channels in turn afterwards (`fold`). Interfaces with their own streams:
        // the same buffers, the streams take them (the aggregate has no outputs then; the
        // cycle's length is the taps').
        let own = maps.ownStreams.pointee != 0
        if maps.foldChannels.pointee > 0 || own {
            let first = own ? (Self.channel(input, 0)?.frames ?? 0) : (outputChannel(output, 0)?.frames ?? 0)
            frames = min(first, ChannelMaps.discardFrames)
            for c in 0 ..< count {
                outputs[c] = McOutput(data: maps.scratch + c * ChannelMaps.discardFrames, stride: 1, frames: frames)
            }
            mc_engine_process(engine, left, right, inputs, deviceInputs, apps.inputs, appCount, outputs, count, frames)
            return count
        }
        for c in 0 ..< count {
            let p = mapped > 0 ? maps.outputs[c] : c
            if p >= 0, let channel = outputChannel(output, p) {
                outputs[c] = McOutput(data: channel.data, stride: channel.stride, frames: channel.frames)
                frames = max(frames, channel.frames)
            } else {
                outputs[c] = McOutput(data: nil, stride: 1, frames: 0)
            }
        }
        if mapped > 0 {
            // A missing interface's channels: written into a buffer nobody plays.
            for c in 0 ..< count where outputs[c].data == nil {
                outputs[c] = McOutput(data: maps.discard, stride: 1, frames: min(frames, ChannelMaps.discardFrames))
            }
        }
        mc_engine_process(engine, left, right, inputs, deviceInputs, apps.inputs, appCount, outputs, count, frames)
        return count
    }
}
