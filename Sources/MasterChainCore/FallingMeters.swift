import Foundation

/// Meter levels as meters show them: a new peak at once, then falling by 20 dB/s. By key, one
/// per meter (each read by one view).
public final class FallingMeters {
    /// The fall in dB per second.
    public static let fallDBPerSecond = 20.0

    public private(set) var levels: [String: (left: Float, right: Float, time: Date)] = [:]

    public init() {}

    /// The level to show for `key` given its new peaks (left, right; linear).
    public func falling(_ peaks: (left: Float, right: Float), key: String, now: Date = Date()) -> (left: Float, right: Float) {
        let last = levels[key] ?? (0, 0, now)
        let seconds = min(max(now.timeIntervalSince(last.time), 0), 1)
        let fall = Float(pow(10, -Self.fallDBPerSecond * seconds / 20))
        let shown = (left: max(peaks.left, last.left * fall), right: max(peaks.right, last.right * fall))
        levels[key] = (shown.left, shown.right, now)
        return shown
    }

    /// The level last shown for `key` (nil: none yet).
    public func level(_ key: String) -> (left: Float, right: Float)? {
        levels[key].map { ($0.left, $0.right) }
    }
}
