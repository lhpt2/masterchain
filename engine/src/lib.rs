//! MasterChain's real-time processing, shared by the Linux and macOS apps.
//!
//! Per block, in this order (as the macOS app always did):
//! 0. **Input mixes**: first each mix source (an application captured on its own, a device
//!    input) once through its own effect chain – a source in several mixes runs its chain only
//!    once; then each mix adds up its sources with their gains, runs its own chain on the sum,
//!    and applies its pan and volume. A mix plays as a source in the routing, or is added to
//!    output pairs (step 2).
//! 1. **Routing** (the Mac's mix – the stereo mix – through its own chain, at its own volume,
//!    see [`Params::set_main_gain`]): each output channel gets its source – L, R or L+R of the
//!    stereo mix, or one of the device's inputs (mono). Applications routed to just one pair
//!    (Linux rules) are added to that pair's mix.
//! 2. **Effect chain** per pair, on the pair's two routed channels: per effect its input gain,
//!    the effect, its output gain, with meters and loudness before and after it ([`Stage`]);
//!    for the whole chain optionally an automatic gain that keeps it as loud as its input.
//!    Then the pair hook, if any. The input mixes sent to output pairs are added to them
//!    here, before their chains.
//! 3. **Volume** per channel (ramped over the block, no zipper noise), and the meters.
//!
//! The main thread changes routing and volume live through [`Params`] (atomics), and
//! hands over new effect chains through a ring buffer ([`Handle::set_chains`]); the old chains
//! come back to the main thread to be freed there. Nothing is allocated or freed on the audio
//! thread.

pub mod clockbridge;

use masterchain_core::eq::EqProcessor;
use masterchain_core::gain;
use masterchain_core::loudness;
use masterchain_core::routing::ChannelSource;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicU8, Ordering};
use std::sync::Arc;
use uuid::Uuid;

/// Longest block processed at once; longer ones are processed in pieces.
pub const MAX_FRAMES: usize = 4096;
/// How many input mixes there can be, sources per mix, and mix sources in all. A mix here is
/// stereo: one of more channels is several of them (a lane per pair, or per channel when its
/// chains work on each channel alone), set up alike.
pub const MAX_MIXES: usize = 64;
/// The stereo mix's own sources (applications in no input mix that have settings of their own:
/// a chain, a level): a mix like the others, added to the captured stereo mix before its gain.
/// Not a routing source of its own.
pub const MAIN_MIX: usize = MAX_MIXES;
pub const MAX_MIX_SOURCES: usize = 64;
pub const MAX_SOURCES: usize = 64;
/// Most applications captured on their own (`Inputs::app`), and channels taken of each.
pub const MAX_APPS: usize = 32;
/// A captured channel counts as playing above this (-60 dB): not for noise, dither or what
/// an upmix leaks into the other channels.
const APP_CHANNEL_HEARD: f32 = 1e-3;

pub const MAX_APP_CHANNELS: usize = 16;
/// Most output channels a mix plays on (a bit each, `Params::set_mix_outputs`).
pub const MAX_MIX_OUTPUTS: usize = 128;
/// Index of mix source 0's effect chain in [`Chains`]: the sources' chains come after the
/// pairs' (at most 64 pairs).
pub const SOURCE_CHAIN_BASE: usize = 64;
/// Index of input mix 0's effect chain in [`Chains`]: after the sources'; the stereo mix's is
/// `MIX_CHAIN_BASE + MAIN_MIX`.
pub const MIX_CHAIN_BASE: usize = SOURCE_CHAIN_BASE + MAX_SOURCES;
/// All chains (the pairs', the mix sources', the input mixes', the stereo mix's): each can have
/// its automatic gain.
pub const CHAINS: usize = MIX_POST_CHAIN_BASE + MAX_MIXES;
/// Index of input mix 0's post-fader chain in [`Chains`]: after the pairs' post-fader chains. It
/// runs after the mix's gain and balance, before its meters and before it goes anywhere.
pub const MIX_POST_CHAIN_BASE: usize = POST_CHAIN_BASE + MAX_PAIRS;
/// Index of output pair 0's post-fader chain in [`Chains`]: after the stereo mix's. It runs after
/// the pair's volume (a meter, say) on what goes out, scaled by its post input gain first (where
/// the interface itself sets the level, what that level would have made of it).
pub const POST_CHAIN_BASE: usize = MIX_CHAIN_BASE + MAX_MIXES + 1;
/// Most output pairs (a post-fader chain each).
pub const MAX_PAIRS: usize = 64;

/// Where a mix source comes from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MixInput {
    /// Nothing (an unused place).
    None,
    /// Two channels of a captured application (its index among the captured ones): this one
    /// and the next (this one again if it has no next), stereo.
    App { app: usize, channel: usize },
    /// One channel of a captured application, mono.
    AppChannel { app: usize, channel: usize },
    /// An input channel of the device, mono.
    Device(usize),
    /// Two input channels of the device (this one and the next), stereo.
    DevicePair(usize),
    /// What the main tap captures (everything that plays in no mix of its own), stereo.
    Main,
    /// One part of a stereo input upmixed to L, R, C, LFE (`part` 0…3, see [`Upmix`]), mono.
    Upmix { from: UpmixFrom, part: usize },
}

/// The stereo input an upmix is made of.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum UpmixFrom {
    /// A captured application's first two channels.
    App(usize),
    /// Two device inputs from this one on.
    DevicePair(usize),
    /// The main tap.
    Main,
}

impl MixInput {
    fn encode(self) -> u32 {
        let (kind, index, channel) = match self {
            Self::None => (0, 0, 0),
            Self::App { app, channel } => (1, app, channel),
            Self::Device(i) => (2, i, 0),
            Self::DevicePair(i) => (3, i, 0),
            Self::Main => (4, 0, 0),
            Self::AppChannel { app, channel } => (5, app, channel),
            Self::Upmix { from: UpmixFrom::App(app), part } => (6, app, part),
            Self::Upmix { from: UpmixFrom::DevicePair(i), part } => (7, i, part),
            Self::Upmix { from: UpmixFrom::Main, part } => (8, 0, part),
        };
        (kind << 24) | ((channel.min(0xFF) as u32) << 16) | (index.min(0xFFFF) as u32)
    }

    fn decode(value: u32) -> Self {
        let index = (value & 0xFFFF) as usize;
        let channel = ((value >> 16) & 0xFF) as usize;
        match value >> 24 {
            1 => Self::App { app: index, channel },
            2 => Self::Device(index),
            3 => Self::DevicePair(index),
            4 => Self::Main,
            5 => Self::AppChannel { app: index, channel },
            6 => Self::Upmix { from: UpmixFrom::App(index), part: channel },
            7 => Self::Upmix { from: UpmixFrom::DevicePair(index), part: channel },
            8 => Self::Upmix { from: UpmixFrom::Main, part: channel },
            _ => Self::None,
        }
    }
}

/// Where upmixes split off their LFE by default (Hz).
pub const DEFAULT_UPMIX_CROSSOVER: f64 = 120.0;

/// One second-order section (transposed direct form II) with its state.
#[derive(Clone, Copy, Debug, Default)]
struct Section {
    b: [f32; 3],
    a: [f32; 2],
    z: [f32; 2],
}

impl Section {
    /// A Butterworth low or high pass (Q 1/√2): two in a row are a Linkwitz-Riley crossover.
    fn butterworth(high: bool, frequency: f64, rate: f64) -> Self {
        let w = 2.0 * std::f64::consts::PI * frequency.min(rate * 0.45) / rate;
        let (sin, cos) = w.sin_cos();
        let alpha = sin / (2.0 * std::f64::consts::FRAC_1_SQRT_2);
        let a0 = 1.0 + alpha;
        let (b0, b1) = if high { ((1.0 + cos) / 2.0, -(1.0 + cos)) } else { ((1.0 - cos) / 2.0, 1.0 - cos) };
        Section {
            b: [(b0 / a0) as f32, (b1 / a0) as f32, (b0 / a0) as f32],
            a: [(-2.0 * cos / a0) as f32, ((1.0 - alpha) / a0) as f32],
            z: [0.0; 2],
        }
    }

    fn run(&mut self, x: f32) -> f32 {
        let y = self.b[0] * x + self.z[0];
        self.z[0] = self.b[1] * x - self.a[0] * y + self.z[1];
        self.z[1] = self.b[2] * x - self.a[1] * y;
        y
    }
}

/// How upmixes sound (Settings → Mixer).
#[derive(Clone, Copy, Debug)]
pub struct UpmixSettings {
    pub crossover: f64,
    pub center_gain: f32,
    pub lfe_gain: f32,
    /// L and R not high-passed.
    pub full_range: bool,
}

impl Default for UpmixSettings {
    fn default() -> Self {
        UpmixSettings { crossover: DEFAULT_UPMIX_CROSSOVER, center_gain: 1.0, lfe_gain: 1.0, full_range: false }
    }
}

/// The bands an upmix looks for its center in (Hz): below the first and above the last it
/// extracts none (bass and air stay where they are, as in multiband Pro Logic II style
/// steering); each band between them has its own.
pub const UPMIX_BAND_EDGES: [f64; 3] = [200.0, 1000.0, 6000.0];

impl Section {
    /// A second-order allpass (Q 1/√2): what a Linkwitz-Riley split's two halves add up to –
    /// the bands that don't go through a split get it, so all stay in phase.
    fn allpass(frequency: f64, rate: f64) -> Self {
        let w = 2.0 * std::f64::consts::PI * frequency.min(rate * 0.45) / rate;
        let (sin, cos) = w.sin_cos();
        let alpha = sin / (2.0 * std::f64::consts::FRAC_1_SQRT_2);
        let a0 = 1.0 + alpha;
        Section {
            b: [((1.0 - alpha) / a0) as f32, (-2.0 * cos / a0) as f32, 1.0],
            a: [(-2.0 * cos / a0) as f32, ((1.0 - alpha) / a0) as f32],
            z: [0.0; 2],
        }
    }
}

/// A Linkwitz-Riley split (24 dB/octave): low and high.
#[derive(Clone, Copy, Debug, Default)]
struct Split {
    low: [Section; 2],
    high: [Section; 2],
}

impl Split {
    fn new(frequency: f64, rate: f64) -> Self {
        let (l, h) = (Section::butterworth(false, frequency, rate), Section::butterworth(true, frequency, rate));
        Split { low: [l, l], high: [h, h] }
    }

    fn run(&mut self, x: f32) -> (f32, f32) {
        let a = self.low[0].run(x);
        let b = self.high[0].run(x);
        (self.low[1].run(a), self.high[1].run(b))
    }
}

/// One side cut into the four bands (in phase: each has every split's allpass).
#[derive(Clone, Copy, Debug, Default)]
struct Bands {
    splits: [Split; 3],
    /// Band 0 after splits 1 and 2, band 1 after split 2.
    allpasses: [Section; 3],
}

impl Bands {
    fn new(rate: f64) -> Self {
        let e = UPMIX_BAND_EDGES;
        Bands {
            splits: [Split::new(e[0], rate), Split::new(e[1], rate), Split::new(e[2], rate)],
            allpasses: [Section::allpass(e[1], rate), Section::allpass(e[2], rate), Section::allpass(e[2], rate)],
        }
    }

    fn run(&mut self, x: f32) -> [f32; 4] {
        let (a, rest) = self.splits[0].run(x);
        let (b, rest) = self.splits[1].run(rest);
        let (c, d) = self.splits[2].run(rest);
        let a = self.allpasses[0].run(a);
        let a = self.allpasses[1].run(a);
        let b = self.allpasses[2].run(b);
        [a, b, c, d]
    }
}

/// A stereo input upmixed to L, R, C and LFE. The center is what both sides have in common,
/// found per band (200 Hz – 1 kHz, 1 – 6 kHz; none below or above): the band's mid
/// ((L + R) / 2) by how alike its sides are (their similarity after Avendano & Jot, 1 only for
/// the same signal on both, squared so what is only panned a little stays where it is, smoothed
/// over about 50 ms), taken off L and R and given to C (+3 dB: as loud as on two speakers). The
/// LFE is the mid low-passed; L, R and C are high-passed (unless L and R are full range) – a
/// Linkwitz-Riley crossover (24 dB/octave), all bands in phase, so everything adds up flat.
/// Each part is worked out in its own source (its own chain and fader): this is one part's
/// state (each works out the same shares of the same input). No latency: a band's share
/// follows what it measured up to the block before.
#[derive(Clone, Copy, Debug, Default)]
pub struct Upmix {
    sections: [Section; 2],
    bands: [Bands; 2],
    /// The LFE's allpasses (in phase with the bands).
    lfe_allpasses: [Section; 3],
    made_for: (usize, u64, u64),
    /// Per band: the center share (smoothed), and what the last block measured.
    shares: [f32; 4],
    measured: [f32; 4],
}

impl Upmix {
    /// How alike two sides are: 2 |Σ l·r| / (Σ l² + Σ r²), 0…1.
    fn similarity(lr: f64, power: f64) -> f32 {
        if power < 1e-12 { 0.0 } else { (2.0 * lr.abs() / power).min(1.0) as f32 }
    }

    /// Part `part` (0 L, 1 R, 2 C, 3 LFE) of `l` and `r` into both.
    fn part(&mut self, part: usize, settings: &UpmixSettings, rate: f64, l: &mut [f32], r: &mut [f32]) {
        if rate <= 0.0 || l.is_empty() {
            return;
        }
        let crossover = settings.crossover;
        let filtered = part >= 2 || !settings.full_range;
        let key = (part, crossover.to_bits(), rate.to_bits());
        if self.made_for != key {
            let section = Section::butterworth(part != 3, crossover, rate);
            self.sections = [section, section];
            self.bands = [Bands::new(rate), Bands::new(rate)];
            let e = UPMIX_BAND_EDGES;
            self.lfe_allpasses = [Section::allpass(e[0], rate), Section::allpass(e[1], rate), Section::allpass(e[2], rate)];
            self.made_for = key;
        }
        // The shares: ramped over the block towards what the last one measured (only the
        // middle bands have one).
        let keep = (-(l.len() as f64) / (rate * 0.05)).exp() as f32;
        let mut from = [0f32; 4];
        let mut step = [0f32; 4];
        for band in 1..3 {
            let target = self.measured[band].powi(2);
            from[band] = self.shares[band];
            let to = target + (self.shares[band] - target) * keep;
            step[band] = (to - from[band]) / l.len() as f32;
            self.shares[band] = to;
        }
        let mut lr = [0f64; 4];
        let mut power = [0f64; 4];
        for (k, (a, b)) in l.iter_mut().zip(r.iter_mut()).enumerate() {
            let x = if part == 3 {
                let mid = (*a + *b) * 0.5;
                let p = self.lfe_allpasses[0].run(mid);
                let p = self.lfe_allpasses[1].run(p);
                self.lfe_allpasses[2].run(p) * settings.lfe_gain
            } else {
                let left = self.bands[0].run(*a);
                let right = self.bands[1].run(*b);
                let mut x = 0f32;
                for band in 0..4 {
                    let (bl, br) = (left[band], right[band]);
                    lr[band] += (bl as f64) * (br as f64);
                    power[band] += (bl as f64) * (bl as f64) + (br as f64) * (br as f64);
                    let share = from[band] + step[band] * (k + 1) as f32;
                    let mid = (bl + br) * 0.5;
                    x += match part {
                        0 => bl - share * mid,
                        1 => br - share * mid,
                        _ => share * mid * std::f32::consts::SQRT_2 * settings.center_gain,
                    };
                }
                x
            };
            let y = if filtered {
                let first = self.sections[0].run(x);
                self.sections[1].run(first)
            } else {
                x
            };
            *a = y;
            *b = y;
        }
        for band in 0..4 {
            self.measured[band] = Self::similarity(lr[band], power[band]);
        }
    }
}

/// A source in an input mix: which mix source (see [`Params::set_sources`]), and its linear
/// gains to the mix's left and right side (level and pan: for a stereo source its left goes
/// left, its right goes right).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MixSource {
    pub source: usize,
    pub gain_left: f32,
    pub gain_right: f32,
}

/// One input mix's live settings and meters.
struct MixParams {
    active: AtomicBool,
    /// Linear gain of the whole mix (volume, mute), after its chain.
    gain: AtomicU32,
    /// Per side (left, right): the output channels it is added to, a bit each (two words).
    outputs: [[AtomicU64; 2]; 2],
    /// Per place: the mix source + 1 (0: none), the gains to the left and right.
    sources: Vec<(AtomicU32, AtomicU32, AtomicU32)>,
    /// Peaks since the last read (after the gain).
    peaks: [AtomicU32; 2],
    /// Balance: linear gains of its left and right side.
    balance: [AtomicU32; 2],
    /// Per side (left, right): the sides of the mixes it plays into (mix m's left: bit 2m, its
    /// right: bit 2m + 1; two words), after its fader, before that mix's chain.
    into: [[AtomicU64; 2]; 2],
    /// Its loudness (after its gain): momentary and short-term, in LUFS (f32 bits; NaN: none).
    loudness: [AtomicU32; 2],
    /// Its RMS level (left, right; linear, over about 300 ms).
    rms: [AtomicU32; 2],
}

impl MixParams {
    fn new() -> Self {
        Self {
            active: AtomicBool::new(false),
            gain: AtomicU32::new(1f32.to_bits()),
            outputs: Default::default(),
            sources: (0..MAX_MIX_SOURCES)
                .map(|_| (AtomicU32::new(0), AtomicU32::new(0), AtomicU32::new(0)))
                .collect(),
            peaks: [AtomicU32::new(0), AtomicU32::new(0)],
            balance: [AtomicU32::new(1f32.to_bits()), AtomicU32::new(1f32.to_bits())],
            into: Default::default(),
            loudness: [AtomicU32::new(f32::NAN.to_bits()), AtomicU32::new(f32::NAN.to_bits())],
            rms: [AtomicU32::new(0), AtomicU32::new(0)],
        }
    }
}

/// How long the RMS level averages (seconds): the usual 300 ms of an RMS meter.
const RMS_SECONDS: f64 = 0.3;

/// The next mean square after a block (`block`: its mean square), exponentially averaged.
fn rms_step(state: &mut f64, block: f64, seconds: f64) {
    let keep = (-seconds / RMS_SECONDS).exp();
    *state = keep * *state + (1.0 - keep) * block;
}

/// Publishes a meter's loudness (momentary, short-term; NaN: none).
fn publish_loudness(cells: &[AtomicU32; 2], meter: &loudness::Meter) {
    let value = |v: Option<f64>| v.map_or(f32::NAN, |v| v as f32).to_bits();
    cells[0].store(value(meter.momentary()), Ordering::Relaxed);
    cells[1].store(value(meter.short_term()), Ordering::Relaxed);
}

fn read_loudness(cells: &[AtomicU32; 2]) -> (Option<f32>, Option<f32>) {
    let value = |c: &AtomicU32| Some(f32::from_bits(c.load(Ordering::Relaxed))).filter(|v| !v.is_nan());
    (value(&cells[0]), value(&cells[1]))
}

/// An effect that isn't built in (JSFX, LV2, CLAP, a plugin in its own process, …).
pub trait Plugin: Send {
    /// Processes a stereo block in place (audio thread).
    fn process(&mut self, left: &mut [f32], right: &mut [f32]);
}

pub enum Processor {
    /// Boxed: the filter state is large, the enum stays small.
    Eq(Box<EqProcessor>),
    Plugin(Box<dyn Plugin>),
}

/// An effect's gain staging and meters, shared live with the app: the gains before and after
/// it (set any time), the peaks after the input gain and after the output gain (falling by
/// 20 dB/s), and the loudness right before and right after the effect itself.
pub struct Stage {
    input_gain: AtomicU32,
    output_gain: AtomicU32,
    /// Dry/wet: how much of the effect's output is in the result (0: only the dry input,
    /// 1: only the effect), before the output gain.
    mix: AtomicU32,
    /// The effect's latency in frames: the dry signal is delayed as much, so that dry and wet
    /// line up (at most `MAX_LATENCY`).
    latency: AtomicU32,
    input_peak: AtomicU32,
    output_peak: AtomicU32,
    loudness_in: AtomicU64,
    loudness_out: AtomicU64,
}

impl Stage {
    /// Linear gains.
    pub fn new(input_gain: f32, output_gain: f32) -> Self {
        Self {
            input_gain: AtomicU32::new(input_gain.to_bits()),
            output_gain: AtomicU32::new(output_gain.to_bits()),
            mix: AtomicU32::new(1f32.to_bits()),
            latency: AtomicU32::new(0),
            input_peak: AtomicU32::new(0),
            output_peak: AtomicU32::new(0),
            loudness_in: AtomicU64::new(0),
            loudness_out: AtomicU64::new(0),
        }
    }

    /// Linear gains before and after the effect (any thread).
    pub fn set_gains(&self, input_gain: f32, output_gain: f32) {
        self.input_gain.store(input_gain.to_bits(), Ordering::Relaxed);
        self.output_gain.store(output_gain.to_bits(), Ordering::Relaxed);
    }

    /// The effect's latency in frames (any thread): its dry signal is delayed as much.
    pub fn set_latency(&self, frames: u32) {
        self.latency.store(frames.min(MAX_LATENCY as u32), Ordering::Relaxed);
    }

    /// Dry/wet, 0 (dry) … 1 (wet) (any thread).
    pub fn set_mix(&self, wet: f32) {
        self.mix.store(wet.clamp(0.0, 1.0).to_bits(), Ordering::Relaxed);
    }

    /// Peak after the input gain (linear, falling smoothly).
    pub fn input_peak(&self) -> f32 {
        f32::from_bits(self.input_peak.load(Ordering::Relaxed))
    }

    /// Peak after the output gain.
    pub fn output_peak(&self) -> f32 {
        f32::from_bits(self.output_peak.load(Ordering::Relaxed))
    }

    /// The output gain in dB that makes the effect as loud as its input (over the last few
    /// seconds); `None` while it got no signal.
    pub fn matching_output_gain_db(&self) -> Option<f64> {
        gain::correction_db(f64::from_bits(self.loudness_in.load(Ordering::Relaxed)), f64::from_bits(self.loudness_out.load(Ordering::Relaxed)))
    }

    fn gain(cell: &AtomicU32) -> f32 {
        f32::from_bits(cell.load(Ordering::Relaxed))
    }

    fn average(cell: &AtomicU64, left: &[f32], right: &[f32], smoothing: f64) {
        let previous = f64::from_bits(cell.load(Ordering::Relaxed));
        cell.store(gain::average(previous, gain::mean_square(left, right), smoothing).to_bits(), Ordering::Relaxed);
    }

    fn meter(cell: &AtomicU32, left: &[f32], right: &[f32], seconds: f64) {
        let peak = left.iter().chain(right).fold(0f32, |p, s| p.max(s.abs()));
        let fall = 10f64.powf(-20.0 * seconds / 20.0) as f32; // -20 dB per second
        let previous = f32::from_bits(cell.load(Ordering::Relaxed));
        cell.store(peak.max(previous * fall).to_bits(), Ordering::Relaxed);
    }
}

impl Default for Stage {
    fn default() -> Self {
        Self::new(1.0, 1.0)
    }
}

pub struct Effect {
    /// The slot's ID: an effect that stays across new chains keeps its filter memory.
    pub id: Uuid,
    pub processor: Processor,
    pub stage: Arc<Stage>,
    /// The dry signal (left, then right) while dry/wet is below 100 % (made with the effect,
    /// never on the audio thread).
    dry: Box<[f32]>,
    /// The dry signal's delay line for the effect's latency (left, then right; `MAX_LATENCY`
    /// frames each), and where the next frame goes.
    delay: Box<[f32]>,
    delay_position: usize,
}

/// Longest plugin latency the dry signal follows (frames: about a second at 96 kHz).
pub const MAX_LATENCY: usize = 1 << 17;

fn scale(left: &mut [f32], right: &mut [f32], gain: f32) {
    if gain != 1.0 {
        left.iter_mut().chain(right.iter_mut()).for_each(|s| *s *= gain);
    }
}

impl Effect {
    /// An effect with its own gain staging (linear gains).
    pub fn new(id: Uuid, processor: Processor, input_gain: f32, output_gain: f32) -> Self {
        Self::with_stage(id, processor, Arc::new(Stage::new(input_gain, output_gain)))
    }

    /// An effect whose gain staging and meters the caller shares (and sets live).
    pub fn with_stage(id: Uuid, processor: Processor, stage: Arc<Stage>) -> Self {
        Self {
            id,
            processor,
            stage,
            dry: vec![0.0; 2 * MAX_FRAMES].into_boxed_slice(),
            delay: Vec::new().into_boxed_slice(),
            delay_position: 0,
        }
    }

    /// Prepares the delay line for an effect with latency (main thread, before the chain is
    /// handed to the engine).
    pub fn prepare_latency(&mut self) {
        if self.stage.latency.load(Ordering::Relaxed) > 0 && self.delay.is_empty() {
            self.delay = vec![0.0; 2 * MAX_LATENCY].into_boxed_slice();
        }
    }

    /// Input gain → meter → effect (dry/wet) → output gain → meter; loudness around the effect.
    fn process(&mut self, left: &mut [f32], right: &mut [f32], seconds: f64) {
        let stage = &*self.stage;
        scale(left, right, Stage::gain(&stage.input_gain));
        Stage::meter(&stage.input_peak, left, right, seconds);
        let smoothing = gain::smoothing(seconds);
        Stage::average(&stage.loudness_in, left, right, smoothing);
        let wet = Stage::gain(&stage.mix);
        let n = left.len().min(right.len()).min(MAX_FRAMES);
        let blend = wet < 1.0 && n > 0;
        let latency = (stage.latency.load(Ordering::Relaxed) as usize).min(MAX_LATENCY - 1);
        if blend {
            let (dry_left, dry_right) = self.dry.split_at_mut(MAX_FRAMES);
            dry_left[..n].copy_from_slice(&left[..n]);
            dry_right[..n].copy_from_slice(&right[..n]);
        }
        // With latency, the dry signal comes out of the delay line (kept running all the time,
        // so turning dry/wet down doesn't start from silence).
        if latency > 0 && self.delay.len() == 2 * MAX_LATENCY {
            let (line_left, line_right) = self.delay.split_at_mut(MAX_LATENCY);
            let mut position = self.delay_position;
            for i in 0..n {
                let read = (position + MAX_LATENCY - latency) % MAX_LATENCY;
                line_left[position] = left[i];
                line_right[position] = right[i];
                if blend {
                    self.dry[i] = line_left[read];
                    self.dry[MAX_FRAMES + i] = line_right[read];
                }
                position = (position + 1) % MAX_LATENCY;
            }
            self.delay_position = position;
        }
        match &mut self.processor {
            Processor::Eq(eq) => eq.process(left, right),
            Processor::Plugin(plugin) => plugin.process(left, right),
        }
        if blend {
            let (dry_left, dry_right) = self.dry.split_at(MAX_FRAMES);
            let dry = 1.0 - wet;
            for (o, d) in left[..n].iter_mut().zip(&dry_left[..n]) {
                *o = *o * wet + d * dry;
            }
            for (o, d) in right[..n].iter_mut().zip(&dry_right[..n]) {
                *o = *o * wet + d * dry;
            }
        }
        Stage::average(&stage.loudness_out, left, right, smoothing);
        scale(left, right, Stage::gain(&stage.output_gain));
        Stage::meter(&stage.output_peak, left, right, seconds);
    }

    fn continue_from(&mut self, previous: &mut Effect) {
        // The dry signal's delay line goes on (no gap when the chain changes): taken over, not
        // copied (on the audio thread).
        if self.delay.len() == previous.delay.len() && !previous.delay.is_empty() {
            std::mem::swap(&mut self.delay, &mut previous.delay);
            self.delay_position = previous.delay_position;
        }
        if let (Processor::Eq(new), Processor::Eq(old)) = (&mut self.processor, &previous.processor)
        {
            new.continue_from(old);
        }
    }
}

/// The effect chains, per pair (bypassed effects left out).
#[derive(Default)]
pub struct Chains(pub Vec<Vec<Effect>>);

impl Chains {
    /// Keeps the filter memory of effects that stay (by slot ID), so changes don't click.
    fn continue_from(&mut self, previous: &mut Chains) {
        for effect in self.0.iter_mut().flatten() {
            if let Some(old) = previous.0.iter_mut().flatten().find(|e| e.id == effect.id) {
                effect.continue_from(old);
            }
        }
    }
}

/// What changes live: routing, volume; and the meters. Written by the main thread,
/// read by the audio thread (and the meters the other way round).
pub struct Params {
    routes: Vec<AtomicU8>,
    /// Per channel: linear gain (volume, mute), as f32 bits.
    gains: Vec<AtomicU32>,
    /// Per channel: peak since the last read, as f32 bits.
    meters: Vec<AtomicU32>,
    /// Per channel: linear gain its post-fader chain hears it at (undone afterwards): the
    /// level the interface sets itself, where it does (as f32 bits; 1 otherwise).
    post_gains: Vec<AtomicU32>,
    /// Per output pair: the brickwall limiter's ceiling (linear, f32 bits; 0: off).
    limits: Vec<AtomicU32>,
    /// The limiters after the post-fader chains (else before them).
    limit_after_post: AtomicBool,
    /// Per output pair: its loudness after its volume (see `MixParams::loudness`).
    pair_loudness: Vec<[AtomicU32; 2]>,
    /// Per channel: its RMS level after its volume (linear, over about 300 ms).
    rms: Vec<AtomicU32>,
    /// A bit per output pair played in mono ((L + R) / 2 on both, after its chain): a check.
    mono_pairs: AtomicU64,
    /// A bit per output pair that is a mono output: its left side only, on its first channel (its
    /// second channel the same, for the meters; it plays nowhere).
    mono_outputs: AtomicU64,
    /// Safety mute: the level (linear, f32 bits; 0: off) above which an output pair goes
    /// silent at once, and the pairs that did (a bit each; they stay silent until reset).
    safety_limit: AtomicU32,
    safety_tripped: AtomicU64,
    /// Per chain (pairs', then mix sources', see [`CHAINS`]): whether it keeps itself as loud
    /// as its input, and the gain it applies for that right now (f32 bits, for display).
    auto_gain: Vec<AtomicBool>,
    auto_gain_current: Vec<AtomicU32>,
    /// The device's sample rate (f64 bits): the meters' and loudness' timing.
    sample_rate: AtomicU64,
    mixes: Vec<MixParams>,
    /// The order the mixes are worked out in (see `set_mix_order`).
    mix_order: Vec<AtomicU8>,
    /// The mix sources (`MixInput` encoded), each run once through its chain.
    sources: Vec<AtomicU32>,
    /// Per mix source: peaks (left, right) after its chain since the last read.
    source_peaks: Vec<[AtomicU32; 2]>,
    /// Per mix source, after its chain (only while `source_detail` is on): RMS (linear) and
    /// loudness (momentary, short-term LUFS; NaN: none).
    source_rms: Vec<[AtomicU32; 2]>,
    source_loudness: Vec<[AtomicU32; 2]>,
    source_detail: AtomicBool,
    /// Where upmixes split off their LFE (Hz, f64 bits).
    upmix_crossover: AtomicU64,
    /// Upmixes: the center's and the LFE's gain (linear, f32 bits); L and R full range (not
    /// high-passed).
    upmix_center_gain: AtomicU32,
    upmix_lfe_gain: AtomicU32,
    upmix_full_range: AtomicBool,
    /// Per mix source: linear gain before its chain (its input gain).
    source_gains: Vec<AtomicU32>,
    /// The Mac's mix (the captured stereo sum: all applications in no input mix): its linear
    /// gain before the routing.
    main_gain: AtomicU32,
    /// The Mac's mix's balance (linear gains of its left and right).
    main_balance: [AtomicU32; 2],
    /// Per captured application (`Inputs::app`): peaks since the last read, as captured.
    app_peaks: Vec<[AtomicU32; 2]>,
    /// Per captured application: a bit per channel that played (above -80 dBFS) since the last read.
    app_channels: Vec<AtomicU32>,
}

impl Params {
    fn new(channels: usize) -> Self {
        Self {
            routes: (0..channels).map(|_| AtomicU8::new(0)).collect(),
            gains: (0..channels)
                .map(|_| AtomicU32::new(1f32.to_bits()))
                .collect(),
            meters: (0..channels).map(|_| AtomicU32::new(0)).collect(),
            post_gains: (0..channels).map(|_| AtomicU32::new(1f32.to_bits())).collect(),
            limits: (0..channels.div_ceil(2)).map(|_| AtomicU32::new(0)).collect(),
            limit_after_post: AtomicBool::new(false),
            rms: (0..channels).map(|_| AtomicU32::new(0)).collect(),
            mono_pairs: AtomicU64::new(0),
            mono_outputs: AtomicU64::new(0),
            safety_limit: AtomicU32::new(0),
            safety_tripped: AtomicU64::new(0),
            pair_loudness: (0..channels.div_ceil(2))
                .map(|_| [AtomicU32::new(f32::NAN.to_bits()), AtomicU32::new(f32::NAN.to_bits())])
                .collect(),
            auto_gain: (0..CHAINS).map(|_| AtomicBool::new(false)).collect(),
            auto_gain_current: (0..CHAINS).map(|_| AtomicU32::new(1f32.to_bits())).collect(),
            sample_rate: AtomicU64::new(48_000f64.to_bits()),
            mixes: (0..=MAX_MIXES).map(|_| MixParams::new()).collect(),
            mix_order: (0..=MAX_MIXES).map(|m| AtomicU8::new(m as u8)).collect(),
            sources: (0..MAX_SOURCES).map(|_| AtomicU32::new(0)).collect(),
            source_peaks: (0..MAX_SOURCES).map(|_| [AtomicU32::new(0), AtomicU32::new(0)]).collect(),
            source_rms: (0..MAX_SOURCES).map(|_| [AtomicU32::new(0), AtomicU32::new(0)]).collect(),
            source_loudness: (0..MAX_SOURCES)
                .map(|_| [AtomicU32::new(f32::NAN.to_bits()), AtomicU32::new(f32::NAN.to_bits())])
                .collect(),
            source_detail: AtomicBool::new(false),
            upmix_crossover: AtomicU64::new(DEFAULT_UPMIX_CROSSOVER.to_bits()),
            upmix_center_gain: AtomicU32::new(1f32.to_bits()),
            upmix_lfe_gain: AtomicU32::new(1f32.to_bits()),
            upmix_full_range: AtomicBool::new(false),
            source_gains: (0..MAX_SOURCES).map(|_| AtomicU32::new(1f32.to_bits())).collect(),
            main_gain: AtomicU32::new(1f32.to_bits()),
            main_balance: [AtomicU32::new(1f32.to_bits()), AtomicU32::new(1f32.to_bits())],
            app_peaks: (0..MAX_APPS).map(|_| [AtomicU32::new(0), AtomicU32::new(0)]).collect(),
            app_channels: (0..MAX_APPS).map(|_| AtomicU32::new(0)).collect(),
        }
    }

    /// The mix sources (at most [`MAX_SOURCES`]; source `k`'s chain is
    /// `SOURCE_CHAIN_BASE + k`). Mixes refer to them by index. Live.
    pub fn set_sources(&self, sources: &[MixInput]) {
        for (k, cell) in self.sources.iter().enumerate() {
            cell.store(sources.get(k).copied().unwrap_or(MixInput::None).encode(), Ordering::Relaxed);
        }
    }

    /// Per mix source (as in [`Params::set_sources`]): linear gain before its chain; sources
    /// without an entry get 1. Live.
    pub fn set_source_gains(&self, gains: &[f32]) {
        for (k, cell) in self.source_gains.iter().enumerate() {
            // Negative: the source's polarity inverted.
            let gain = gains.get(k).copied().filter(|g| g.is_finite()).unwrap_or(1.0);
            cell.store(gain.to_bits(), Ordering::Relaxed);
        }
    }

    /// Where a mix's sides play into the other mixes (per side: mix m's left bit 2m, its right
    /// bit 2m + 1), after its fader, before their chains. Live.
    pub fn set_mix_into(&self, mix: usize, left: u128, right: u128) {
        if let Some(m) = self.mixes.get(mix) {
            store128(&m.into[0], left);
            store128(&m.into[1], right);
        }
    }

    /// The output channels a mix's sides are added to (a bit per channel each; none: it plays
    /// only where the routing takes it), before their pairs' chains. Live.
    pub fn set_mix_outputs(&self, mix: usize, left: u128, right: u128) {
        if let Some(m) = self.mixes.get(mix) {
            store128(&m.outputs[0], left);
            store128(&m.outputs[1], right);
        }
    }

    /// The order the mixes are worked out in (one playing into another comes before it); the
    /// ones left out after it, in their order. Live.
    pub fn set_mix_order(&self, order: &[u8]) {
        for (slot, cell) in self.mix_order.iter().enumerate() {
            let mix = order.get(slot).copied().filter(|&m| (m as usize) <= MAX_MIXES).unwrap_or(slot as u8);
            cell.store(mix, Ordering::Relaxed);
        }
    }

    /// An input mix: whether it runs, its linear gain and its sources (at most
    /// [`MAX_MIX_SOURCES`]). Live.
    pub fn set_mix(&self, mix: usize, active: bool, gain: f32, sources: &[MixSource]) {
        let Some(m) = self.mixes.get(mix) else { return };
        for (i, (index, left, right)) in m.sources.iter().enumerate() {
            let (source, gain_left, gain_right) = sources
                .get(i)
                .filter(|s| s.source < MAX_SOURCES)
                .map_or((0, 0.0, 0.0), |s| (s.source as u32 + 1, s.gain_left, s.gain_right));
            left.store(gain_left.to_bits(), Ordering::Relaxed);
            right.store(gain_right.to_bits(), Ordering::Relaxed);
            index.store(source, Ordering::Relaxed);
        }
        m.gain.store(gain.to_bits(), Ordering::Relaxed);
        m.active.store(active, Ordering::Relaxed);
    }

    /// The Mac's mix: linear gain before the routing (volume, mute). Live.
    pub fn set_main_gain(&self, gain: f32) {
        self.main_gain.store(gain.to_bits(), Ordering::Relaxed);
    }

    /// The channels of a captured application that played since the last call (a bit each).
    pub fn take_app_channels(&self, app: usize) -> u32 {
        self.app_channels.get(app).map_or(0, |c| c.swap(0, Ordering::Relaxed))
    }

    /// A captured application's peaks (left, right; as captured) since the last call.
    pub fn take_app_meters(&self, app: usize) -> (f32, f32) {
        self.app_peaks.get(app).map_or((0.0, 0.0), |p| {
            let take = |c: &AtomicU32| f32::from_bits(c.swap(0, Ordering::Relaxed));
            (take(&p[0]), take(&p[1]))
        })
    }

    /// The Mac's mix's balance: linear gains of its left and right side. Live.
    pub fn set_main_balance(&self, left: f32, right: f32) {
        self.main_balance[0].store(left.to_bits(), Ordering::Relaxed);
        self.main_balance[1].store(right.to_bits(), Ordering::Relaxed);
    }

    /// An input mix's balance: linear gains of its left and right side. Live.
    pub fn set_mix_balance(&self, mix: usize, left: f32, right: f32) {
        if let Some(m) = self.mixes.get(mix) {
            m.balance[0].store(left.to_bits(), Ordering::Relaxed);
            m.balance[1].store(right.to_bits(), Ordering::Relaxed);
        }
    }

    /// A mix source's peaks (left, right) after its chain since the last call, resetting them.
    pub fn take_source_meters(&self, source: usize) -> (f32, f32) {
        self.source_peaks.get(source).map_or((0.0, 0.0), |p| {
            let take = |c: &AtomicU32| f32::from_bits(c.swap(0, Ordering::Relaxed));
            (take(&p[0]), take(&p[1]))
        })
    }

    /// Whether the mix sources' RMS and loudness are measured (they cost a little). Live.
    pub fn set_source_detail(&self, on: bool) {
        self.source_detail.store(on, Ordering::Relaxed);
    }

    /// Upmixes: the center's and the LFE's level (dB, -24…+24), and whether L and R stay full
    /// range (not high-passed; the LFE then doubles their lows).
    pub fn set_upmix_levels(&self, center_db: f64, lfe_db: f64, full_range: bool) {
        let gain = |db: f64| if db.is_finite() { 10f64.powf(db.clamp(-24.0, 24.0) / 20.0) as f32 } else { 1.0 };
        self.upmix_center_gain.store(gain(center_db).to_bits(), Ordering::Relaxed);
        self.upmix_lfe_gain.store(gain(lfe_db).to_bits(), Ordering::Relaxed);
        self.upmix_full_range.store(full_range, Ordering::Relaxed);
    }

    /// Where upmixes split off their LFE (Hz; 40…250).
    pub fn set_upmix_crossover(&self, hz: f64) {
        let hz = if hz.is_finite() { hz.clamp(40.0, 250.0) } else { DEFAULT_UPMIX_CROSSOVER };
        self.upmix_crossover.store(hz.to_bits(), Ordering::Relaxed);
    }

    /// A mix source's RMS level after its chain (left, right; linear).
    pub fn source_rms(&self, source: usize) -> (f32, f32) {
        self.source_rms.get(source).map_or((0.0, 0.0), |m| {
            (f32::from_bits(m[0].load(Ordering::Relaxed)), f32::from_bits(m[1].load(Ordering::Relaxed)))
        })
    }

    /// A mix source's loudness after its chain (momentary, short-term; LUFS).
    pub fn source_loudness(&self, source: usize) -> (Option<f32>, Option<f32>) {
        self.source_loudness.get(source).map_or((None, None), read_loudness)
    }

    /// An input mix's peaks (left, right) since the last call, resetting them.
    pub fn take_mix_meters(&self, mix: usize) -> (f32, f32) {
        self.mixes.get(mix).map_or((0.0, 0.0), |m| {
            let take = |p: &AtomicU32| f32::from_bits(p.swap(0, Ordering::Relaxed));
            (take(&m.peaks[0]), take(&m.peaks[1]))
        })
    }

    /// An output pair's loudness after its volume (momentary, short-term; LUFS), `None`
    /// while silent.
    pub fn pair_loudness(&self, pair: usize) -> (Option<f32>, Option<f32>) {
        self.pair_loudness.get(pair).map_or((None, None), read_loudness)
    }

    /// An input mix's loudness after its gain (momentary, short-term; LUFS).
    pub fn mix_loudness(&self, mix: usize) -> (Option<f32>, Option<f32>) {
        self.mixes.get(mix).map_or((None, None), |m| read_loudness(&m.loudness))
    }

    pub fn set_sample_rate(&self, rate: f64) {
        if rate > 0.0 {
            self.sample_rate.store(rate.to_bits(), Ordering::Relaxed);
        }
    }

    /// Per chain (pairs', then from [`SOURCE_CHAIN_BASE`] the mix sources'): automatic gain
    /// compensation for the whole chain.
    pub fn set_auto_gain(&self, enabled: &[bool]) {
        for (p, on) in self.auto_gain.iter().enumerate() {
            on.store(enabled.get(p).copied().unwrap_or(false), Ordering::Relaxed);
        }
    }

    /// The correction the automatic gain applies to a chain right now, in dB.
    pub fn auto_gain_db(&self, pair: usize) -> f64 {
        let gain = self.auto_gain_current.get(pair).map_or(1.0, |g| f32::from_bits(g.load(Ordering::Relaxed)));
        20.0 * (gain.max(1e-6) as f64).log10()
    }

    /// How many channels the engine was made for.
    pub fn channels(&self) -> usize {
        self.routes.len()
    }

    /// Source per channel; channels without an entry are off.
    pub fn set_routes(&self, routes: &[ChannelSource]) {
        for (c, route) in self.routes.iter().enumerate() {
            route.store(routes.get(c).map_or(0, |r| r.raw()), Ordering::Relaxed);
        }
    }

    /// Linear gain per channel; channels without an entry play at 1.
    /// Per channel: the gain its post-fader chain hears it at (see `post_gains`). Live.
    pub fn set_post_gains(&self, gains: &[f32]) {
        for (c, gain) in self.post_gains.iter().enumerate() {
            gain.store(gains.get(c).copied().unwrap_or(1.0).to_bits(), Ordering::Relaxed);
        }
    }

    /// Per output pair: a brickwall limiter's ceiling (linear; 0: off), after the volume. Live.
    pub fn set_limits(&self, ceilings: &[f32]) {
        for (pair, cell) in self.limits.iter().enumerate() {
            cell.store(ceilings.get(pair).copied().unwrap_or(0.0).max(0.0).to_bits(), Ordering::Relaxed);
        }
    }

    /// The limiters after the post-fader chains (true) or before them. Live.
    pub fn set_limit_after_post(&self, after: bool) {
        self.limit_after_post.store(after, Ordering::Relaxed);
    }

    fn limit(&self, pair: usize) -> f32 {
        self.limits.get(pair).map_or(0.0, |c| f32::from_bits(c.load(Ordering::Relaxed)))
    }

    fn post_gain(&self, channel: usize) -> f32 {
        self.post_gains.get(channel).map_or(1.0, |g| f32::from_bits(g.load(Ordering::Relaxed)))
    }

    pub fn set_gains(&self, gains: &[f32]) {
        for (c, gain) in self.gains.iter().enumerate() {
            gain.store(
                gains.get(c).copied().unwrap_or(1.0).to_bits(),
                Ordering::Relaxed,
            );
        }
    }

    /// Safety mute: an output pair whose level goes above `limit` (linear; 0 or less: off) goes
    /// silent at once, in that very block, and stays so until `reset_safety`. Live.
    pub fn set_safety_limit(&self, limit: f32) {
        let limit = if limit.is_finite() && limit > 0.0 { limit } else { 0.0 };
        self.safety_limit.store(limit.to_bits(), Ordering::Relaxed);
    }

    /// The output pairs the safety mute silenced (a bit per pair).
    pub fn safety_tripped(&self) -> u64 {
        self.safety_tripped.load(Ordering::Relaxed)
    }

    /// Lets these pairs (a bit each) play again.
    pub fn reset_safety(&self, pairs: u64) {
        self.safety_tripped.fetch_and(!pairs, Ordering::Relaxed);
    }

    /// Output pairs played in mono (a bit per pair; pairs from 64 on can't be). Live.
    pub fn set_mono_pairs(&self, pairs: u64) {
        self.mono_pairs.store(pairs, Ordering::Relaxed);
    }

    /// Output pairs that are mono outputs: their left side only (a bit per pair; from 64 on they
    /// can't be). Live.
    pub fn set_mono_outputs(&self, pairs: u64) {
        self.mono_outputs.store(pairs, Ordering::Relaxed);
    }

    /// Every channel's RMS level after its volume (linear, over about 300 ms).
    pub fn rms(&self) -> Vec<f32> {
        self.rms.iter().map(|m| f32::from_bits(m.load(Ordering::Relaxed))).collect()
    }

    /// An input mix's RMS level (left, right; linear, over about 300 ms).
    pub fn mix_rms(&self, mix: usize) -> (f32, f32) {
        self.mixes.get(mix).map_or((0.0, 0.0), |m| {
            (f32::from_bits(m.rms[0].load(Ordering::Relaxed)), f32::from_bits(m.rms[1].load(Ordering::Relaxed)))
        })
    }

    /// Peaks per channel since the last call, resetting them.
    pub fn take_meters(&self) -> Vec<f32> {
        self.meters
            .iter()
            .map(|m| f32::from_bits(m.swap(0, Ordering::Relaxed)))
            .collect()
    }

    fn route(&self, channel: usize) -> ChannelSource {
        ChannelSource::from_raw(
            self.routes
                .get(channel)
                .map_or(0, |r| r.load(Ordering::Relaxed)) as i64,
        )
    }

    fn gain(&self, channel: usize) -> f32 {
        self.gains
            .get(channel)
            .map_or(0.0, |g| f32::from_bits(g.load(Ordering::Relaxed)))
    }

    fn raise_meter(&self, channel: usize, peak: f32) {
        if let Some(m) = self.meters.get(channel) {
            if peak > f32::from_bits(m.load(Ordering::Relaxed)) {
                m.store(peak.to_bits(), Ordering::Relaxed);
            }
        }
    }
}

/// What a block is made from, as the platform has it.
pub trait Inputs {
    /// The stereo mix (system output, captured).
    fn left(&self) -> &[f32];
    fn right(&self) -> &[f32];
    /// The device's input channel `index`, if it has one.
    fn device(&self, _index: usize) -> Option<&[f32]> {
        None
    }
    /// Applications routed to just this pair (Linux rules), stereo.
    fn pair(&self, _pair: usize) -> Option<(&[f32], &[f32])> {
        None
    }
    /// A channel of a captured application (input mixes' sources).
    fn app(&self, _index: usize, _channel: usize) -> Option<&[f32]> {
        None
    }
}

/// Called per pair after its effects, on its two channels (audio thread).
pub type PairHook = Box<dyn FnMut(usize, &mut [f32], &mut [f32]) + Send>;

/// The main thread's side.
pub struct Handle {
    params: Arc<Params>,
    outgoing: rtrb::Producer<Box<Chains>>,
    retired: rtrb::Consumer<Box<Chains>>,
}

impl Handle {
    pub fn params(&self) -> &Arc<Params> {
        &self.params
    }

    /// Hands new chains to the audio thread (and frees those it is done with). Gives them back
    /// if the queue is full (the audio thread isn't running).
    pub fn set_chains(&mut self, mut chains: Chains) -> Result<(), Chains> {
        self.collect();
        // Delay lines for the effects with latency, made here (not on the audio thread).
        for effect in chains.0.iter_mut().flatten() {
            effect.prepare_latency();
        }
        self.outgoing
            .push(Box::new(chains))
            .map_err(|rtrb::PushError::Full(c)| *c)
    }

    /// Frees chains the audio thread has replaced.
    pub fn collect(&mut self) {
        while self.retired.pop().is_ok() {}
    }
}

/// The audio thread's side.
pub struct Core {
    params: Arc<Params>,
    chains: Box<Chains>,
    incoming: rtrb::Consumer<Box<Chains>>,
    retired: rtrb::Producer<Box<Chains>>,
    hook: Option<PairHook>,
    /// One block per channel.
    buffers: Vec<Vec<f32>>,
    /// The right side of a mono "pair" (odd last channel): discarded.
    spare: Vec<f32>,
    /// Gains reached at the end of the last block (NaN: none yet, start at the target).
    current_gains: Vec<f32>,
    /// Per output pair: the limiter's gain now (1: not limiting).
    limiter_gains: Vec<f32>,
    /// Per pair: loudness before and after the chain (automatic gain).
    chain_power: Vec<(f64, f64)>,
    /// Per mix source: its block after its chain (left, right), whether it holds this block.
    source_buffers: Vec<[Vec<f32>; 2]>,
    source_ready: Vec<bool>,
    /// Per input mix: its block (left, right), whether it holds this block, its gain reached.
    mix_buffers: Vec<[Vec<f32>; 2]>,
    mix_ready: Vec<bool>,
    mix_gains: Vec<f32>,
    /// The Mac's mix at its gain (left, right), and the gain reached.
    main: [Vec<f32>; 2],
    main_current: f32,
    /// Loudness meters per output pair and per input mix.
    pair_meters: Vec<loudness::Meter>,
    mix_meters: Vec<loudness::Meter>,
    /// Mean squares for the RMS levels: per channel, per input mix (left, right).
    channel_power: Vec<f64>,
    mix_power: Vec<[f64; 2]>,
    /// Per mix source: its RMS state and loudness meter (see `Params::source_detail`).
    source_power: Vec<[f64; 2]>,
    /// Per source: its upmix's crossover (when it is one).
    upmixes: Vec<Upmix>,
    source_meters: Vec<loudness::Meter>,
}

/// An engine for up to `channels` output channels; `hook` runs per pair after its chain.
pub fn new(channels: usize, hook: Option<PairHook>) -> (Handle, Core) {
    let params = Arc::new(Params::new(channels));
    let (outgoing, incoming) = rtrb::RingBuffer::new(16);
    let (retired_tx, retired) = rtrb::RingBuffer::new(64);
    let handle = Handle {
        params: params.clone(),
        outgoing,
        retired,
    };
    let core = Core {
        params,
        chains: Box::default(),
        incoming,
        retired: retired_tx,
        hook,
        buffers: (0..channels).map(|_| vec![0.0; MAX_FRAMES]).collect(),
        spare: vec![0.0; MAX_FRAMES],
        current_gains: vec![f32::NAN; channels],
        limiter_gains: vec![1.0; channels.div_ceil(2)],
        chain_power: vec![(0.0, 0.0); CHAINS],
        source_buffers: (0..MAX_SOURCES).map(|_| [vec![0.0; MAX_FRAMES], vec![0.0; MAX_FRAMES]]).collect(),
        source_ready: vec![false; MAX_SOURCES],
        mix_buffers: (0..=MAX_MIXES).map(|_| [vec![0.0; MAX_FRAMES], vec![0.0; MAX_FRAMES]]).collect(),
        mix_ready: vec![false; MAX_MIXES + 1],
        mix_gains: vec![f32::NAN; MAX_MIXES + 1],
        main: [vec![0.0; MAX_FRAMES], vec![0.0; MAX_FRAMES]],
        main_current: f32::NAN,
        pair_meters: (0..channels / 2).map(|_| loudness::Meter::new(48_000.0)).collect(),
        mix_meters: (0..=MAX_MIXES).map(|_| loudness::Meter::new(48_000.0)).collect(),
        channel_power: vec![0.0; channels],
        mix_power: vec![[0.0; 2]; MAX_MIXES + 1],
        source_power: vec![[0.0; 2]; MAX_SOURCES],
        upmixes: vec![Upmix::default(); MAX_SOURCES],
        source_meters: (0..MAX_SOURCES).map(|_| loudness::Meter::new(48_000.0)).collect(),
    };
    (handle, core)
}

fn slice(data: &[f32], offset: usize, n: usize) -> &[f32] {
    let start = offset.min(data.len());
    &data[start..(offset + n).min(data.len())]
}

/// Adds a stereo source to a channel as its route takes it (L, R or L+R; inputs: nothing).
fn add_routed(route: ChannelSource, left: &[f32], right: &[f32], out: &mut [f32]) {
    match route {
        ChannelSource::Left => out.iter_mut().zip(left).for_each(|(o, x)| *o += x),
        ChannelSource::Right => out.iter_mut().zip(right).for_each(|(o, x)| *o += x),
        ChannelSource::Mono => out
            .iter_mut()
            .zip(left.iter().zip(right))
            .for_each(|(o, (a, b))| *o += 0.5 * (a + b)),
        ChannelSource::Off | ChannelSource::Input(_) | ChannelSource::Mix { .. } => {}
    }
}

impl Core {
    /// Processes `frames` frames; `write(channel, offset, samples)` receives the result of each
    /// output channel, in pieces of at most [`MAX_FRAMES`]. Channels beyond what the engine was
    /// made for get nothing (the caller silences them).
    pub fn process(
        &mut self,
        inputs: &impl Inputs,
        frames: usize,
        mut write: impl FnMut(usize, usize, &[f32]),
    ) {
        while let Ok(mut next) = self.incoming.pop() {
            next.continue_from(&mut self.chains);
            let old = std::mem::replace(&mut self.chains, next);
            // If the return queue is full the old chains leak rather than being freed here.
            if let Err(rtrb::PushError::Full(old)) = self.retired.push(old) {
                std::mem::forget(old);
            }
        }
        let mut offset = 0;
        while offset < frames {
            let n = (frames - offset).min(MAX_FRAMES);
            self.block(inputs, offset, n);
            for (c, buffer) in self.buffers.iter().enumerate() {
                write(c, offset, &buffer[..n]);
            }
            offset += n;
        }
    }

    fn block(&mut self, inputs: &impl Inputs, offset: usize, n: usize) {
        let seconds = n as f64 / f64::from_bits(self.params.sample_rate.load(Ordering::Relaxed));

        // The captured applications' levels (also of ones only listened to, for meters).
        for (app, cells) in self.params.app_peaks.iter().enumerate() {
            let Some(l) = inputs.app(app, 0) else { continue };
            let r = inputs.app(app, 1).unwrap_or(l);
            for (cell, side) in cells.iter().zip([slice(l, offset, n), slice(r, offset, n)]) {
                let peak = side.iter().fold(0f32, |p, s| p.max(s.abs()));
                if peak > f32::from_bits(cell.load(Ordering::Relaxed)) {
                    cell.store(peak.to_bits(), Ordering::Relaxed);
                }
            }
            let playing = (0..MAX_APP_CHANNELS)
                .filter(|&c| inputs.app(app, c).is_some_and(|d| slice(d, offset, n).iter().any(|s| s.abs() > APP_CHANNEL_HEARD)))
                .fold(0u32, |m, c| m | 1 << c);
            if playing != 0 {
                self.params.app_channels[app].fetch_or(playing, Ordering::Relaxed);
            }
        }

        // 0. Input mixes: sources, chain, gain.
        self.mixes(inputs, offset, n, seconds);

        let params = &*self.params;
        let channels = self.buffers.len();
        let pairs = channels.div_ceil(2);

        // The Mac's mix (the stereo mix): what was captured and its own sources (if any), through
        // its own chain, at its gain (ramped over the block) and balance; its meters.
        let [main_l, main_r] = &mut self.main;
        let own = self.mix_ready[MAIN_MIX].then_some(&self.mix_buffers[MAIN_MIX]);
        for (side, (source, out)) in [inputs.left(), inputs.right()].into_iter().zip([&mut *main_l, &mut *main_r]).enumerate() {
            let source = slice(source, offset, n);
            for (i, o) in out[..n].iter_mut().enumerate() {
                *o = source.get(i).copied().unwrap_or(0.0) + own.map_or(0.0, |m| m[side][i]);
            }
        }
        let index = MIX_CHAIN_BASE + MAIN_MIX;
        run_chain(params, index, self.chains.0.get_mut(index), &mut main_l[..n], &mut main_r[..n], seconds,
                  &mut self.chain_power[index], None);
        let target = Stage::gain(&params.main_gain);
        let start = if self.main_current.is_nan() { target } else { self.main_current };
        let step = (target - start) / n.max(1) as f32;
        for (side, out) in [&mut *main_l, &mut *main_r].into_iter().enumerate() {
            let balance = Stage::gain(&params.main_balance[side]);
            for (i, o) in out[..n].iter_mut().enumerate() {
                *o *= (start + step * i as f32) * balance;
            }
        }
        self.main_current = target;
        let (left, right) = (&self.main[0][..n], &self.main[1][..n]);

        // 1. Routing (at unity gain).
        for (c, buffer) in self.buffers.iter_mut().enumerate() {
            let out = &mut buffer[..n];
            let route = params.route(c);
            let filled = match route {
                ChannelSource::Left => copy(left, out),
                ChannelSource::Right => copy(right, out),
                ChannelSource::Mono => {
                    let m = n.min(left.len()).min(right.len());
                    for i in 0..m {
                        out[i] = (left[i] + right[i]) * 0.5;
                    }
                    m
                }
                ChannelSource::Input(index) => inputs
                    .device(index as usize)
                    .map_or(0, |d| copy(slice(d, offset, n), out)),
                ChannelSource::Mix { mix, right } => {
                    let mix = mix as usize;
                    if self.mix_ready.get(mix).copied().unwrap_or(false) {
                        copy(&self.mix_buffers[mix][right as usize][..n], out)
                    } else {
                        0
                    }
                }
                ChannelSource::Off => 0,
            };
            out[filled..].fill(0.0);
            if let Some((pl, pr)) = inputs.pair(c / 2) {
                add_routed(route, slice(pl, offset, n), slice(pr, offset, n), out);
            }
        }

        //    Input mixes sent to output channels: added to what they play, before their pairs'
        //    chains (like the Mac's mix).
        for (c, buffer) in self.buffers.iter_mut().enumerate() {
            add_mixes(params, &mut buffer[..n], &self.mix_buffers, &self.mix_ready, c);
        }

        // 2. Effect chain per pair.
        for pair in 0..pairs {
            let effects = self.chains.0.get_mut(pair);
            if effects.as_ref().is_none_or(|e| e.is_empty()) && self.hook.is_none() {
                continue;
            }
            let (l, r) = if 2 * pair + 1 < channels {
                let (a, b) = self.buffers.split_at_mut(2 * pair + 1);
                (&mut a[2 * pair][..n], &mut b[0][..n])
            } else {
                self.spare[..n].fill(0.0);
                (&mut self.buffers[2 * pair][..n], &mut self.spare[..n])
            };
            let hook = self.hook.as_mut().map(|h| (h, pair));
            run_chain(params, pair, effects, l, r, seconds, &mut self.chain_power[pair], hook);
        }

        // A mono check: the pairs asked for, (L + R) / 2 on both sides. A mono output: its left
        // side only, at its level (its second channel the same, for the meters: it plays nowhere).
        let mono = params.mono_pairs.load(Ordering::Relaxed);
        let outputs = params.mono_outputs.load(Ordering::Relaxed);
        if mono | outputs != 0 {
            for pair in 0..(self.buffers.len() / 2).min(64) {
                let left_only = outputs & (1 << pair) != 0;
                if !left_only && mono & (1 << pair) == 0 {
                    continue;
                }
                let (a, b) = self.buffers.split_at_mut(2 * pair + 1);
                for (l, r) in a[2 * pair][..n].iter_mut().zip(b[0][..n].iter_mut()) {
                    let m = if left_only { *l } else { 0.5 * (*l + *r) };
                    *l = m;
                    *r = m;
                }
            }
        }

        // 3. Volume, ramped over the block; meters.
        for (c, buffer) in self.buffers.iter_mut().enumerate() {
            let target = params.gain(c);
            let start = if self.current_gains[c].is_nan() {
                target
            } else {
                self.current_gains[c]
            };
            let step = (target - start) / n.max(1) as f32;
            let mut peak = 0f32;
            for (i, s) in buffer[..n].iter_mut().enumerate() {
                *s *= start + step * i as f32;
                peak = peak.max(s.abs());
            }
            self.current_gains[c] = target;
            // Safety mute: far too loud (feedback, a plugin gone wild) – the pair goes silent.
            let limit = f32::from_bits(params.safety_limit.load(Ordering::Relaxed));
            if limit > 0.0 && (peak > limit || !peak.is_finite()) && c / 2 < 64 {
                params.safety_tripped.fetch_or(1 << (c / 2), Ordering::Relaxed);
            }
        }
        // The silenced pairs: nothing out (also this block, which went over).
        let tripped = params.safety_tripped.load(Ordering::Relaxed);
        if tripped != 0 {
            for (c, buffer) in self.buffers.iter_mut().enumerate() {
                if c / 2 < 64 && tripped & (1 << (c / 2)) != 0 {
                    buffer[..n].fill(0.0);
                }
            }
        }
        // The brickwall limiters before the post-fader chains (unless set to come after them).
        if !params.limit_after_post.load(Ordering::Relaxed) {
            limit(params, &mut self.buffers, &mut self.limiter_gains, n);
        }
        // 4. The post-fader chains, on what goes out (at the level the interface plays it).
        for pair in 0..(self.buffers.len() / 2).min(MAX_PAIRS) {
            let index = POST_CHAIN_BASE + pair;
            if self.chains.0.get(index).is_none_or(|c| c.is_empty()) {
                continue;
            }
            let (gl, gr) = (params.post_gain(2 * pair), params.post_gain(2 * pair + 1));
            let (a, b) = self.buffers.split_at_mut(2 * pair + 1);
            let (l, r) = (&mut a[2 * pair][..n], &mut b[0][..n]);
            scale_by(l, gl);
            scale_by(r, gr);
            run_chain(params, index, self.chains.0.get_mut(index), l, r, seconds, &mut self.chain_power[index], None);
            scale_by(l, if gl > 1e-6 { 1.0 / gl } else { 0.0 });
            scale_by(r, if gr > 1e-6 { 1.0 / gr } else { 0.0 });
        }
        // 5. The limiters after the post-fader chains, where so set.
        if params.limit_after_post.load(Ordering::Relaxed) {
            limit(params, &mut self.buffers, &mut self.limiter_gains, n);
        }
        // The meters: what goes out (after the limiters and the post-fader chains, so a limited
        // output doesn't show as clipping).
        for (c, buffer) in self.buffers.iter().enumerate() {
            let mut peak = 0f32;
            let mut power = 0f64;
            for s in &buffer[..n] {
                peak = peak.max(s.abs());
                power += (*s as f64) * (*s as f64);
            }
            params.raise_meter(c, peak);
            rms_step(&mut self.channel_power[c], power / n.max(1) as f64, seconds);
            params.rms[c].store((self.channel_power[c].sqrt() as f32).to_bits(), Ordering::Relaxed);
        }
        // Each pair's loudness.
        let rate = f64::from_bits(params.sample_rate.load(Ordering::Relaxed));
        for (pair, meter) in self.pair_meters.iter_mut().enumerate() {
            meter.set_sample_rate(rate);
            meter.process(&self.buffers[2 * pair][..n], &self.buffers[2 * pair + 1][..n]);
            publish_loudness(&params.pair_loudness[pair], meter);
        }
    }
}

/// The brickwall limiters: no sample over the ceiling (at once), back up over ≈ 50 ms.
fn limit(params: &Params, buffers: &mut [Vec<f32>], gains: &mut [f32], n: usize) {
    {
        let rate = f64::from_bits(params.sample_rate.load(Ordering::Relaxed)).max(1.0);
        let release = 1.0 - (-1.0 / (0.05 * rate)).exp() as f32;
        for pair in 0..buffers.len() / 2 {
            let ceiling = params.limit(pair);
            if ceiling <= 0.0 {
                gains[pair] = 1.0;
                continue;
            }
            let mut g = gains[pair];
            let (a, b) = buffers.split_at_mut(2 * pair + 1);
            for (l, r) in a[2 * pair][..n].iter_mut().zip(b[0][..n].iter_mut()) {
                g += (1.0 - g) * release;
                let peak = l.abs().max(r.abs());
                if peak * g > ceiling {
                    g = ceiling / peak;
                }
                *l = (*l * g).clamp(-ceiling, ceiling);
                *r = (*r * g).clamp(-ceiling, ceiling);
            }
            gains[pair] = if g.is_finite() { g } else { 1.0 };
        }
    }
}

impl Core {
    /// Step 0: every mix source once through its chain, then every active input mix into its
    /// block – its sources with their gains, its gain (ramped over the block); its meters.
    fn mixes(&mut self, inputs: &impl Inputs, offset: usize, n: usize, seconds: f64) {
        let params = &*self.params;
        let any = params.mixes.iter().any(|m| m.active.load(Ordering::Relaxed));
        for k in 0..MAX_SOURCES {
            self.source_ready[k] = false;
            if !any {
                continue;
            }
            let input = MixInput::decode(params.sources[k].load(Ordering::Relaxed));
            let (a, b) = match input {
                MixInput::None => continue,
                MixInput::Upmix { from: UpmixFrom::App(app), .. } => match inputs.app(app, 0) {
                    Some(a) => (slice(a, offset, n), slice(inputs.app(app, 1).unwrap_or(a), offset, n)),
                    None => continue,
                },
                MixInput::Upmix { from: UpmixFrom::DevicePair(i), .. } => match (inputs.device(i), inputs.device(i + 1)) {
                    (Some(a), Some(b)) => (slice(a, offset, n), slice(b, offset, n)),
                    (Some(a), None) => (slice(a, offset, n), slice(a, offset, n)),
                    _ => continue,
                },
                MixInput::Upmix { from: UpmixFrom::Main, .. } => (slice(inputs.left(), offset, n), slice(inputs.right(), offset, n)),
                MixInput::App { app, channel } => match inputs.app(app, channel) {
                    Some(a) => (slice(a, offset, n), slice(inputs.app(app, channel + 1).unwrap_or(a), offset, n)),
                    None => continue,
                },
                MixInput::AppChannel { app, channel } => match inputs.app(app, channel) {
                    Some(a) => (slice(a, offset, n), slice(a, offset, n)),
                    None => continue,
                },
                MixInput::Device(i) => match inputs.device(i) {
                    Some(d) => (slice(d, offset, n), slice(d, offset, n)),
                    None => continue,
                },
                MixInput::DevicePair(i) => match (inputs.device(i), inputs.device(i + 1)) {
                    (Some(a), Some(b)) => (slice(a, offset, n), slice(b, offset, n)),
                    (Some(a), None) => (slice(a, offset, n), slice(a, offset, n)),
                    _ => continue,
                },
                MixInput::Main => (slice(inputs.left(), offset, n), slice(inputs.right(), offset, n)),
            };
            let [l, r] = &mut self.source_buffers[k];
            let (l, r) = (&mut l[..n], &mut r[..n]);
            let filled = copy(a, l);
            l[filled..].fill(0.0);
            let filled = copy(b, r);
            r[filled..].fill(0.0);
            // An upmix's part: made of both sides, on both (mono).
            if let MixInput::Upmix { part, .. } = input {
                let rate = f64::from_bits(params.sample_rate.load(Ordering::Relaxed));
                let settings = UpmixSettings {
                    crossover: f64::from_bits(params.upmix_crossover.load(Ordering::Relaxed)),
                    center_gain: f32::from_bits(params.upmix_center_gain.load(Ordering::Relaxed)),
                    lfe_gain: f32::from_bits(params.upmix_lfe_gain.load(Ordering::Relaxed)),
                    full_range: params.upmix_full_range.load(Ordering::Relaxed),
                };
                self.upmixes[k].part(part, &settings, rate, l, r);
            }
            // Its input gain, before the chain.
            let gain = f32::from_bits(params.source_gains[k].load(Ordering::Relaxed));
            if gain != 1.0 {
                for s in l.iter_mut().chain(r.iter_mut()) {
                    *s *= gain;
                }
            }
            let index = SOURCE_CHAIN_BASE + k;
            run_chain(params, index, self.chains.0.get_mut(index), l, r, seconds, &mut self.chain_power[index], None);
            for (cell, side) in params.source_peaks[k].iter().zip([&*l, &*r]) {
                let peak = side.iter().fold(0f32, |p, s| p.max(s.abs()));
                if peak > f32::from_bits(cell.load(Ordering::Relaxed)) {
                    cell.store(peak.to_bits(), Ordering::Relaxed);
                }
            }
            if params.source_detail.load(Ordering::Relaxed) {
                for (side, samples) in [&*l, &*r].into_iter().enumerate() {
                    let power = samples.iter().map(|s| (*s as f64) * (*s as f64)).sum::<f64>();
                    rms_step(&mut self.source_power[k][side], power / n.max(1) as f64, seconds);
                    params.source_rms[k][side].store((self.source_power[k][side].sqrt() as f32).to_bits(), Ordering::Relaxed);
                }
                let meter = &mut self.source_meters[k];
                meter.set_sample_rate(f64::from_bits(params.sample_rate.load(Ordering::Relaxed)));
                meter.process(l, r);
                publish_loudness(&params.source_loudness[k], meter);
            }
            self.source_ready[k] = true;
        }
        // Worked out this block (a mix playing into another one is added only once it is).
        let mut done = [false; MAX_MIXES + 1];
        // In their order, then any it left out.
        let ordered = (0..=MAX_MIXES).map(|slot| (params.mix_order[slot].load(Ordering::Relaxed) as usize).min(MAX_MIXES));
        for mix in ordered.chain(0..=MAX_MIXES) {
            if done[mix] {
                continue;
            }
            done[mix] = true;
            let settings = &params.mixes[mix];
            if !settings.active.load(Ordering::Relaxed) {
                self.mix_ready[mix] = false;
                self.mix_gains[mix] = f32::NAN;
                if self.mix_power[mix] != [0.0; 2] {
                    self.mix_power[mix] = [0.0; 2];
                    settings.rms.iter().for_each(|c| c.store(0, Ordering::Relaxed));
                }
                if self.mix_meters[mix].momentary().is_some() || self.mix_meters[mix].short_term().is_some() {
                    self.mix_meters[mix].reset();
                    publish_loudness(&settings.loudness, &self.mix_meters[mix]);
                }
                continue;
            }
            let [l, r] = &mut self.mix_buffers[mix];
            let (l, r) = (&mut l[..n], &mut r[..n]);
            l.fill(0.0);
            r.fill(0.0);
            for (index, gain_left, gain_right) in &settings.sources {
                let Some(k) = (index.load(Ordering::Relaxed) as usize).checked_sub(1) else { continue };
                if k >= MAX_SOURCES || !self.source_ready[k] {
                    continue;
                }
                let (gl, gr) = (Stage::gain(gain_left), Stage::gain(gain_right));
                let [a, b] = &self.source_buffers[k];
                l.iter_mut().zip(&a[..n]).for_each(|(o, x)| *o += x * gl);
                r.iter_mut().zip(&b[..n]).for_each(|(o, x)| *o += x * gr);
            }
            // The mixes playing into it (worked out before it, after their faders).
            for child in 0..MAX_MIXES {
                let into = &params.mixes[child].into;
                // Its sides into this one's (left to left, to right, right to left, to right).
                let side = |s: usize, t: usize| mix < MAX_MIXES && load128(&into[s]) >> (2 * mix + t) & 1 != 0;
                let bits = [side(0, 0), side(0, 1), side(1, 0), side(1, 1)];
                if child == mix || !done[child] || !self.mix_ready[child] || !bits.contains(&true) {
                    continue;
                }
                let (dst, src) = if child < mix {
                    let (a, b) = self.mix_buffers.split_at_mut(mix);
                    (&mut b[0], &a[child])
                } else {
                    let (a, b) = self.mix_buffers.split_at_mut(child);
                    (&mut a[mix], &b[0])
                };
                // Its left and right onto this one's left and right, as routed.
                for (on, from, to) in bits.into_iter().zip([(0, 0), (0, 1), (1, 0), (1, 1)]).map(|(on, (f, t))| (on, f, t)) {
                    if on {
                        dst[to][..n].iter_mut().zip(&src[from][..n]).for_each(|(o, x)| *o += x);
                    }
                }
            }
            let [l, r] = &mut self.mix_buffers[mix];
            let (l, r) = (&mut l[..n], &mut r[..n]);
            // The mix's own chain, on the sum of its sources (before its pan and gain). The
            // stereo mix's own sources go through its chain with the rest of it (in `block`).
            if mix < MAX_MIXES {
                let index = MIX_CHAIN_BASE + mix;
                run_chain(params, index, self.chains.0.get_mut(index), l, r, seconds, &mut self.chain_power[index], None);
            }
            let target = Stage::gain(&settings.gain);
            let start = if self.mix_gains[mix].is_nan() { target } else { self.mix_gains[mix] };
            let step = (target - start) / n.max(1) as f32;
            let (mut peak_l, mut peak_r) = (0f32, 0f32);
            let (mut power_l, mut power_r) = (0f64, 0f64);
            let (bl, br) = (Stage::gain(&settings.balance[0]), Stage::gain(&settings.balance[1]));
            for (i, (a, b)) in l.iter_mut().zip(r.iter_mut()).enumerate() {
                let g = start + step * i as f32;
                *a *= g * bl;
                *b *= g * br;
            }
            // The mix's post-fader chain, on what it plays out.
            if mix < MAX_MIXES {
                let index = MIX_POST_CHAIN_BASE + mix;
                run_chain(params, index, self.chains.0.get_mut(index), l, r, seconds, &mut self.chain_power[index], None);
            }
            for (a, b) in l.iter().zip(r.iter()) {
                peak_l = peak_l.max(a.abs());
                peak_r = peak_r.max(b.abs());
                power_l += (*a as f64) * (*a as f64);
                power_r += (*b as f64) * (*b as f64);
            }
            self.mix_gains[mix] = target;
            for (side, power) in [power_l, power_r].into_iter().enumerate() {
                rms_step(&mut self.mix_power[mix][side], power / n.max(1) as f64, seconds);
                settings.rms[side].store((self.mix_power[mix][side].sqrt() as f32).to_bits(), Ordering::Relaxed);
            }
            let meter = &mut self.mix_meters[mix];
            meter.set_sample_rate(f64::from_bits(params.sample_rate.load(Ordering::Relaxed)));
            meter.process(l, r);
            publish_loudness(&settings.loudness, meter);
            for (cell, peak) in settings.peaks.iter().zip([peak_l, peak_r]) {
                if peak > f32::from_bits(cell.load(Ordering::Relaxed)) {
                    cell.store(peak.to_bits(), Ordering::Relaxed);
                }
            }
            self.mix_ready[mix] = true;
        }
    }
}

/// Adds the input mixes' sides sent to an output channel to it.
fn add_mixes(params: &Params, buffer: &mut [f32], mix_buffers: &[[Vec<f32>; 2]], mix_ready: &[bool], channel: usize) {
    if channel >= MAX_MIX_OUTPUTS {
        return;
    }
    for mix in (0..MAX_MIXES).filter(|&m| mix_ready[m]) {
        for (side, cells) in params.mixes[mix].outputs.iter().enumerate() {
            if load128(cells) >> channel & 1 != 0 {
                buffer.iter_mut().zip(&mix_buffers[mix][side]).for_each(|(o, x)| *o += x);
            }
        }
    }
}

fn load128(cells: &[AtomicU64; 2]) -> u128 {
    cells[0].load(Ordering::Relaxed) as u128 | (cells[1].load(Ordering::Relaxed) as u128) << 64
}

fn store128(cells: &[AtomicU64; 2], value: u128) {
    cells[0].store(value as u64, Ordering::Relaxed);
    cells[1].store((value >> 64) as u64, Ordering::Relaxed);
}

/// Runs chain `index` (a pair's, or a mix source's) on a stereo block: its effects, the pair
/// hook (pairs only), and the automatic gain that keeps the chain as loud as its input, if on.
/// The same for every chain.
#[allow(clippy::too_many_arguments)]
fn scale_by(buffer: &mut [f32], gain: f32) {
    if gain != 1.0 {
        buffer.iter_mut().for_each(|s| *s *= gain);
    }
}

fn run_chain(
    params: &Params,
    index: usize,
    effects: Option<&mut Vec<Effect>>,
    l: &mut [f32],
    r: &mut [f32],
    seconds: f64,
    power: &mut (f64, f64),
    hook: Option<(&mut PairHook, usize)>,
) {
    let n = l.len().min(r.len());
    let compensate = params.auto_gain.get(index).is_some_and(|a| a.load(Ordering::Relaxed));
    let smoothing = gain::smoothing(seconds);
    if compensate {
        power.0 = gain::average(power.0, gain::mean_square(l, r), smoothing);
    }
    for effect in effects.into_iter().flatten() {
        effect.process(l, r, seconds);
    }
    if let Some((hook, pair)) = hook {
        hook(pair, l, r);
    }
    let Some(current) = params.auto_gain_current.get(index) else { return };
    if !compensate {
        // Off: start from scratch the next time it is switched on.
        current.store(1f32.to_bits(), Ordering::Relaxed);
        *power = (0.0, 0.0);
        return;
    }
    power.1 = gain::average(power.1, gain::mean_square(l, r), smoothing);
    // Follow the target slowly (≈ 1 s) and ramp within the block, so the gain never jumps.
    let start = f32::from_bits(current.load(Ordering::Relaxed));
    let target = match gain::correction(power.0, power.1) {
        Some(correction) => start + (correction as f32 - start) * (1.0 - (-seconds).exp()) as f32,
        None => start,
    };
    let step = (target - start) / n.max(1) as f32;
    for (i, (a, b)) in l.iter_mut().zip(r.iter_mut()).enumerate() {
        let g = start + step * (i + 1) as f32;
        *a *= g;
        *b *= g;
    }
    current.store(target.to_bits(), Ordering::Relaxed);
}

fn copy(source: &[f32], out: &mut [f32]) -> usize {
    let m = out.len().min(source.len());
    out[..m].copy_from_slice(&source[..m]);
    m
}

#[cfg(test)]
mod tests;
