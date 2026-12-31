import Foundation

/// Decibels and linear gain.
public enum Decibels {
    /// The linear gain of a level in dB.
    public static func gain(_ db: Double) -> Double {
        pow(10, db / 20)
    }

    /// The level in dB of a linear gain, at least `floor` (also for 0 and below).
    public static func of(_ gain: Double, floor: Double) -> Double {
        gain > 0 ? max(20 * log10(gain), floor) : floor
    }
}

/// The faders' curve: the position (0…1) is the gain's fourth root, relative to the top of the
/// range (as faders go: more travel around 0 dB, little near the bottom). The mixer's faders, the
/// meters beside them and remote control (OSC, MIDI) share it.
public enum FaderCurve {
    /// The position of a level in dB; at the bottom of `range` 0. `beyondTop`: above the top it
    /// goes on along the curve (a meter over the fader's top), else it stays at 1.
    public static func position(_ db: Double, range: ClosedRange<Double>, beyondTop: Bool = false) -> Double {
        let top = Decibels.gain(range.upperBound)
        let bottom = pow(Decibels.gain(range.lowerBound) / top, 0.25)
        let db = max(db, range.lowerBound)
        let gain = Decibels.gain(beyondTop ? db : min(db, range.upperBound))
        return max(0, (pow(gain / top, 0.25) - bottom) / (1 - bottom))
    }

    /// The level in dB at a position, within `range`, rounded to 0.1 dB.
    public static func decibels(at position: Double, range: ClosedRange<Double>) -> Double {
        let top = Decibels.gain(range.upperBound)
        let bottom = pow(Decibels.gain(range.lowerBound) / top, 0.25)
        let root = bottom + position * (1 - bottom)
        let db = 20 * log10(max(pow(root, 4) * top, 1e-9))
        return (min(max(db, range.lowerBound), range.upperBound) * 10).rounded() / 10
    }
}
