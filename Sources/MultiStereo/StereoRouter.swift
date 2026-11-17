import AudioToolbox
import CoreAudio
import Foundation
import MultiStereoCore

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

    /// Liefert Zeiger + Stride für einen Kanal, gezählt über alle Buffer hinweg.
    @inline(__always)
    private static func channel(_ list: UnsafeMutableAudioBufferListPointer, _ flatIndex: Int) -> SourceChannel? {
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

    private static func render(input: UnsafeMutableAudioBufferListPointer,
                               output: UnsafeMutableAudioBufferListPointer,
                               gain: Float,
                               routes: UnsafeMutablePointer<UInt8>) {
        var inputChannels = 0
        for buffer in input { inputChannels += Int(buffer.mNumberChannels) }

        let indices = Mixer.tapChannelIndices(totalInputChannels: inputChannels)
        let left = indices.flatMap { channel(input, $0.left) }
        let right = indices.flatMap { channel(input, $0.right) }

        var flat = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            defer { flat += channels }
            guard let raw = buffer.mData, channels > 0 else { continue }
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            Mixer.render(output: raw.assumingMemoryBound(to: Float.self),
                         channels: channels, frames: frames, firstChannel: flat,
                         left: left, right: right, gain: gain,
                         routes: routes, routeCount: maxChannels)
        }
    }
}
