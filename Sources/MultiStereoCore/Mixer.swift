/// A source channel inside a (possibly interleaved) Float32 buffer.
public struct SourceChannel {
    public var data: UnsafePointer<Float>
    /// Distance between two samples of the same channel (= channel count of the buffer).
    public var stride: Int
    public var frames: Int

    public init(data: UnsafePointer<Float>, stride: Int, frames: Int) {
        self.data = data
        self.stride = stride
        self.frames = frames
    }
}

/// Real-time safe mixing functions: no allocations, no locks.
public enum Mixer {
    /// Which input channels (0-based, counted across all buffers) are L and R.
    ///
    /// In the aggregate device the audio interface's own inputs (if any) come first,
    /// followed by the stereo tap. So the last two input channels are L and R. With only
    /// one channel, it is used for both sides.
    public static func tapChannelIndices(totalInputChannels n: Int) -> (left: Int, right: Int)? {
        switch n {
        case ..<1: return nil
        case 1: return (0, 0)
        default: return (n - 2, n - 1)
        }
    }

    /// Renders one output buffer.
    ///
    /// - Parameters:
    ///   - output: interleaved Float32 buffer with `channels` channels and `frames` frames.
    ///   - firstChannel: global index of this buffer's first channel (for devices with several buffers).
    ///   - routes: raw `ChannelSource` values, index = global output channel.
    ///   - gains: linear gain per global output channel, same length as `routes`.
    ///   - routeCount: number of valid entries in `routes`/`gains`; channels beyond it stay silent.
    public static func render(output: UnsafeMutablePointer<Float>,
                              channels: Int,
                              frames: Int,
                              firstChannel: Int,
                              left: SourceChannel?,
                              right: SourceChannel?,
                              routes: UnsafePointer<UInt8>,
                              gains: UnsafePointer<Float>,
                              routeCount: Int) {
        guard channels > 0, frames > 0 else { return }
        for c in 0..<channels {
            let outIndex = firstChannel + c
            let route = outIndex < routeCount ? routes[outIndex] : ChannelSource.off.rawValue
            let gain = outIndex < routeCount ? gains[outIndex] : 0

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
