//! Loudness matching: the gain that makes an effect's (or a chain's) output as loud as its input.

/// Averaging time of the loudness measurement, in seconds.
pub const AVERAGING_SECONDS: f64 = 3.0;
/// Below this power (≈ -60 dBFS) the signal counts as silence.
pub const SILENCE_POWER: f64 = 1e-6;
/// Largest correction, in dB either way.
pub const MAX_CORRECTION_DB: f64 = 24.0;

/// Weight of the old average for a block of `seconds` (exponential moving average).
pub fn smoothing(block_seconds: f64) -> f64 {
    if block_seconds <= 0.0 {
        0.0
    } else {
        (-block_seconds / AVERAGING_SECONDS).exp()
    }
}

/// Mean square of a stereo block.
pub fn mean_square(left: &[f32], right: &[f32]) -> f64 {
    let n = left.len().min(right.len());
    if n == 0 {
        return 0.0;
    }
    let sum: f64 = left[..n].iter().zip(&right[..n]).map(|(l, r)| (*l as f64).powi(2) + (*r as f64).powi(2)).sum();
    sum / (2 * n) as f64
}

pub fn average(previous: f64, block_power: f64, smoothing: f64) -> f64 {
    smoothing * previous + (1.0 - smoothing) * block_power
}

/// Linear gain that brings `output` power to `input` power, limited to ±24 dB; `None` while
/// the input is (near) silent or nothing came out.
pub fn correction(input_power: f64, output_power: f64) -> Option<f64> {
    if input_power <= SILENCE_POWER || output_power <= SILENCE_POWER * 1e-3 {
        return None;
    }
    let limit = 10f64.powf(MAX_CORRECTION_DB / 20.0);
    Some((input_power / output_power).sqrt().clamp(1.0 / limit, limit))
}

pub fn correction_db(input_power: f64, output_power: f64) -> Option<f64> {
    correction(input_power, output_power).map(|g| 20.0 * g.log10())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn correction_limits_and_silence() {
        assert!((correction_db(0.01, 0.0025).unwrap() - 6.02).abs() < 0.01);
        assert_eq!(correction(1e-9, 0.1), None);
        assert!((correction_db(1.0, 1e-8).unwrap() - 24.0).abs() < 1e-9);
        assert_eq!(mean_square(&[1.0, -1.0], &[0.0, 0.0]), 0.5);
    }
}
