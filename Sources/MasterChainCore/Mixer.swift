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
}
