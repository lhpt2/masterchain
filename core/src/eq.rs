//! The built-in 10-band graphic EQ: one RBJ peaking filter per octave band.

use serde::{Deserialize, Serialize};
use std::f64::consts::PI;
use uuid::Uuid;

/// ISO octave center frequencies.
pub const FREQUENCIES: [f64; 10] = [31.0, 63.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0];
pub const BAND_COUNT: usize = 10;
pub const GAIN_RANGE: (f64, f64) = (-12.0, 12.0);
/// Default Q: one octave.
pub const DEFAULT_Q: f64 = 1.41;
pub const Q_RANGE: (f64, f64) = (0.3, 8.0);

pub fn clamp_q(q: f64) -> f64 {
    if q.is_finite() {
        q.clamp(Q_RANGE.0, Q_RANGE.1)
    } else {
        DEFAULT_Q
    }
}

pub fn clamp_gain(db: f64) -> f64 {
    if db.is_finite() {
        db.clamp(GAIN_RANGE.0, GAIN_RANGE.1)
    } else {
        0.0
    }
}

/// Coefficients of one second-order section (a0 = 1).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Biquad {
    pub b0: f64,
    pub b1: f64,
    pub b2: f64,
    pub a1: f64,
    pub a2: f64,
}

impl Biquad {
    pub const IDENTITY: Biquad = Biquad { b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0 };

    pub fn is_identity(&self) -> bool {
        *self == Self::IDENTITY
    }

    /// Peaking filter from Robert Bristow-Johnson's "Audio EQ Cookbook".
    pub fn peaking(frequency: f64, gain_db: f64, q: f64, sample_rate: f64) -> Biquad {
        if gain_db == 0.0 || sample_rate <= 0.0 {
            return Self::IDENTITY;
        }
        // Keep the center frequency safely below Nyquist (e.g. the 16 kHz band at 32 kHz).
        let f = frequency.min(sample_rate * 0.45);
        let a = 10f64.powf(gain_db / 40.0);
        let w0 = 2.0 * PI * f / sample_rate;
        let alpha = w0.sin() / (2.0 * q);
        let cos_w0 = w0.cos();
        let a0 = 1.0 + alpha / a;
        Biquad {
            b0: (1.0 + alpha * a) / a0,
            b1: (-2.0 * cos_w0) / a0,
            b2: (1.0 - alpha * a) / a0,
            a1: (-2.0 * cos_w0) / a0,
            a2: (1.0 - alpha / a) / a0,
        }
    }

    /// Magnitude response in dB at `frequency`.
    pub fn magnitude_db(&self, frequency: f64, sample_rate: f64) -> f64 {
        let w = 2.0 * PI * frequency / sample_rate;
        let num_re = self.b0 + self.b1 * w.cos() + self.b2 * (2.0 * w).cos();
        let num_im = -(self.b1 * w.sin() + self.b2 * (2.0 * w).sin());
        let den_re = 1.0 + self.a1 * w.cos() + self.a2 * (2.0 * w).cos();
        let den_im = -(self.a1 * w.sin() + self.a2 * (2.0 * w).sin());
        let magnitude = ((num_re * num_re + num_im * num_im) / (den_re * den_re + den_im * den_im)).sqrt();
        20.0 * magnitude.max(1e-12).log10()
    }
}

/// Settings of one EQ (called a profile for compatibility with the macOS app's files).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct EqProfile {
    pub id: Uuid,
    pub name: String,
    /// Gain in dB per band.
    pub gains: Vec<f64>,
    /// Q per band (higher is narrower).
    #[serde(default = "default_qs")]
    pub qs: Vec<f64>,
    /// Gain in dB before the EQ.
    #[serde(default)]
    pub preamp: f64,
}

fn default_qs() -> Vec<f64> {
    vec![DEFAULT_Q; BAND_COUNT]
}

impl EqProfile {
    pub fn flat(id: Uuid) -> Self {
        Self { id, name: "10-band EQ".into(), gains: vec![0.0; BAND_COUNT], qs: default_qs(), preamp: 0.0 }
    }

    pub fn gain(&self, band: usize) -> f64 {
        clamp_gain(self.gains.get(band).copied().unwrap_or(0.0))
    }

    pub fn q(&self, band: usize) -> f64 {
        clamp_q(self.qs.get(band).copied().unwrap_or(DEFAULT_Q))
    }

    /// One section per band.
    pub fn sections(&self, sample_rate: f64) -> [Biquad; BAND_COUNT] {
        std::array::from_fn(|band| Biquad::peaking(FREQUENCIES[band], self.gain(band), self.q(band), sample_rate))
    }

    /// Overall response in dB at `frequency`, including the preamp (to draw the curve).
    pub fn magnitude_db(&self, frequency: f64, sample_rate: f64) -> f64 {
        self.sections(sample_rate).iter().map(|s| s.magnitude_db(frequency, sample_rate)).sum::<f64>() + self.preamp
    }

    /// The settings as numbered sliders, as in the macOS app's EQ presets (RPL): 0–9 band gains,
    /// 10–19 Qs, 20 the preamp.
    pub fn preset_sliders(&self) -> Vec<(u32, f64)> {
        let mut out: Vec<(u32, f64)> = (0..BAND_COUNT).map(|b| (b as u32, self.gain(b))).collect();
        out.extend((0..BAND_COUNT).map(|b| ((BAND_COUNT + b) as u32, self.q(b))));
        out.push((2 * BAND_COUNT as u32, self.preamp));
        out
    }

    /// Takes over a preset's values (sliders 0–9 gains, 10–19 Qs, 20 preamp); others stay.
    pub fn apply_preset_sliders(&mut self, sliders: &std::collections::BTreeMap<u32, f64>) {
        self.gains.resize(BAND_COUNT, 0.0);
        for band in 0..BAND_COUNT {
            if let Some(&gain) = sliders.get(&(band as u32)) {
                self.gains[band] = clamp_gain(gain);
            }
            if let Some(&q) = sliders.get(&((BAND_COUNT + band) as u32)) {
                if self.qs.len() < BAND_COUNT {
                    self.qs.resize(BAND_COUNT, DEFAULT_Q);
                }
                self.qs[band] = clamp_q(q);
            }
        }
        if let Some(&preamp) = sliders.get(&(2 * BAND_COUNT as u32)) {
            self.preamp = preamp.clamp(-24.0, 12.0);
        }
    }
}

/// Built-in curves (gains per band), as in the macOS app.
pub const CURVES: [(&str, [f64; 10]); 6] = [
    ("Flat", [0.0; 10]),
    ("Bass boost", [6.0, 5.0, 4.0, 2.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
    ("Treble boost", [0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 2.0, 4.0, 5.0, 6.0]),
    ("Loudness", [6.0, 4.0, 2.0, 0.0, -1.0, -1.0, 0.0, 2.0, 4.0, 5.0]),
    ("Vocal", [-3.0, -2.0, -1.0, 0.0, 2.0, 3.0, 3.0, 2.0, 0.0, -1.0]),
    ("Bass cut", [-12.0, -9.0, -6.0, -3.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
];

/// Filters a stereo signal with an EQ's sections. Real-time safe.
#[derive(Clone, Debug)]
pub struct EqProcessor {
    sections: [Biquad; BAND_COUNT],
    preamp: f32,
    /// Filter memory per channel and section (transposed direct form II).
    state: [[(f64, f64); BAND_COUNT]; 2],
}

impl EqProcessor {
    pub fn new(profile: &EqProfile, sample_rate: f64) -> Self {
        Self { sections: profile.sections(sample_rate), preamp: db_to_gain(profile.preamp), state: [[(0.0, 0.0); BAND_COUNT]; 2] }
    }

    /// New settings, keeping the filter memory (no click).
    pub fn update(&mut self, profile: &EqProfile, sample_rate: f64) {
        self.sections = profile.sections(sample_rate);
        self.preamp = db_to_gain(profile.preamp);
    }

    /// Takes over the filter memory of the processor this one replaces (no click).
    pub fn continue_from(&mut self, previous: &EqProcessor) {
        self.state = previous.state;
    }

    pub fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        for (channel, data) in [left, right].into_iter().enumerate() {
            let state = &mut self.state[channel];
            for sample in data.iter_mut() {
                let mut x = (*sample * self.preamp) as f64;
                for (s, c) in self.sections.iter().enumerate() {
                    if c.is_identity() {
                        continue;
                    }
                    let (z1, z2) = state[s];
                    let y = c.b0 * x + z1;
                    state[s] = (c.b1 * x - c.a1 * y + z2, c.b2 * x - c.a2 * y);
                    x = y;
                }
                *sample = x as f32;
            }
        }
    }
}

pub fn db_to_gain(db: f64) -> f32 {
    10f64.powf(db / 20.0) as f32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peaking_gain_at_center() {
        let b = Biquad::peaking(1000.0, 6.0, DEFAULT_Q, 48000.0);
        assert!((b.magnitude_db(1000.0, 48000.0) - 6.0).abs() < 0.01);
        assert!(b.magnitude_db(50.0, 48000.0).abs() < 0.3);
        assert!(Biquad::peaking(1000.0, 0.0, DEFAULT_Q, 48000.0).is_identity());
    }

    #[test]
    fn processing_boosts_the_band_and_flat_is_identity() {
        let mut profile = EqProfile::flat(Uuid::new_v4());
        let tone: Vec<f32> = (0..4800).map(|i| (2.0 * PI * 1000.0 * i as f64 / 48000.0).sin() as f32 * 0.1).collect();
        let (mut l, mut r) = (tone.clone(), tone.clone());
        EqProcessor::new(&profile, 48000.0).process(&mut l, &mut r);
        assert_eq!(l, tone);
        profile.gains[5] = 12.0;
        let (mut l, mut r) = (tone.clone(), tone.clone());
        EqProcessor::new(&profile, 48000.0).process(&mut l, &mut r);
        let peak = l[2400..].iter().fold(0f32, |m, v| m.max(v.abs()));
        assert!(peak > 0.35, "peak {peak}");
    }

    #[test]
    fn clamping_and_json() {
        let p: EqProfile = crate::json::from_str(
            r#"{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"Old","gains":[40,1]}"#,
        )
        .unwrap();
        assert_eq!(p.gain(0), 12.0);
        assert_eq!(p.gain(5), 0.0);
        assert_eq!(p.q(3), DEFAULT_Q);
        assert_eq!(p.preamp, 0.0);
        assert_eq!(p.preset_sliders().len(), 21);
    }
}
