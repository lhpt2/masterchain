import Foundation

/// The arithmetic of delay compensation (Settings → Audio), apart from where the delays are kept.
/// An output is an interface (UID) and its channel; its total delay is its interface's delay
/// plus its own.
public enum DelayMath {
    public struct Output: Hashable, Sendable {
        public var uid: String
        public var index: Int

        public init(_ uid: String, _ index: Int) {
            self.uid = uid
            self.index = index
        }
    }

    /// Delays to set: per interface, and per output (only with delays per output).
    public struct Change: Equatable, Sendable {
        public var interfaces: [String: Double] = [:]
        public var outputs: [Output: Double] = [:]

        public init(interfaces: [String: Double] = [:], outputs: [Output: Double] = [:]) {
            self.interfaces = interfaces
            self.outputs = outputs
        }
    }

    /// The output that sounds latest (the smallest total delay) becomes the reference: its delay
    /// 0, every other one lowered by as much. Nil if there is nothing to lower.
    public static func latestAsReference(totals: [Output: Double], perOutput: Bool) -> Change? {
        guard let reference = totals.values.min(), reference > 0 else { return nil }
        var change = Change()
        for uid in Set(totals.keys.map(\.uid)) {
            let own = totals.filter { $0.key.uid == uid }
            let lowest = own.values.min() ?? 0
            change.interfaces[uid] = lowest - reference
            if perOutput {
                for (output, total) in own {
                    change.outputs[output] = total - lowest
                }
            }
        }
        return change
    }

    /// Each interface delayed so it sounds with the slowest (by its output latency in ms).
    /// `kept`: outputs left out of the alignment with their total delay (they keep it).
    public static func aligned(latencies: [String: Double], kept: [Output: Double]) -> Change? {
        guard latencies.count >= 2 else { return nil }
        let slowest = latencies.values.max() ?? 0
        var change = Change()
        for (uid, own) in latencies {
            let delay = slowest - own
            change.interfaces[uid] = delay
            for (output, total) in kept where output.uid == uid {
                change.outputs[output] = max(total - delay, 0)
            }
        }
        return change
    }
}
