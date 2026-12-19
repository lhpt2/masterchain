//! Loudness as EBU R 128 measures it (ITU-R BS.1770): K-weighted, over the last 400 ms
//! (momentary) and the last 3 s (short-term), in LUFS. For the meters of the outputs and the
//! mixes; real-time safe (nothing allocated, no locks).

/// The blocks the measurement is made of (100 ms each).
const BLOCK_SECONDS: f64 = 0.1;
/// Momentary: 4 blocks (400 ms); short-term: 30 (3 s).
const MOMENTARY_BLOCKS: usize = 4;
const SHORT_TERM_BLOCKS: usize = 30;
/// Below this, silence (EBU R 128's absolute gate).
pub const SILENCE_LUFS: f64 = -70.0;

/// A biquad (direct form I), coefficients normalized by a0.
#[derive(Clone, Copy, Default)]
struct Biquad {
    b: [f64; 3],
    a: [f64; 2],
    x: [f64; 2],
    y: [f64; 2],
}

impl Biquad {
    #[inline]
    fn run(&mut self, x: f64) -> f64 {
        let y = self.b[0] * x + self.b[1] * self.x[0] + self.b[2] * self.x[1] - self.a[0] * self.y[0] - self.a[1] * self.y[1];
        self.x = [x, self.x[0]];
        self.y = [y, self.y[0]];
        y
    }
}

/// The K-weighting of BS.1770 at any sample rate: a high shelf (+4 dB above about 1.5 kHz),
/// then a high pass (below about 38 Hz) – as libebur128 derives them.
fn k_weighting(sample_rate: f64) -> [Biquad; 2] {
    let pi = std::f64::consts::PI;
    // The shelf.
    let (f0, gain_db, q) = (1681.974450955533, 3.999843853973347, 0.7071752369554196);
    let k = (pi * f0 / sample_rate).tan();
    let vh = 10f64.powf(gain_db / 20.0);
    let vb = vh.powf(0.4996667741545416);
    let a0 = 1.0 + k / q + k * k;
    let shelf = Biquad {
        b: [(vh + vb * k / q + k * k) / a0, 2.0 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0],
        a: [2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0],
        ..Default::default()
    };
    // The high pass.
    let (f0, q) = (38.13547087602444, 0.5003270373238773);
    let k = (pi * f0 / sample_rate).tan();
    let a0 = 1.0 + k / q + k * k;
    let high_pass = Biquad { b: [1.0, -2.0, 1.0], a: [2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0], ..Default::default() };
    [shelf, high_pass]
}

/// A stereo loudness meter.
pub struct Meter {
    sample_rate: f64,
    filters: [[Biquad; 2]; 2],
    /// The block being summed: its K-weighted energy (left + right) and how many frames.
    energy: f64,
    frames: usize,
    block_frames: usize,
    /// The last blocks' mean energies, oldest overwritten first.
    blocks: [f64; SHORT_TERM_BLOCKS],
    next: usize,
    /// How many blocks there are yet (up to `SHORT_TERM_BLOCKS`).
    count: usize,
}

impl Meter {
    pub fn new(sample_rate: f64) -> Self {
        let mut meter = Self {
            sample_rate: 0.0,
            filters: [k_weighting(48_000.0); 2],
            energy: 0.0,
            frames: 0,
            block_frames: 4800,
            blocks: [0.0; SHORT_TERM_BLOCKS],
            next: 0,
            count: 0,
        };
        meter.set_sample_rate(sample_rate);
        meter
    }

    /// Another sample rate: the measurement starts anew.
    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        if sample_rate <= 0.0 || sample_rate == self.sample_rate {
            return;
        }
        self.sample_rate = sample_rate;
        self.filters = [k_weighting(sample_rate); 2];
        self.block_frames = ((sample_rate * BLOCK_SECONDS).round() as usize).max(1);
        self.reset();
    }

    pub fn reset(&mut self) {
        for side in &mut self.filters {
            for filter in side {
                filter.x = [0.0; 2];
                filter.y = [0.0; 2];
            }
        }
        self.energy = 0.0;
        self.frames = 0;
        self.blocks = [0.0; SHORT_TERM_BLOCKS];
        self.next = 0;
        self.count = 0;
    }

    /// Measures a stereo block (any length).
    pub fn process(&mut self, left: &[f32], right: &[f32]) {
        for (l, r) in left.iter().zip(right) {
            let [fl, fr] = &mut self.filters;
            let l = fl[0].run(*l as f64);
            let l = fl[1].run(l);
            let r = fr[0].run(*r as f64);
            let r = fr[1].run(r);
            self.energy += l * l + r * r;
            self.frames += 1;
            if self.frames == self.block_frames {
                self.blocks[self.next] = self.energy / self.frames as f64;
                self.next = (self.next + 1) % SHORT_TERM_BLOCKS;
                self.count = (self.count + 1).min(SHORT_TERM_BLOCKS);
                self.energy = 0.0;
                self.frames = 0;
            }
        }
    }

    /// The loudness over the last `blocks` blocks (fewer at the start), in LUFS; `None` while
    /// there is none yet or it is silence.
    fn over(&self, blocks: usize) -> Option<f64> {
        let blocks = blocks.min(self.count);
        if blocks == 0 {
            return None;
        }
        let sum: f64 = (1..=blocks).map(|i| self.blocks[(self.next + SHORT_TERM_BLOCKS - i) % SHORT_TERM_BLOCKS]).sum();
        let lufs = -0.691 + 10.0 * (sum / blocks as f64).max(1e-20).log10();
        (lufs > SILENCE_LUFS).then_some(lufs)
    }

    /// Momentary loudness (400 ms).
    pub fn momentary(&self) -> Option<f64> {
        self.over(MOMENTARY_BLOCKS)
    }

    /// Short-term loudness (3 s).
    pub fn short_term(&self) -> Option<f64> {
        self.over(SHORT_TERM_BLOCKS)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(meter: &mut Meter, rate: f64, freq: f64, amplitude: f64, seconds: f64) {
        let n = (rate * seconds) as usize;
        let block: Vec<f32> = (0..n).map(|i| (amplitude * (2.0 * std::f64::consts::PI * freq * i as f64 / rate).sin()) as f32).collect();
        for chunk in block.chunks(512) {
            meter.process(chunk, chunk);
        }
    }

    #[test]
    fn ebu_reference_sine() {
        // EBU Tech 3341: a 1 kHz sine at -23 dBFS on both channels is -23 LUFS.
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let mut meter = Meter::new(rate);
            sine(&mut meter, rate, 1000.0, 10f64.powf(-23.0 / 20.0), 4.0);
            let short = meter.short_term().unwrap();
            let momentary = meter.momentary().unwrap();
            assert!((short + 23.0).abs() < 0.1, "{rate}: {short}");
            assert!((momentary + 23.0).abs() < 0.1, "{rate}: {momentary}");
        }
    }

    #[test]
    fn k_weighting_lowers_the_bass() {
        let mut meter = Meter::new(48_000.0);
        sine(&mut meter, 48_000.0, 30.0, 10f64.powf(-23.0 / 20.0), 4.0);
        assert!(meter.short_term().unwrap() < -24.0);
    }

    #[test]
    fn silence_and_start() {
        let mut meter = Meter::new(48_000.0);
        assert_eq!(meter.short_term(), None);
        let zeros = [0f32; 4800];
        meter.process(&zeros, &zeros);
        assert_eq!(meter.momentary(), None);
    }
}
