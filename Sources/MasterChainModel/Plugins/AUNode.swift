import AudioToolbox
import AVFoundation
import Foundation
import MasterChainAudio
import MasterChainCore

package struct AUNodeError: LocalizedError {
    package let message: String
    package var errorDescription: String? {
        message
    }
}

/// An Audio Unit effect (AUv2 or AUv3) in a pair's chain.
///
/// The unit is instantiated asynchronously by `RouterModel` (as an `AVAudioUnit`) and handed
/// over ready. The node renders it the classic way, which works the same for AUv2 and AUv3
/// units: stereo non-interleaved Float32 at the device's sample rate, the input supplied by a
/// render callback, `AudioUnitRender` on the audio thread. Everything the audio thread touches
/// is allocated up front.
package final class AUNode: EffectNode {
    package let avUnit: AVAudioUnit
    /// The unit's object interface (parameters, state, user interface).
    package var unit: AUAudioUnit {
        avUnit.auAudioUnit
    }

    package let component: AUComponent
    package let sampleRate: Double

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
    package override func latencyFrames(sampleRate: Double) -> Int {
        let seconds = unit.latency
        return seconds.isFinite && seconds > 0 ? Int((seconds * sampleRate).rounded()) : 0
    }

    private var parameterObserver: AUParameterObserverToken?
    package var hasUnsavedChanges: Bool {
        changeFlag.changed
    }

    package init(unit avUnit: AVAudioUnit, component: AUComponent, sampleRate: Double, maxFrames: Int) throws {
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
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0,
        )
        let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, formatSize)
        if status != noErr {
            throw fail("input format", status)
        }
        status = AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, formatSize)
        if status != noErr {
            throw fail("output format", status)
        }
        var frames = UInt32(maxFrames)
        AudioUnitSetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
        // The unit pulls its input from the block being processed.
        var callback = AURenderCallbackStruct(inputProc: { refCon, _, _, _, frameCount, data in
            guard let data else { return kAudioUnitErr_InvalidParameter }
            let input = refCon.assumingMemoryBound(to: UnsafeMutablePointer<Float>?.self)
            let list = UnsafeMutableAudioBufferListPointer(data)
            let count = Int(frameCount)
            for i in 0 ..< min(list.count, 2) {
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
        if status != noErr {
            throw fail("input", status)
        }
        status = AudioUnitInitialize(au)
        if status != noErr {
            throw fail("initialize", status)
        }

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
        if let parameterObserver {
            unit.parameterTree?.removeParameterObserver(parameterObserver)
        }
        AudioUnitUninitialize(audioUnit)
        outL.deallocate()
        outR.deallocate()
        free(output.unsafeMutablePointer)
        input.deallocate()
        timestamp.deallocate()
        flags.deallocate()
        lastStatus.deallocate()
    }

    package override func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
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
    package var renderError: OSStatus? {
        let status = lastStatus.pointee
        return status == noErr ? nil : status
    }

    /// Main thread: tells listeners (the plugin's own interface, hosts' views) that all
    /// parameters may have changed – after loading a preset or a saved state.
    package func notifyParametersChanged() {
        var parameter = AudioUnitParameter(mAudioUnit: audioUnit, mParameterID: kAUParameterListener_AnyParameter,
                                           mScope: kAudioUnitScope_Global, mElement: 0)
        AUParameterListenerNotify(nil, nil, &parameter)
    }

    /// Main thread: the unit's full state as a property list, to save with the slot – with the
    /// parameters that differ from the plugin's defaults by name (`paramsKey`), which the files
    /// show readable and which count over the state when it is applied.
    package var stateData: Data? {
        changeFlag.changed = false
        guard var state = unit.fullState else { return nil }
        let params = Self.changedParameters(of: unit, component: component)
        if !params.isEmpty {
            state[Self.paramsKey] = params
        }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    /// Applies a saved state: the unit's own, then the parameters noted with it (changed by hand
    /// in a file, they win).
    package static func applyState(_ data: Data?, to unit: AUAudioUnit) {
        guard let data,
              var state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        let params = state.removeValue(forKey: paramsKey) as? [[String: Any]] ?? []
        if !state.isEmpty {
            unit.fullState = state
        }
        guard !params.isEmpty, let tree = unit.parameterTree else { return }
        let byKeyPath = Dictionary(tree.allParameters.map { ($0.keyPath, $0) }, uniquingKeysWith: { first, _ in first })
        let byName = Dictionary(tree.allParameters.map { ($0.displayName, $0) }, uniquingKeysWith: { first, _ in first })
        for param in params {
            guard let value = (param["value"] as? NSNumber)?.floatValue,
                  let parameter = (param["id"] as? String).flatMap({ byKeyPath[$0] }) ?? (param["name"] as? String).flatMap({ byName[$0] })
            else { continue }
            parameter.value = min(max(AUValue(value), parameter.minValue), parameter.maxValue)
        }
    }

    // MARK: Parameters by name

    package static var paramsKey: String {
        ReadableChains.auParamsKey
    }

    /// Each plugin's parameter values as it came (before any state), by component.
    /// Main thread only.
    private nonisolated(unsafe) static var defaultValues: [String: [String: AUValue]] = [:]

    private static func componentKey(_ component: AUComponent) -> String {
        "\(component.type)-\(component.subtype)-\(component.manufacturer)"
    }

    /// Notes a freshly instantiated unit's parameter values as the plugin's defaults (call before
    /// applying a state).
    package static func noteDefaults(of unit: AUAudioUnit, component: AUComponent) {
        let key = componentKey(component)
        guard defaultValues[key] == nil, let tree = unit.parameterTree else { return }
        defaultValues[key] = Dictionary(tree.allParameters.map { ($0.keyPath, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// The parameters that differ from the plugin's defaults (none if those aren't known).
    private static func changedParameters(of unit: AUAudioUnit, component: AUComponent) -> [[String: Any]] {
        guard let defaults = defaultValues[componentKey(component)], let tree = unit.parameterTree else { return [] }
        return tree.allParameters.compactMap { parameter -> [String: Any]? in
            guard let initial = defaults[parameter.keyPath], abs(parameter.value - initial) > 1e-6 else { return nil }
            return ["id": parameter.keyPath, "name": parameter.displayName, "value": Double(parameter.value)]
        }
    }
}
