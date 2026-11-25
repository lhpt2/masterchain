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
/// The unit is instantiated asynchronously by `RouterModel` (as an `AVAudioUnit`) and handed
/// over ready. The node renders it the classic way, which works the same for AUv2 and AUv3
/// units: stereo non-interleaved Float32 at the device's sample rate, the input supplied by a
/// render callback, `AudioUnitRender` on the audio thread. Everything the audio thread touches
/// is allocated up front.
final class AUNode: EffectNode {
    let avUnit: AVAudioUnit
    /// The unit's object interface (parameters, state, user interface).
    var unit: AUAudioUnit { avUnit.auAudioUnit }
    let component: AUComponent
    let sampleRate: Double

    private let audioUnit: AudioUnit
    private let output: UnsafeMutableAudioBufferListPointer
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>
    /// The block being processed (left, right), read by the render callback.
    private let input: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let timestamp: UnsafeMutablePointer<AudioTimeStamp>
    private let flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>
    /// Result of the last render (audio thread writes, main thread reads; for diagnostics).
    private let lastStatus: UnsafeMutablePointer<OSStatus>

    /// Whether the unit's settings changed since its state was last read (`stateData`):
    /// reading the full state makes many plugins wait for their audio processing (or the
    /// other way round), so it is only read again after a change.
    private final class ChangeFlag: @unchecked Sendable { var changed = true }
    private let changeFlag = ChangeFlag()

    /// The unit's latency (it reports it in seconds).
    override func latencyFrames(sampleRate: Double) -> Int {
        let seconds = unit.latency
        return seconds.isFinite && seconds > 0 ? Int((seconds * sampleRate).rounded()) : 0
    }
    private var parameterObserver: AUParameterObserverToken?
    var hasUnsavedChanges: Bool { changeFlag.changed }

    init(unit avUnit: AVAudioUnit, component: AUComponent, sampleRate: Double, maxFrames: Int) throws {
        let au = avUnit.audioUnit
        let input = UnsafeMutablePointer<UnsafeMutablePointer<Float>?>.allocate(capacity: 2)
        input.initialize(repeating: nil, count: 2)

        func fail(_ what: String, _ status: OSStatus) -> AUNodeError {
            input.deallocate()
            return AUNodeError(message: String(localized: "The Audio Unit doesn't accept stereo audio at \(Int(sampleRate)) Hz: \(what) (\(status))"))
        }

        AudioUnitUninitialize(au)
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, formatSize)
        if status != noErr { throw fail("input format", status) }
        status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, formatSize)
        if status != noErr { throw fail("output format", status) }
        var frames = UInt32(maxFrames)
        AudioUnitSetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
        // The unit pulls its input from the block being processed.
        var callback = AURenderCallbackStruct(inputProc: { refCon, _, _, _, frameCount, data in
            guard let data else { return kAudioUnitErr_InvalidParameter }
            let input = refCon.assumingMemoryBound(to: UnsafeMutablePointer<Float>?.self)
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
        }, inputProcRefCon: UnsafeMutableRawPointer(input))
        status = AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                      &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        if status != noErr { throw fail("input", status) }
        status = AudioUnitInitialize(au)
        if status != noErr { throw fail("initialize", status) }

        self.avUnit = avUnit
        self.component = component
        self.sampleRate = sampleRate
        audioUnit = au
        self.input = input
        outL = .allocate(capacity: maxFrames)
        outL.initialize(repeating: 0, count: maxFrames)
        outR = .allocate(capacity: maxFrames)
        outR.initialize(repeating: 0, count: maxFrames)
        output = AudioBufferList.allocate(maximumBuffers: 2)
        timestamp = .allocate(capacity: 1)
        var start = AudioTimeStamp()
        start.mFlags = .sampleTimeValid
        timestamp.initialize(to: start)
        flags = .allocate(capacity: 1)
        flags.initialize(to: [])
        lastStatus = .allocate(capacity: 1)
        lastStatus.initialize(to: noErr)
        super.init()
        // Parameter changes (from its own window, our sliders, presets) mark the state as
        // changed; the observer may be called on any thread.
        let flag = changeFlag
        parameterObserver = unit.parameterTree?.token(byAddingParameterObserver: { _, _ in flag.changed = true })
    }

    deinit {
        // Main thread: the engine keeps nodes alive until the audio thread no longer uses them.
        if let parameterObserver { unit.parameterTree?.removeParameterObserver(parameterObserver) }
        AudioUnitUninitialize(audioUnit)
        outL.deallocate()
        outR.deallocate()
        free(output.unsafeMutablePointer)
        input.deallocate()
        timestamp.deallocate()
        flags.deallocate()
        lastStatus.deallocate()
    }

    override func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        input[0] = left
        input[1] = right
        let bytes = UInt32(frames * MemoryLayout<Float>.size)
        output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outL))
        output[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: UnsafeMutableRawPointer(outR))
        flags.pointee = []
        let status = AudioUnitRender(audioUnit, flags, timestamp, 0, UInt32(frames), output.unsafeMutablePointer)
        lastStatus.pointee = status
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

    /// Main thread: the last render's error, if it failed (audio then passes through).
    var renderError: OSStatus? {
        let status = lastStatus.pointee
        return status == noErr ? nil : status
    }

    /// Main thread: tells listeners (the plugin's own interface, hosts' views) that all
    /// parameters may have changed – after loading a preset or a saved state.
    func notifyParametersChanged() {
        var parameter = AudioUnitParameter(mAudioUnit: audioUnit, mParameterID: kAUParameterListener_AnyParameter,
                                           mScope: kAudioUnitScope_Global, mElement: 0)
        AUParameterListenerNotify(nil, nil, &parameter)
    }

    /// Main thread: the unit's full state as a property list, to save with the slot.
    var stateData: Data? {
        changeFlag.changed = false
        guard let state = unit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    static func applyState(_ data: Data?, to unit: AUAudioUnit) {
        guard let data,
              let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        unit.fullState = state
    }
}
