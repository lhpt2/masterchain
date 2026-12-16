//! Clock bridge: hands audio from the engine's clock to an interface with its own clock
//! (docs/OWN_AGGREGATE.md, phase 1).
//!
//! The engine thread writes into [`BridgeIn`], the interface's IOProc reads from [`BridgeOut`].
//! Between them sit a lock-free ring (rtrb) and an adaptive resampler (rubato). It converts the
//! nominal rates (e.g. engine 48 kHz → Bluetooth 44.1 kHz) and follows the clock drift: a PI
//! controller keeps the ring's fill at a target by nudging the ratio (at most ±0.2 %).
//! If the ring runs dry, the output fades out and fades back in once there is enough again.
//!
//! Nothing allocates or locks after [`bridge`] returns.

use std::sync::atomic::{AtomicI64, AtomicU64, Ordering};
use std::sync::Arc;

use audioadapter_buffers::direct::InterleavedSlice;
use rubato::{
    Adjustable, Async, FixedAsync, PolynomialDegree, Resampler, SincInterpolationParameters,
    SincInterpolationType, WindowFunction,
};

/// Output frames the resampler makes per step. Small, so the added latency stays small.
const CHUNK: usize = 64;
/// Most the controller moves the ratio (relative): ±0.2 % = ±2000 ppm.
const MAX_CORRECTION: f64 = 0.002;
/// Length of the fades at an underrun, in output frames.
const FADE_FRAMES: usize = 256;
/// What the fill must not drop below while playing (a fade's input and two chunks), about:
/// the target needs it on top of both buffers.
pub const RESERVE_FRAMES: usize = FADE_FRAMES + 2 * CHUNK;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Quality {
    /// Windowed sinc, short filter: the default.
    Sinc,
    /// Cubic polynomial: cheaper, for many interfaces or weak machines.
    Poly,
}

/// Counters the main thread may read while the audio runs.
#[derive(Default, Debug)]
pub struct BridgeStats {
    /// Input frames waiting in the ring.
    pub fill: AtomicU64,
    /// Frames the writer had to drop (ring full).
    pub overruns: AtomicU64,
    /// Times the reader ran dry and faded out.
    pub underruns: AtomicU64,
    /// The controller's correction in ppm (positive: the engine runs fast against the interface, more is read).
    pub correction_ppm: AtomicI64,
    /// Host time (seconds, as f64 bits) of the last write.
    written_at: AtomicU64,
}

/// The engine side.
pub struct BridgeIn {
    producer: rtrb::Producer<f32>,
    channels: usize,
    stats: Arc<BridgeStats>,
}

impl BridgeIn {
    /// Writes interleaved frames. What doesn't fit is dropped and counted. `now` is the host time
    /// in seconds (the same clock the reader passes), taken at the start of the engine's cycle.
    pub fn write(&mut self, interleaved: &[f32], now: f64) {
        let frames = interleaved.len() / self.channels;
        let room = self.producer.slots() / self.channels;
        let take = frames.min(room);
        if take < frames {
            self.stats.overruns.fetch_add((frames - take) as u64, Ordering::Relaxed);
        }
        if take == 0 {
            return;
        }
        if let Ok(mut chunk) = self.producer.write_chunk(take * self.channels) {
            let (first, second) = chunk.as_mut_slices();
            let split = first.len();
            first.copy_from_slice(&interleaved[..split]);
            second.copy_from_slice(&interleaved[split..take * self.channels]);
            chunk.commit_all();
        }
        self.stats.written_at.store(now.to_bits(), Ordering::Release);
    }

    pub fn stats(&self) -> Arc<BridgeStats> {
        self.stats.clone()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum State {
    /// Waiting until the ring holds the target fill; silence.
    Filling,
    Playing,
    /// Ran (almost) dry: the remaining input fades out.
    FadingOut,
    /// Far too much waiting (the interface started late or stalled): fades out, then skips to
    /// the target fill and fades in again. The controller would take minutes for it (±0.2 %).
    Trimming,
}

/// The interface side.
pub struct BridgeOut {
    consumer: rtrb::Consumer<f32>,
    channels: usize,
    resampler: Async<f32>,
    input: Vec<f32>,
    staged: Vec<f32>,
    staged_at: usize,
    staged_len: usize,
    target: f64,
    smoothed_fill: f64,
    integral: f64,
    device_rate: f64,
    engine_rate: f64,
    gain: f32,
    state: State,
    stats: Arc<BridgeStats>,
}

/// A bridge for `channels` interleaved channels from `engine_rate` to `device_rate`.
/// `target_frames` is the fill (in engine frames) the controller keeps: about two of the larger
/// of both buffer sizes. The ring holds four times that.
pub fn bridge(
    channels: usize,
    engine_rate: f64,
    device_rate: f64,
    target_frames: usize,
    quality: Quality,
) -> (BridgeIn, BridgeOut) {
    let channels = channels.max(1);
    let target_frames = target_frames.max(CHUNK * 2);
    let (producer, consumer) = rtrb::RingBuffer::new(target_frames * 4 * channels);
    let ratio = device_rate / engine_rate;
    let max_relative = 1.0 + 2.0 * MAX_CORRECTION;
    let resampler = match quality {
        Quality::Sinc => {
            let parameters = SincInterpolationParameters::new(64, WindowFunction::BlackmanHarris2)
                .oversampling_factor(128)
                .interpolation(SincInterpolationType::Linear);
            Async::new_sinc(ratio, max_relative, &parameters, CHUNK, channels, FixedAsync::Output)
        }
        Quality::Poly => Async::new_poly(
            ratio,
            max_relative,
            PolynomialDegree::Cubic,
            CHUNK,
            channels,
            FixedAsync::Output,
        ),
    }
    .expect("valid resampler parameters");
    let input = vec![0.0; resampler.input_frames_max() * channels];
    let stats = Arc::new(BridgeStats::default());
    (
        BridgeIn { producer, channels, stats: stats.clone() },
        BridgeOut {
            consumer,
            channels,
            resampler,
            input,
            staged: vec![0.0; CHUNK * channels],
            staged_at: 0,
            staged_len: 0,
            target: target_frames as f64,
            smoothed_fill: target_frames as f64,
            integral: 0.0,
            device_rate,
            engine_rate,
            gain: 0.0,
            state: State::Filling,
            stats,
        },
    )
}

impl BridgeOut {
    /// Fills `out` (interleaved) completely: with audio, or silence while the ring is short.
    /// `now` is the host time in seconds at the start of the interface's cycle.
    pub fn read(&mut self, out: &mut [f32], now: f64) {
        if self.state == State::Playing {
            self.control(now, out.len() / self.channels);
        }
        let mut at = 0;
        while at < out.len() {
            if self.staged_at == self.staged_len {
                self.make_chunk();
            }
            let take = (self.staged_len - self.staged_at).min(out.len() - at);
            out[at..at + take].copy_from_slice(&self.staged[self.staged_at..self.staged_at + take]);
            self.staged_at += take;
            at += take;
        }
    }

    /// The ratio the resampler uses now (output/input), drift correction included.
    pub fn ratio(&self) -> f64 {
        self.resampler.resample_ratio()
    }

    pub fn stats(&self) -> Arc<BridgeStats> {
        self.stats.clone()
    }

    fn fill(&self) -> usize {
        self.consumer.slots() / self.channels
    }

    fn make_chunk(&mut self) {
        self.staged_at = 0;
        self.staged_len = CHUNK * self.channels;
        let fill = self.fill();
        self.stats.fill.store(fill as u64, Ordering::Relaxed);
        let needed = self.resampler.input_frames_next();
        // Input frames one fade takes, plus a chunk to spare.
        let reserve = needed + (FADE_FRAMES as f64 / self.ratio()).ceil() as usize + needed;

        match self.state {
            State::Filling => {
                if fill as f64 >= self.target {
                    // Silent still (the gain is 0): what came beyond the target goes at once.
                    self.skip_to_target();
                    self.state = State::Playing;
                    self.smoothed_fill = self.target;
                } else {
                    self.staged.fill(0.0);
                    return;
                }
            }
            State::Playing if fill < reserve => {
                self.state = State::FadingOut;
                self.stats.underruns.fetch_add(1, Ordering::Relaxed);
            }
            State::Playing if fill as f64 > self.target * 2.0 + needed as f64 => self.state = State::Trimming,
            State::FadingOut if fill as f64 >= self.target => self.state = State::Playing,
            _ => {}
        }
        if fill < needed {
            // Only if the fade had no reserve (a sudden stop): silence from here on.
            self.restart();
            self.staged.fill(0.0);
            return;
        }

        if let Ok(chunk) = self.consumer.read_chunk(needed * self.channels) {
            let (first, second) = chunk.as_slices();
            self.input[..first.len()].copy_from_slice(first);
            self.input[first.len()..first.len() + second.len()].copy_from_slice(second);
            chunk.commit_all();
        }
        let input = InterleavedSlice::new(&self.input[..needed * self.channels], self.channels, needed)
            .expect("input sized for the resampler");
        let mut output = InterleavedSlice::new_mut(&mut self.staged, self.channels, CHUNK)
            .expect("output sized for the resampler");
        if self.resampler.process_into_buffer(&input, &mut output, None).is_err() {
            self.staged.fill(0.0);
            return;
        }

        // Fades: one step per output frame.
        let step = 1.0 / FADE_FRAMES as f32;
        let towards = if matches!(self.state, State::FadingOut | State::Trimming) { 0.0 } else { 1.0 };
        if self.gain != towards {
            for frame in self.staged.chunks_exact_mut(self.channels) {
                self.gain = if towards > self.gain {
                    (self.gain + step).min(1.0)
                } else {
                    (self.gain - step).max(0.0)
                };
                for sample in frame {
                    *sample *= self.gain;
                }
            }
            if self.state == State::FadingOut && self.gain == 0.0 {
                self.restart();
            } else if self.state == State::Trimming && self.gain == 0.0 {
                self.resampler.reset();
                self.skip_to_target();
                self.smoothed_fill = self.target;
                self.integral = 0.0;
                self.state = State::Playing;
            }
        }
    }

    /// Drops what waits beyond the target fill (only while silent).
    fn skip_to_target(&mut self) {
        let excess = self.fill().saturating_sub(self.target as usize);
        if excess > 0 {
            if let Ok(chunk) = self.consumer.read_chunk(excess * self.channels) {
                chunk.commit_all();
            }
        }
    }

    /// After running dry: the leftover input and the resampler's history would join the next
    /// audio without a gap, so both go. The next audio fades in.
    fn restart(&mut self) {
        self.gain = 0.0;
        self.state = State::Filling;
        // What the controller had learned belongs to before the gap; kept, a wound-up integral
        // would drive it dry again at once.
        self.integral = 0.0;
        self.stats.correction_ppm.store(0, Ordering::Relaxed);
        self.resampler.reset();
        let left = self.consumer.slots();
        if let Ok(chunk) = self.consumer.read_chunk(left) {
            chunk.commit_all();
        }
    }

    /// PI controller on the fill, once per interface cycle.
    ///
    /// The ring's fill jumps by a whole engine buffer at each write. Read as it is, it would show a
    /// sawtooth whose phase follows the very drift it should measure. So the frames the engine has
    /// made since its last write (by the clock) count as in the ring already.
    fn control(&mut self, now: f64, frames: usize) {
        let written_at = f64::from_bits(self.stats.written_at.load(Ordering::Acquire));
        // A time far off (another clock, or the engine stalled): nothing pending rather than a
        // made-up 0.1 s that would push the controller to its limit.
        let since = now - written_at;
        let pending = if (0.0..0.1).contains(&since) { since * self.engine_rate } else { 0.0 };
        let fill = self.fill() as f64 + pending;
        let seconds = frames as f64 / self.device_rate;
        let alpha = (seconds / 0.1).min(1.0);
        self.smoothed_fill += (fill - self.smoothed_fill) * alpha;
        // Error in seconds of audio.
        let error = (self.smoothed_fill - self.target) / self.engine_rate;
        // Loop: d(fill)/dt ≈ -rate·correction. KP gives about 5 s to settle, KI critical damping.
        const KP: f64 = 0.2;
        const KI: f64 = KP * KP / 4.0;
        // Anti-windup: at the limit, the integral only moves back.
        let integral = (self.integral + error * seconds).clamp(-MAX_CORRECTION / KI, MAX_CORRECTION / KI);
        let unclamped = KP * error + KI * integral;
        if unclamped.abs() <= MAX_CORRECTION || integral.abs() < self.integral.abs() {
            self.integral = integral;
        }
        let correction = (KP * error + KI * self.integral).clamp(-MAX_CORRECTION, MAX_CORRECTION);
        self.stats.correction_ppm.store((correction * 1e6) as i64, Ordering::Relaxed);
        // Too full: read faster, i.e. fewer output frames per input frame.
        let _ = self.resampler.set_resample_ratio_relative(1.0 / (1.0 + correction), true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Plays `seconds` of a sine from an engine clock at `engine_rate·(1+ppm)` to an interface at
    /// `device_rate`, both in blocks of `block` frames. `gap` stops the engine for that time span.
    /// Returns the bridge's stats, the fills after `settle` seconds and the interface's samples.
    fn run(
        engine_rate: f64,
        device_rate: f64,
        ppm: f64,
        seconds: f64,
        settle: f64,
        quality: Quality,
        gap: Option<(f64, f64)>,
    ) -> (Arc<BridgeStats>, Vec<usize>, Vec<f32>) {
        run_sized(engine_rate, device_rate, ppm, seconds, settle, quality, gap, 512, 2048)
    }

    #[allow(clippy::too_many_arguments)]
    fn run_sized(
        engine_rate: f64,
        device_rate: f64,
        ppm: f64,
        seconds: f64,
        settle: f64,
        quality: Quality,
        gap: Option<(f64, f64)>,
        block: usize,
        target: usize,
    ) -> (Arc<BridgeStats>, Vec<usize>, Vec<f32>) {
        let (mut input, mut output) = bridge(2, engine_rate, device_rate, target, quality);
        let stats = input.stats();
        let real_engine_rate = engine_rate * (1.0 + ppm / 1e6);
        let (mut engine_time, mut device_time) = (0.0, 0.0);
        let mut phase = 0.0f64;
        let mut engine_buffer = vec![0.0f32; block * 2];
        let mut device_buffer = vec![0.0f32; block * 2];
        let mut fills = Vec::new();
        let mut played = Vec::new();
        while device_time < seconds {
            if engine_time <= device_time {
                for frame in engine_buffer.chunks_exact_mut(2) {
                    let value = (phase.sin() * 0.5) as f32;
                    phase += 2.0 * std::f64::consts::PI * 1000.0 / engine_rate;
                    frame[0] = value;
                    frame[1] = value;
                }
                let paused = gap.is_some_and(|(from, to)| engine_time >= from && engine_time < to);
                if !paused {
                    input.write(&engine_buffer, engine_time);
                }
                engine_time += block as f64 / real_engine_rate;
            } else {
                output.read(&mut device_buffer, device_time);
                if device_time >= settle {
                    fills.push(output.fill());
                }
                played.extend(device_buffer.iter().step_by(2));
                device_time += block as f64 / device_rate;
            }
        }
        (stats, fills, played)
    }

    fn assert_steady(engine_rate: f64, device_rate: f64, ppm: f64) {
        let (stats, fills, _) = run(engine_rate, device_rate, ppm, 90.0, 45.0, Quality::Poly, None);
        let (low, high) = (*fills.iter().min().unwrap(), *fills.iter().max().unwrap());
        assert_eq!(stats.underruns.load(Ordering::Relaxed), 0, "{engine_rate}→{device_rate} {ppm} ppm");
        assert_eq!(stats.overruns.load(Ordering::Relaxed), 0, "{engine_rate}→{device_rate} {ppm} ppm");
        // Target 2048, the fill moves by an engine and an interface block around it.
        assert!(low > 2048 - 1200 && high < 2048 + 1200, "{engine_rate}→{device_rate} {ppm} ppm: fill {low}…{high}");
        let correction = stats.correction_ppm.load(Ordering::Relaxed) as f64;
        assert!((correction - ppm).abs() < 30.0, "correction {correction} ppm for drift {ppm} ppm");
    }

    /// Real sizes: 11 ms buffers on both sides. The target must hold both sawtooths (engine and
    /// interface buffer) plus the fade reserve: `RESERVE_FRAMES` plus a margin, as the app sets it.
    #[test]
    fn small_buffers() {
        let target = 528 + 528 + RESERVE_FRAMES + 192;
        let (stats, _, _) = run_sized(48000.0, 48000.0, 100.0, 60.0, 30.0, Quality::Poly, None, 528, target);
        assert_eq!(stats.underruns.load(Ordering::Relaxed), 0);
        let correction = stats.correction_ppm.load(Ordering::Relaxed) as f64;
        assert!((correction - 100.0).abs() < 30.0, "correction {correction}");
    }

    #[test]
    fn same_rate_with_drift() {
        for ppm in [-200.0, 0.0, 200.0] {
            assert_steady(48000.0, 48000.0, ppm);
        }
    }

    #[test]
    fn rate_change_with_drift() {
        for ppm in [-200.0, 200.0] {
            assert_steady(48000.0, 44100.0, ppm);
            assert_steady(44100.0, 48000.0, ppm);
        }
    }

    /// The largest jump between two neighbouring samples: a 1 kHz sine at 0.5 jumps at most
    /// 0.5·2π·1000/44100 ≈ 0.071.
    fn largest_step(samples: &[f32]) -> f32 {
        samples.windows(2).map(|pair| (pair[1] - pair[0]).abs()).fold(0.0, f32::max)
    }

    #[test]
    fn sinc_resampling_is_clean() {
        let (stats, _, played) = run(48000.0, 44100.0, 100.0, 5.0, 4.0, Quality::Sinc, None);
        assert_eq!(stats.underruns.load(Ordering::Relaxed), 0);
        let playing: Vec<f32> = played.into_iter().skip_while(|value| *value == 0.0).collect();
        assert!(largest_step(&playing) < 0.075, "step {}", largest_step(&playing));
        let peak = playing[playing.len() / 2..].iter().fold(0.0f32, |peak, value| peak.max(value.abs()));
        assert!((peak - 0.5).abs() < 0.02, "peak {peak}");
    }

    /// The interface starts 0.3 s after the engine (Bluetooth): it must not keep those 0.3 s.
    #[test]
    fn late_start_keeps_only_the_target() {
        let block = 512;
        let (mut input, mut output) = bridge(2, 48000.0, 48000.0, 2048, Quality::Poly);
        let engine_buffer = vec![0.1f32; block * 2];
        let mut device_buffer = vec![0.0f32; block * 2];
        let mut time = 0.0;
        while time < 0.3 {
            input.write(&engine_buffer, time);
            time += block as f64 / 48000.0;
        }
        for _ in 0..200 {
            input.write(&engine_buffer, time);
            output.read(&mut device_buffer, time);
            time += block as f64 / 48000.0;
        }
        assert!(output.fill() < 2048 + 1200, "fill {}", output.fill());
    }

    #[test]
    fn underrun_fades_without_click() {
        let (stats, _, played) = run(48000.0, 48000.0, 0.0, 6.0, 5.0, Quality::Poly, Some((2.0, 2.5)));
        assert!(stats.underruns.load(Ordering::Relaxed) >= 1);
        let playing: Vec<f32> = played.into_iter().skip_while(|value| *value == 0.0).collect();
        // A sine step plus a fade step at most.
        assert!(largest_step(&playing) < 0.071 + 0.01, "step {}", largest_step(&playing));
        // The controller isn't stuck at a limit after the gap (no drift here).
        let correction = stats.correction_ppm.load(Ordering::Relaxed);
        assert!(correction.abs() < 300, "correction after the gap {correction} ppm");
        // It plays again at the end.
        let peak = playing[playing.len() - 4800..].iter().fold(0.0f32, |peak, value| peak.max(value.abs()));
        assert!(peak > 0.45, "peak after the gap {peak}");
    }
}
