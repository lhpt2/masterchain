/// Ein Quellkanal in einem (evtl. interleavten) Float32-Buffer.
public struct SourceChannel {
    public var data: UnsafePointer<Float>
    /// Abstand zwischen zwei Samples desselben Kanals (= Kanalzahl des Buffers).
    public var stride: Int
    public var frames: Int

    public init(data: UnsafePointer<Float>, stride: Int, frames: Int) {
        self.data = data
        self.stride = stride
        self.frames = frames
    }
}

/// Echtzeit-sichere Mischfunktionen: keine Allokationen, keine Locks.
public enum Mixer {
    /// Welche Eingangskanäle (0-basiert, über alle Buffer gezählt) L und R sind.
    ///
    /// Im Aggregate-Device kommen zuerst ggf. die Eingänge der Soundkarte, danach der
    /// Stereo-Tap. Deshalb sind die letzten beiden Eingangskanäle L und R. Bei nur einem
    /// Kanal wird er für beide Seiten verwendet.
    public static func tapChannelIndices(totalInputChannels n: Int) -> (left: Int, right: Int)? {
        switch n {
        case ..<1: return nil
        case 1: return (0, 0)
        default: return (n - 2, n - 1)
        }
    }

    /// Schreibt einen Ausgabebuffer.
    ///
    /// - Parameters:
    ///   - output: interleavter Float32-Buffer mit `channels` Kanälen und `frames` Frames.
    ///   - firstChannel: globaler Index des ersten Kanals dieses Buffers (bei mehreren Buffern).
    ///   - routes: Rohwerte von `ChannelSource`, Index = globaler Ausgangskanal.
    ///   - routeCount: Anzahl gültiger Einträge in `routes`; Kanäle darüber bleiben stumm.
    public static func render(output: UnsafeMutablePointer<Float>,
                              channels: Int,
                              frames: Int,
                              firstChannel: Int,
                              left: SourceChannel?,
                              right: SourceChannel?,
                              gain: Float,
                              routes: UnsafePointer<UInt8>,
                              routeCount: Int) {
        guard channels > 0, frames > 0 else { return }
        for c in 0..<channels {
            let outIndex = firstChannel + c
            let route = outIndex < routeCount ? routes[outIndex] : ChannelSource.off.rawValue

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
                for f in 0..<n { output[f * channels + c] = (a.data[f * a.stride] + b.data[f * b.stride]) * g }
            } else if let a {
                n = min(frames, a.frames)
                for f in 0..<n { output[f * channels + c] = a.data[f * a.stride] * g }
            }
            for f in n..<frames { output[f * channels + c] = 0 }
        }
    }
}
