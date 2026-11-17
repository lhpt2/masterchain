import Foundation

/// Loudness matching: compares the level before and after an effect (or a whole chain) and
/// computes the gain that makes the result as loud as the input.
///
/// Levels are mean squares (power), averaged with an exponential window of a few seconds, so
/// the correction follows the music's overall loudness, not individual notes.
public enum GainCompensation {
    /// Averaging time of the loudness measurement.
    public static let averagingSeconds = 3.0
    /// Below this power (≈ -60 dBFS), the signal counts as silence: no correction is changed.
    public static let silencePower = 1e-6
    /// Largest correction, in dB either way.
    public static let maxCorrectionDB = 24.0

    /// Weight of the old average for a block of `seconds` (exponential moving average).
    public static func smoothing(blockSeconds seconds: Double, averagingSeconds tau: Double = averagingSeconds) -> Double {
        guard seconds > 0, tau > 0 else { return 0 }
        return exp(-seconds / tau)
    }

    /// Mean square of a stereo block (both channels together).
    public static func meanSquare(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        var sum = 0.0
        for i in 0..<count {
            let l = Double(left[i]), r = Double(right[i])
            sum += l * l + r * r
        }
        return sum / Double(2 * count)
    }

    /// Updates a running power average with a block's mean square.
    public static func average(_ previous: Double, with blockPower: Double, smoothing: Double) -> Double {
        smoothing * previous + (1 - smoothing) * blockPower
    }

    /// Linear gain that brings `outputPower` to `inputPower`, limited to ±`maxCorrectionDB`.
    /// `nil` while the input is (near) silent or nothing came out – then the current correction is kept.
    public static func correction(inputPower: Double, outputPower: Double) -> Double? {
        guard inputPower > silencePower, outputPower > silencePower * 1e-3 else { return nil }
        let gain = (inputPower / outputPower).squareRoot()
        let limit = pow(10, maxCorrectionDB / 20)
        return min(max(gain, 1 / limit), limit)
    }

    /// The same correction in dB (for one-shot matching of an effect's output gain).
    public static func correctionDB(inputPower: Double, outputPower: Double) -> Double? {
        correction(inputPower: inputPower, outputPower: outputPower).map { 20 * log10($0) }
    }
}
