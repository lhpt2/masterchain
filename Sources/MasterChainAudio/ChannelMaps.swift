import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MasterChainCore
import MasterChainRust

/// MasterChain's combination of interfaces as the audio thread sees it (see `channelMaps`):
/// allocated once; changed only while no audio runs.
package final class ChannelMaps: @unchecked Sendable {
    package static let discardFrames = 8192
    package let outputs = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    package let inputs = UnsafeMutablePointer<Int>.allocate(capacity: StereoRouter.maxChannels)
    package let outputCount = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    package let inputCount = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// Where a missing interface's outputs go.
    package let discard = UnsafeMutablePointer<Float>.allocate(capacity: ChannelMaps.discardFrames)
    /// No interface of the combination there: its outputs go onto the stand-in's channels in
    /// turn (output c onto channel c mod this; 0: not folded), through a buffer each.
    package let foldChannels = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    package let scratch = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels * ChannelMaps.discardFrames)
    /// 1: every interface plays through an `InterfaceStream` of its own; the engine's outputs go
    /// into a buffer each (`scratch`), the streams take them from there.
    package let ownStreams = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    /// Own streams: the combination's inputs, a buffer each, filled by the streams every cycle
    /// (a missing interface's stay silent).
    package let ownInputs = UnsafeMutablePointer<Float>.allocate(capacity: StereoRouter.maxChannels * ChannelMaps.discardFrames)

    package init() {
        outputs.initialize(repeating: -1, count: StereoRouter.maxChannels)
        inputs.initialize(repeating: -1, count: StereoRouter.maxChannels)
        outputCount.initialize(to: 0)
        inputCount.initialize(to: 0)
        discard.initialize(repeating: 0, count: ChannelMaps.discardFrames)
        foldChannels.initialize(to: 0)
        ownStreams.initialize(to: 0)
        scratch.initialize(repeating: 0, count: StereoRouter.maxChannels * ChannelMaps.discardFrames)
        ownInputs.initialize(repeating: 0, count: StereoRouter.maxChannels * ChannelMaps.discardFrames)
    }

    /// The folded outputs onto the stand-in interface's channels, added up (audio thread).
    package func fold(_ outputs: UnsafeMutablePointer<McOutput>, count: Int, into list: UnsafeMutableAudioBufferListPointer) {
        let channels = foldChannels.pointee
        guard channels > 0 else { return }
        for p in 0 ..< channels {
            guard let target = StereoRouter.outputChannel(list, p) else { continue }
            for i in 0 ..< target.frames {
                target.data[i * target.stride] = 0
            }
        }
        for c in 0 ..< count {
            guard let source = outputs[c].data, let target = StereoRouter.outputChannel(list, c % channels) else { continue }
            for i in 0 ..< min(Int(outputs[c].frames), target.frames) {
                target.data[i * target.stride] += source[i]
            }
        }
    }

    package func set(outputs newOutputs: [Int], inputs newInputs: [Int]) {
        for i in 0 ..< StereoRouter.maxChannels {
            outputs[i] = i < newOutputs.count ? newOutputs[i] : -1
            inputs[i] = i < newInputs.count ? newInputs[i] : -1
        }
        outputCount.pointee = min(newOutputs.count, StereoRouter.maxChannels)
        inputCount.pointee = min(newInputs.count, StereoRouter.maxChannels)
    }

    package func free() {
        outputs.deallocate()
        inputs.deallocate()
        outputCount.deallocate()
        inputCount.deallocate()
        discard.deallocate()
        foldChannels.deallocate()
        ownStreams.deallocate()
        scratch.deallocate()
        ownInputs.deallocate()
    }
}
