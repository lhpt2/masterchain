import Foundation

extension DelayMath {
    /// Milliseconds as frames at `rate`, rounded.
    public static func frames(ms: Double, rate: Double) -> Int {
        Int((ms / 1000 * rate).rounded())
    }

    /// Frames at `rate` as milliseconds (0 without a rate).
    public static func ms(frames: Int, rate: Double) -> Double {
        rate > 0 ? Double(frames) / rate * 1000 : 0
    }

    /// An interface's latency in the engine's frames (the delays are counted in them): an
    /// interface may report at another rate (a drift-compensated Bluetooth device at 44.1 kHz).
    /// Without either rate, as it is.
    public static func engineFrames(_ frames: Double, interfaceRate: Double?, engineRate: Double) -> Int {
        guard let interfaceRate, interfaceRate > 0, engineRate > 0 else { return Int(frames.rounded()) }
        return Int((frames * (engineRate / interfaceRate)).rounded())
    }

    /// The reference the others are delayed to: the outputs with the smallest delay, per
    /// interface (in the order of `outputs`) – all of its outputs (`indices` nil) or these.
    public struct Reference: Equatable, Sendable {
        public var uid: String
        /// The interface's outputs that are latest, nil: all of them.
        public var indices: [Int]?

        public init(uid: String, indices: [Int]?) {
            self.uid = uid
            self.indices = indices
        }
    }

    /// The outputs (`outputs`, each with its delay `total`) that sound latest.
    public static func references(_ outputs: [Output], total: (Output) -> Double) -> [Reference] {
        let totals = outputs.map(total)
        guard let lowest = totals.min() else { return [] }
        var references: [Reference] = []
        for (output, delay) in zip(outputs, totals) where delay == lowest {
            if let r = references.firstIndex(where: { $0.uid == output.uid }) {
                references[r].indices?.append(output.index)
            } else {
                references.append(Reference(uid: output.uid, indices: [output.index]))
            }
        }
        for r in references.indices {
            let all = outputs.filter { $0.uid == references[r].uid }.count
            if references[r].indices?.count == all { references[r].indices = nil }
        }
        return references
    }

    /// An output's name as the reference shows it: its number, with the interface's name for
    /// it if it has one (that doesn't start with the number already).
    public static func outputName(_ index: Int, channelNames: [String]) -> String {
        let number = "\(index + 1)"
        guard index < channelNames.count else { return number }
        let name = channelNames[index]
        return name.hasPrefix(number) ? name : "\(number) \(name)"
    }
}

/// How long the sound takes through MasterChain to an output: in (the aggregate's input side),
/// a buffer in and one out, the chain's plugins, the delay set for it, then the interface's
/// output side.
public struct OutputLatency: Equatable, Sendable {
    public var rate: Double
    public var inputFrames: Int
    /// One buffer's frames (two count: in and out).
    public var bufferFrames: Int
    public var interfaceFrames: Int
    public var pluginsMS: Double
    public var delayMS: Double

    public init(rate: Double, inputFrames: Int, bufferFrames: Int, interfaceFrames: Int, pluginsMS: Double, delayMS: Double) {
        self.rate = rate
        self.inputFrames = inputFrames
        self.bufferFrames = bufferFrames
        self.interfaceFrames = interfaceFrames
        self.pluginsMS = pluginsMS
        self.delayMS = delayMS
    }

    public var inputMS: Double {
        DelayMath.ms(frames: inputFrames, rate: rate)
    }

    /// Both buffers.
    public var buffersMS: Double {
        DelayMath.ms(frames: 2 * max(bufferFrames, 0), rate: rate)
    }

    public var interfaceMS: Double {
        DelayMath.ms(frames: interfaceFrames, rate: rate)
    }

    /// All of it, in ms.
    public var totalMS: Double {
        DelayMath.ms(frames: inputFrames + 2 * max(bufferFrames, 0) + interfaceFrames, rate: rate) + pluginsMS + delayMS
    }
}
