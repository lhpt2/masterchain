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
    /// followed by the tap's `tapChannels` channels; L and R are the tap's first two.
    /// A mono tap (or a single channel) is used for both sides.
    public static func tapChannelIndices(totalInputChannels n: Int, tapChannels: Int = 2) -> (left: Int, right: Int)? {
        guard n >= 1 else { return nil }
        let count = min(max(tapChannels, 1), n)
        let first = n - count
        return (first, count >= 2 ? first + 1 : first)
    }

    /// How many of the input channels are the audio device's own (they come before the tap's).
    public static func deviceInputCount(totalInputChannels n: Int, tapChannels: Int = 2) -> Int {
        guard n >= 1 else { return 0 }
        return n - min(max(tapChannels, 1), n)
    }

    /// Renders one output buffer.
    ///
    /// - Parameters:
    ///   - output: interleaved Float32 buffer with `channels` channels and `frames` frames.
    ///   - firstChannel: global index of this buffer's first channel (for devices with several buffers).
    ///   - routes: raw `ChannelSource` values, index = global output channel.
    ///   - gains: linear gain per global output channel, same length as `routes`.
    ///   - routeCount: number of valid entries in `routes`/`gains`; channels beyond it stay silent.
    ///   - input: the audio device's input channel with this index (0-based), for routes to an
    ///     input; `nil` (silence) if there is none.
    public static func render(output: UnsafeMutablePointer<Float>,
                              channels: Int,
                              frames: Int,
                              firstChannel: Int,
                              left: SourceChannel?,
                              right: SourceChannel?,
                              routes: UnsafePointer<UInt8>,
                              gains: UnsafePointer<Float>,
                              routeCount: Int,
                              input: (Int) -> SourceChannel? = { _ in nil }) {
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
            default:
                if let index = ChannelSource(rawValue: route)?.inputIndex { a = input(index) }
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
