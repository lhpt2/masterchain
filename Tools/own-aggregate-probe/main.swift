// Phase 0 of docs/OWN_AGGREGATE.md: does an aggregate device with only a process tap (no
// interface) run and clock the engine, and do interfaces driven by their own IOProcs keep
// playing when another one is unplugged?
//
// Build and run (macOS 14.2+; Terminal may ask for the audio recording permission):
//   swiftc -O Tools/own-aggregate-probe/main.swift -o /tmp/own-aggregate-probe
//   /tmp/own-aggregate-probe --list
//   /tmp/own-aggregate-probe <output UID> <output UID> [...] [--clock <UID>] [--tap-audio]
//
// Each interface plays a sine of its own pitch (the first 440 Hz, then 550, 660 …), made in the
// engine clock (the tap aggregate's IOProc) and handed over through a ring buffer – no
// resampler yet, so under- and overruns from clock drift are expected and counted. With
// --tap-audio the system's sound (the tap) is played instead of the sines.
// --clock <UID> adds that device to the tap aggregate as its clock (the fallback if a
// tap-only aggregate doesn't run). Unplug an interface while it runs: the others should go on.
// Ctrl-C ends it (the tap and the aggregate go with the process).

import AudioToolbox
import CoreAudio
import Foundation

// MARK: Core Audio helpers

func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
             _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress
{
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

func deviceIDs() -> [AudioObjectID] {
    var addr = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    return ids
}

func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}

func double(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double {
    var addr = address(selector)
    var value: Float64 = 0
    var size = UInt32(MemoryLayout<Float64>.size)
    AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
    return value
}

func outputChannels(_ id: AudioObjectID) -> Int {
    var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let list = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
    defer { list.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, list) == noErr else { return 0 }
    let buffers = UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func deviceID(uid: String) -> AudioObjectID? {
    deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
}

func check(_ status: OSStatus, _ what: String) {
    if status != noErr {
        print("✗ \(what) failed: \(status)")
        exit(1)
    }
}

// MARK: Ring buffer (stereo, interleaved; a lock is fine for this probe, not for the app)

final class Ring {
    private var data: [Float]
    private var readIndex = 0
    private var count = 0
    private var lock = os_unfair_lock()
    let capacity: Int
    var underruns = 0
    var overruns = 0

    init(frames: Int) {
        capacity = frames
        data = [Float](repeating: 0, count: frames * 2)
    }

    var fill: Int {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        return count
    }

    func write(_ left: Float, _ right: Float) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        if count == capacity {
            overruns += 1
            readIndex = (readIndex + 1) % capacity
            count -= 1
        }
        let at = (readIndex + count) % capacity
        data[at * 2] = left
        data[at * 2 + 1] = right
        count += 1
    }

    /// One frame, or silence (and an underrun) if empty.
    func read() -> (Float, Float) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        guard count > 0 else {
            underruns += 1
            return (0, 0)
        }
        let frame = (data[readIndex * 2], data[readIndex * 2 + 1])
        readIndex = (readIndex + 1) % capacity
        count -= 1
        return frame
    }
}

// MARK: Outputs, each with its own IOProc

final class Output {
    let uid: String
    let id: AudioObjectID
    let ring = Ring(frames: 48000) // 1 s: room for drift in this probe
    let frequency: Double
    var phase = 0.0
    var procID: AudioDeviceIOProcID?
    var callbacks = 0
    var gone = false

    init(uid: String, id: AudioObjectID, frequency: Double) {
        self.uid = uid
        self.id = id
        self.frequency = frequency
    }

    func start() {
        let ring = ring
        check(AudioDeviceCreateIOProcIDWithBlock(&procID, id, nil) { [unowned self] _, _, _, outOutput, _ in
            self.callbacks += 1
            let buffers = UnsafeMutableAudioBufferListPointer(outOutput)
            guard let first = buffers.first, first.mNumberChannels > 0 else { return }
            let channels = Int(first.mNumberChannels)
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let samples = first.mData!.assumingMemoryBound(to: Float.self)
            for frame in 0 ..< frames {
                let (left, right) = ring.read()
                for channel in 0 ..< channels {
                    samples[frame * channels + channel] = channel % 2 == 0 ? left : right
                }
            }
            // Other streams of the device: silence.
            for buffer in buffers.dropFirst() {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
        }, "IOProc on \(uid)")
        check(AudioDeviceStart(id, procID), "start \(uid)")
    }

    func stop() {
        guard let procID else { return }
        AudioDeviceStop(id, procID)
        AudioDeviceDestroyIOProcID(id, procID)
        self.procID = nil
    }
}

// MARK: Arguments

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || arguments.contains("--list") {
    print("Output devices (UID – name – channels – rate):")
    for id in deviceIDs() where outputChannels(id) > 0 {
        print("  \(string(id, kAudioDevicePropertyDeviceUID) ?? "?") – \(string(id, kAudioObjectPropertyName) ?? "?") – \(outputChannels(id)) – \(Int(double(id, kAudioDevicePropertyNominalSampleRate))) Hz")
    }
    exit(0)
}
var clockUID: String?
if let index = arguments.firstIndex(of: "--clock"), index + 1 < arguments.count {
    clockUID = arguments[index + 1]
    arguments.removeSubrange(index ... index + 1)
}
let tapAudio = arguments.contains("--tap-audio")
arguments.removeAll { $0 == "--tap-audio" }

var outputs: [Output] = []
for (index, uid) in arguments.enumerated() {
    guard let id = deviceID(uid: uid) else {
        print("✗ no device with UID \(uid) (see --list)")
        exit(1)
    }
    outputs.append(Output(uid: uid, id: id, frequency: 440 + 110 * Double(index)))
}

// MARK: The engine clock: an aggregate with only a tap (or the tap and a clock device)

let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
tapDescription.uuid = UUID()
tapDescription.name = "own-aggregate-probe"
tapDescription.isPrivate = true
tapDescription.muteBehavior = tapAudio ? .mutedWhenTapped : .unmuted
var tapID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateProcessTap(tapDescription, &tapID), "create process tap")

var aggregate: [String: Any] = [
    kAudioAggregateDeviceNameKey: "own-aggregate-probe",
    kAudioAggregateDeviceUIDKey: "own-aggregate-probe-" + UUID().uuidString,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapDescription.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
]
if let clockUID {
    aggregate[kAudioAggregateDeviceMainSubDeviceKey] = clockUID
    aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: clockUID]]
}
var aggregateID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create aggregate")
// It may take a moment until the aggregate has its streams.
Thread.sleep(forTimeInterval: 0.5)
let engineRate = double(aggregateID, kAudioDevicePropertyNominalSampleRate)
print("Tap aggregate: id \(aggregateID), \(Int(engineRate)) Hz\(clockUID.map { ", clock \($0)" } ?? ", no interface")")

var engineCallbacks = 0
var engineProc: AudioDeviceIOProcID?
check(AudioDeviceCreateIOProcIDWithBlock(&engineProc, aggregateID, nil) { _, inInput, _, _, _ in
    engineCallbacks += 1
    let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
    guard let first = input.first, first.mNumberChannels > 0, let data = first.mData else { return }
    let channels = Int(first.mNumberChannels)
    let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
    let samples = data.assumingMemoryBound(to: Float.self)
    for output in outputs where !output.gone {
        for frame in 0 ..< frames {
            if tapAudio {
                output.ring.write(samples[frame * channels], samples[frame * channels + min(1, channels - 1)])
            } else {
                let value = Float(sin(output.phase) * 0.1)
                output.phase += 2 * .pi * output.frequency / max(engineRate, 1)
                if output.phase > 2 * .pi { output.phase -= 2 * .pi }
                output.ring.write(value, value)
            }
        }
    }
}, "IOProc on the tap aggregate")
check(AudioDeviceStart(aggregateID, engineProc), "start the tap aggregate")

// Prefill a little, then start the outputs.
Thread.sleep(forTimeInterval: 0.1)
for output in outputs {
    output.start()
    print("Output \(output.uid): \(Int(double(output.id, kAudioDevicePropertyNominalSampleRate))) Hz, \(Int(output.frequency)) Hz tone")
}

// MARK: Devices going and coming: only that output stops

var devicesAddress = address(kAudioHardwarePropertyDevices)
AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, .main) { _, _ in
    let present = Set(deviceIDs().compactMap { string($0, kAudioDevicePropertyDeviceUID) })
    for output in outputs {
        if output.gone, present.contains(output.uid), let id = deviceID(uid: output.uid) {
            print("↺ \(output.uid) is back (id \(id)) – restart it with the probe; only reported here")
        } else if !output.gone, !present.contains(output.uid) {
            output.gone = true
            output.stop()
            print("✗ \(output.uid) went away – stopped only its IOProc")
        }
    }
}

// MARK: Status once a second

var lastEngine = 0
var lastCallbacks = [Int](repeating: 0, count: outputs.count)
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    var line = "engine \(engineCallbacks - lastEngine)/s"
    lastEngine = engineCallbacks
    for (index, output) in outputs.enumerated() {
        let calls = output.callbacks - lastCallbacks[index]
        lastCallbacks[index] = output.callbacks
        line += " | \(output.uid.suffix(12)): \(output.gone ? "gone" : "\(calls)/s") fill \(output.ring.fill) under \(output.ring.underruns) over \(output.ring.overruns)"
    }
    print(line)
}

signal(SIGINT) { _ in
    print("\nbye")
    exit(0)
}
RunLoop.main.run()
