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
/// Was auf einem Ausgangskanal landet.
enum ChannelSource: UInt8, CaseIterable, Identifiable {
    case off = 0, left = 1, right = 2, mono = 3

    var id: UInt8 { rawValue }

    var label: String {
        switch self {
        case .off: "Aus"
        case .left: "L"
        case .right: "R"
        case .mono: "L+R"
        }
    }
}

final class StereoRouter {
    static let aggregateUIDPrefix = "de.multistereo.aggregate."

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "de.multistereo.io", qos: .userInteractive)

    /// Werte, die live aus dem Echtzeit-Thread gelesen werden (keine Locks, keine Allokationen).
    private let gainPtr = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// Quelle je Ausgangskanal (Index = Kanal - 1), Rohwerte von `ChannelSource`.
    private let routesPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: StereoRouter.maxChannels)
    static let maxChannels = 128

    private(set) var isRunning = false

    init() {
        gainPtr.initialize(to: 1.0)
        routesPtr.initialize(repeating: ChannelSource.off.rawValue, count: Self.maxChannels)
    }

    deinit {
        stop()
        gainPtr.deallocate()
        routesPtr.deallocate()
    }

    /// Lineare Lautstärke 0…1 (live änderbar).
    var gain: Float {
        get { gainPtr.pointee }
        set { gainPtr.pointee = max(0, min(newValue, 2)) }
    }

    /// Routing je Ausgangskanal (live änderbar). Kanäle ohne Eintrag bleiben stumm.
    func setRoutes(_ routes: [ChannelSource]) {
        for i in 0..<Self.maxChannels {
            routesPtr[i] = i < routes.count ? routes[i].rawValue : ChannelSource.off.rawValue
        }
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
        let routesPtr = self.routesPtr

        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inInput, _, outOutput, _ in
            let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInput))
            let output = UnsafeMutableAudioBufferListPointer(outOutput)
            Self.render(input: input, output: output, gain: gainPtr.pointee, routes: routesPtr)
        }, "IOProc erstellen")
        ioProcID = procID
        try check(AudioDeviceStart(aggregateID, procID), "Audio starten")
    }

    // MARK: - Echtzeit-Rendering

    private typealias SourceChannel = (data: UnsafeMutablePointer<Float>, stride: Int, frames: Int)

    /// Liefert Zeiger + Stride für einen Kanal, gezählt über alle Buffer hinweg.
    @inline(__always)
    private static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int)
        -> SourceChannel? {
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
                               routes: UnsafeMutablePointer<UInt8>) {
        let maxChannels = Self.maxChannels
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
                let route = outIndex < maxChannels ? routes[outIndex] : ChannelSource.off.rawValue

                var a: SourceChannel?
                var b: SourceChannel?
                var g = gain
                switch route {
                case ChannelSource.left.rawValue: a = left
                case ChannelSource.right.rawValue: a = right
                case ChannelSource.mono.rawValue: a = left; b = right; g *= 0.5
                default: break
                }

                var n = 0
                if let a, let b {
                    n = min(frames, a.frames, b.frames)
                    for f in 0..<n { dst[f * channels + c] = (a.data[f * a.stride] + b.data[f * b.stride]) * g }
                } else if let a {
                    n = min(frames, a.frames)
                    for f in 0..<n { dst[f * channels + c] = a.data[f * a.stride] * g }
                }
                for f in n..<frames { dst[f * channels + c] = 0 }
            }
            flat += channels
        }
    }
}
