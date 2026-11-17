import AudioToolbox
import AVFoundation
import Foundation
import MasterChainCore

struct AUNodeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// An Audio Unit effect (AUv2 or AUv3) in a pair's chain.
///
/// The unit is instantiated asynchronously by `RouterModel` and handed over ready; the node sets
/// its formats (stereo, non-interleaved Float32 at the device's sample rate), allocates its
/// render resources and renders it on the audio thread through its render block. Everything
/// the audio thread touches is allocated up front.
final class AUNode: EffectNode {
    let unit: AUAudioUnit
    let component: AUComponent
    let sampleRate: Double

    private let renderBlock: AURenderBlock
    private let pullInput: AURenderPullInputBlock
    private let output: UnsafeMutableAudioBufferListPointer
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>
    /// The block being processed (left, right), read by `pullInput`.
    private let input: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let timestamp: UnsafeMutablePointer<AudioTimeStamp>
    private let flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>

    init(unit: AUAudioUnit, component: AUComponent, sampleRate: Double, maxFrames: Int) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw AUNodeError(message: "No stereo format at \(sampleRate) Hz")
        }
        guard unit.outputBusses.count > 0 else {
            throw AUNodeError(message: String(localized: "This Audio Unit has no audio output."))
        }
        do {
            if unit.inputBusses.count > 0 { try unit.inputBusses[0].setFormat(format) }
            try unit.outputBusses[0].setFormat(format)
            unit.maximumFramesToRender = AUAudioFrameCount(maxFrames)
            try unit.allocateRenderResources()
        } catch {
            throw AUNodeError(message: String(localized: "The Audio Unit doesn't accept stereo audio at \(Int(sampleRate)) Hz: \(error.localizedDescription)"))
        }
        self.unit = unit
        self.component = component
        self.sampleRate = sampleRate
        renderBlock = unit.renderBlock

        outL = .allocate(capacity: maxFrames)
        outL.initialize(repeating: 0, count: maxFrames)
        outR = .allocate(capacity: maxFrames)
        outR.initialize(repeating: 0, count: maxFrames)
        output = AudioBufferList.allocate(maximumBuffers: 2)
        let input = UnsafeMutablePointer<UnsafeMutablePointer<Float>?>.allocate(capacity: 2)
        input.initialize(repeating: nil, count: 2)
        self.input = input
        timestamp = .allocate(capacity: 1)
        var start = AudioTimeStamp()
        start.mFlags = .sampleTimeValid
        timestamp.initialize(to: start)
        flags = .allocate(capacity: 1)
        flags.initialize(to: [])

        // Audio thread: hands the current block to the unit.
        pullInput = { _, _, frameCount, _, data in
            let list = UnsafeMutableAudioBufferListPointer(data)
            let count = Int(frameCount)
            for i in 0..<min(list.count, 2) {
                guard let source = input[i] else { return kAudioUnitErr_NoConnection }
                if let destination = list[i].mData {
                    destination.assumingMemoryBound(to: Float.self).update(from: source, count: count)
                } else {
                    list[i].mData = UnsafeMutableRawPointer(source)
                }
                list[i].mDataByteSize = UInt32(count * MemoryLayout<Float>.size)
            }
            return noErr
        }
        super.init()
    }

    deinit {
        // Main thread: the engine keeps nodes alive until the audio thread no longer uses them.
        unit.deallocateRenderResources()
        outL.deallocate()
        outR.deallocate()
        free(output.unsafeMutablePointer)
        input.deallocate()
        timestamp.deallocate()
        flags.deallocate()
    }

    override func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        input[0] = left
        input[1] = right
        let bytes = UInt32(frames * MemoryLayout<Float>.size)
        output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outL))
        output[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outR))
        flags.pointee = []
        let status = renderBlock(flags, timestamp, AUAudioFrameCount(frames), 0, output.unsafeMutablePointer, pullInput)
        timestamp.pointee.mSampleTime += Double(frames)
        guard status == noErr else { return } // audio passes through unchanged
        // The unit may have pointed the buffers elsewhere (e.g. at its input).
        if let rendered = output[0].mData, rendered != UnsafeMutableRawPointer(left) {
            left.update(from: rendered.assumingMemoryBound(to: Float.self), count: frames)
        }
        if let rendered = output[1].mData, rendered != UnsafeMutableRawPointer(right) {
            right.update(from: rendered.assumingMemoryBound(to: Float.self), count: frames)
        }
    }

    /// Main thread: the unit's full state as a property list, to save with the slot.
    var stateData: Data? {
        guard let state = unit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    static func applyState(_ data: Data?, to unit: AUAudioUnit) {
        guard let data,
              let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        unit.fullState = state
    }
}
