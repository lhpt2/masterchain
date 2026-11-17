import AudioToolbox
import CoreAudio
import Foundation

/// Greift die Stereosumme aller Apps per Core Audio Process Tap ab und schreibt sie
/// auf beliebig viele Kanalpaare eines Ausgabegeräts (z. B. 1/2 und 3/4).
///
/// Ablauf:
///  1. Globaler Stereo-Tap über alle Prozesse (außer uns selbst), Original stummgeschaltet
///     (`mutedWhenTapped`), damit nichts doppelt oder verzögert auf 1/2 landet.
///  2. Privates Aggregate-Device = Ziel-Soundkarte + Tap. Der Tap erscheint dort als Eingang.
///  3. Eine IOProc auf dem Aggregate kopiert L/R aus dem Tap auf jedes aktivierte Ausgangspaar.
final class StereoRouter {
    static let aggregateUIDPrefix = "de.multistereo.aggregate."

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "de.multistereo.io", qos: .userInteractive)

    /// Werte, die live aus dem Echtzeit-Thread gelesen werden (keine Locks, keine Allokationen).
    private let gainPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let pairMaskPtr = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)

    private(set) var isRunning = false

    init() {
        gainPtr.initialize(to: 1.0)
        pairMaskPtr.initialize(to: .max)
    }

    deinit {
        stop()
        gainPtr.deallocate()
        pairMaskPtr.deallocate()
    }

    /// Lineare Lautstärke 0…1 (live änderbar).
    var gain: Float {
        get { gainPtr.pointee }
        set { gainPtr.pointee = max(0, min(newValue, 2)) }
    }

    /// Bit n gesetzt = Kanalpaar n aktiv (Bit 0 = 1/2, Bit 1 = 3/4, …). Live änderbar.
    var pairMask: UInt64 {
        get { pairMaskPtr.pointee }
        set { pairMaskPtr.pointee = newValue }
    }

    func start(outputDeviceUID: String) throws {
        stop()
        do {
            try createTap()
            try createAggregate(outputDeviceUID: outputDeviceUID)
            try startIO()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    // MARK: - Setup

    private var tapUUID = UUID()

    private func createTap() throws {
        let exclude = CA.processObject(for: getpid()).map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "MultiStereo Tap"
        description.isPrivate = true
        // Original-Ausgabe der Apps stummschalten, solange wir abgreifen –
        // wir geben das Signal selbst (auf allen gewählten Paaren) wieder aus.
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), "Process Tap erstellen")
        tapID = id
    }

    private func createAggregate(outputDeviceUID: String) throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MultiStereo",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                ]
            ],
        ]

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Aggregate-Device erstellen")
        aggregateID = id
    }

    private func startIO() throws {
        let gainPtr = self.gainPtr
        let pairMaskPtr = self.pairMaskPtr

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            Self.render(input: input, output: output, gain: gainPtr.pointee, pairMask: pairMaskPtr.pointee)
        }, "IOProc erstellen")
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), "Audio starten")
    }

    // MARK: - Echtzeit-Rendering

    /// Liefert Zeiger + Stride für einen Kanal, gezählt über alle Buffer hinweg.
    @inline(__always)
    private static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int)
        -> (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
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

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               gain: Float,
                               pairMask: UInt64) {
        // Im Aggregate kommen zuerst ggf. die Eingänge der Soundkarte, danach der Tap.
        // Der Tap ist stereo → die letzten beiden Eingangskanäle sind L und R.
        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }

        let left = inputChannels >= 1 ? channel(input, max(0, inputChannels - 2)) : nil
        let right = inputChannels >= 2 ? channel(input, inputChannels - 1) : left

        var flat = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            guard let raw = buffer.mData, channels > 0 else { flat += channels; continue }
            let dst = raw.assumingMemoryBound(to: Float.self)
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)

            for c in 0..<channels {
                let outIndex = flat + c
                let pair = outIndex / 2
                let enabled = pair < 64 && (pairMask & (UInt64(1) << UInt64(pair))) != 0
                let source = (outIndex % 2 == 0) ? left : right

                if enabled, let source {
                    let n = min(frames, source.frames)
                    for f in 0..<n {
                        dst[f * channels + c] = source.data[f * source.stride] * gain
                    }
                    for f in n..<frames { dst[f * channels + c] = 0 }
                } else {
                    for f in 0..<frames { dst[f * channels + c] = 0 }
                }
            }
            flat += channels
        }
    }
}
