//! The shared engine (crate masterchain-engine) for the macOS app: routing, aux outputs and
//! volume in Rust; each pair's effect chain is the app's own, called back per pair.
//!
//! Core Audio hands over channels inside (possibly interleaved) buffers, so a channel is a
//! pointer with a stride. Inputs are copied into contiguous blocks first, the result is written
//! back with the outputs' strides.

use crate::guarded;
use masterchain_core::routing::ChannelSource;
use masterchain_engine::{self as shared, Inputs, MAX_FRAMES};
use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::sync::{Arc, Mutex};

/// A channel inside a buffer: `frames` samples, `stride` floats apart. `data` may be null (none).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct McInput {
    pub data: *const f32,
    pub stride: usize,
    pub frames: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct McOutput {
    pub data: *mut f32,
    pub stride: usize,
    pub frames: usize,
}

/// Runs a pair's effect chain in place on its two channels (audio thread).
pub type McPairChain = Option<unsafe extern "C" fn(context: *mut c_void, pair: usize, left: *mut f32, right: *mut f32, frames: usize)>;

/// Most device inputs that can be routed.
const MAX_INPUTS: usize = 64;
/// Most applications captured on their own (input mixes' sources), and channels of each.
use shared::{MAX_APPS, MAX_APP_CHANNELS};

struct Blocks {
    left: Vec<f32>,
    right: Vec<f32>,
    device: Vec<Vec<f32>>,
    /// How many of `device` hold this block's inputs, and their lengths.
    device_count: usize,
    lengths: [usize; MAX_INPUTS + 2],
    /// Captured applications (their channels) and their lengths (0: no such channel).
    apps: Vec<Vec<Vec<f32>>>,
    app_count: usize,
    app_lengths: [[usize; MAX_APP_CHANNELS]; MAX_APPS],
}

impl Inputs for Blocks {
    fn left(&self) -> &[f32] {
        &self.left[..self.lengths[0]]
    }
    fn right(&self) -> &[f32] {
        &self.right[..self.lengths[1]]
    }
    fn device(&self, index: usize) -> Option<&[f32]> {
        (index < self.device_count).then(|| &self.device[index][..self.lengths[index + 2]])
    }
    fn app(&self, index: usize, channel: usize) -> Option<&[f32]> {
        let n = *self.app_lengths.get(index).filter(|_| index < self.app_count)?.get(channel)?;
        (n > 0).then(|| &self.apps[index][channel][..n])
    }
}

/// A mix source: `kind` 0 none, 1 a captured application (`index` among the applications
/// handed to `mc_engine_process`), 2 a device input (mono), 3 two device inputs from `index` on
/// (stereo).
#[repr(C)]
#[derive(Clone, Copy)]
pub struct McSourceInput {
    pub kind: u8,
    pub index: u32,
    pub channel: u32,
}

/// A source in an input mix: the mix source (index in `mc_engine_set_sources`) and its linear
/// gains to the mix's left and right.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct McMixSource {
    pub source: u32,
    pub gain_left: f32,
    pub gain_right: f32,
}

struct AudioSide {
    core: shared::Core,
    blocks: Blocks,
}

pub struct McEngine {
    /// Main thread: hands over chains.
    handle: Mutex<shared::Handle>,
    params: Arc<shared::Params>,
    /// Only used by `mc_engine_process`, on the audio thread.
    audio: UnsafeCell<AudioSide>,
}

// The audio side is used by one thread at a time (the audio thread); the rest are atomics.
unsafe impl Sync for McEngine {}

struct ContextPtr(*mut c_void);
// The app guarantees the context outlives the engine and may be used from the audio thread.
unsafe impl Send for ContextPtr {}

impl ContextPtr {
    /// (A method, so closures capture the whole wrapper, not its raw pointer field.)
    fn get(&self) -> *mut c_void {
        self.0
    }
}

/// Copies up to `n` samples of a strided channel from `offset` into `out`; returns how many.
unsafe fn gather(input: &McInput, offset: usize, n: usize, out: &mut [f32]) -> usize {
    if input.data.is_null() || offset >= input.frames {
        return 0;
    }
    let m = n.min(input.frames - offset).min(out.len());
    let stride = input.stride.max(1);
    for (i, sample) in out[..m].iter_mut().enumerate() {
        *sample = *input.data.add((offset + i) * stride);
    }
    m
}

/// An engine for `channels` output channels. `chain(context, pair, left, right, frames)` runs
/// each pair's effects (null: none); `context` must stay valid until `mc_engine_free`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_new(channels: usize, chain: McPairChain, context: *mut c_void) -> *mut McEngine {
    guarded(std::ptr::null_mut(), || {
        let hook: Option<shared::PairHook> = chain.map(|f| {
            let context = ContextPtr(context);
            Box::new(move |pair: usize, left: &mut [f32], right: &mut [f32]| {
                let frames = left.len().min(right.len());
                // SAFETY: see above; the slices are valid for `frames` samples.
                unsafe { f(context.get(), pair, left.as_mut_ptr(), right.as_mut_ptr(), frames) };
            }) as shared::PairHook
        });
        let (handle, core) = shared::new(channels, hook);
        let blocks = Blocks {
            left: vec![0.0; MAX_FRAMES],
            right: vec![0.0; MAX_FRAMES],
            device: (0..MAX_INPUTS).map(|_| vec![0.0; MAX_FRAMES]).collect(),
            device_count: 0,
            lengths: [0; MAX_INPUTS + 2],
            apps: (0..MAX_APPS).map(|_| (0..MAX_APP_CHANNELS).map(|_| vec![0.0; MAX_FRAMES]).collect()).collect(),
            app_count: 0,
            app_lengths: [[0; MAX_APP_CHANNELS]; MAX_APPS],
        };
        let params = handle.params().clone();
        Box::into_raw(Box::new(McEngine { handle: Mutex::new(handle), params, audio: UnsafeCell::new(AudioSide { core, blocks }) }))
    })
}

/// Source per output channel, as stored (0 off, 1 L, 2 R, 3 L+R, 64 + n input n); live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_routes(engine: *mut McEngine, routes: *const u8, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let raw: &[u8] = if routes.is_null() { &[] } else { std::slice::from_raw_parts(routes, count) };
        let routes: Vec<ChannelSource> = raw.iter().map(|&r| ChannelSource::from_raw(r as i64)).collect();
        engine.params.set_routes(&routes);
    })
}

/// Linear gain per output channel (volume, mute); channels without an entry play at 1. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_gains(engine: *mut McEngine, gains: *const f32, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let gains: &[f32] = if gains.is_null() { &[] } else { std::slice::from_raw_parts(gains, count) };
        engine.params.set_gains(gains);
    })
}

/// Per output pair: a brickwall limiter's ceiling (linear; 0: off). Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_limits(engine: *mut McEngine, ceilings: *const f32, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let ceilings: &[f32] = if ceilings.is_null() { &[] } else { std::slice::from_raw_parts(ceilings, count) };
        engine.params.set_limits(ceilings);
    })
}

/// The limiters after the post-fader chains (true) or before them (false, the default). Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_limit_after_post(engine: *mut McEngine, after: bool) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_limit_after_post(after);
        }
    })
}

/// Per output channel: the gain its pair's post-fader chain hears it at. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_post_gains(engine: *mut McEngine, gains: *const f32, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let gains: &[f32] = if gains.is_null() { &[] } else { std::slice::from_raw_parts(gains, count) };
        engine.params.set_post_gains(gains);
    })
}

/// The device's sample rate (the meters' and loudness' timing). Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_sample_rate(engine: *mut McEngine, rate: f64) {
    guarded((), || {
        if let Some(engine) = engine.as_ref() {
            engine.params.set_sample_rate(rate);
        }
    })
}

/// Per pair: automatic gain compensation for its whole chain. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_auto_gain(engine: *mut McEngine, enabled: *const bool, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let enabled: &[bool] = if enabled.is_null() { &[] } else { std::slice::from_raw_parts(enabled, count) };
        engine.params.set_auto_gain(enabled);
    })
}

/// The correction the automatic gain applies to a pair right now, in dB.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_auto_gain_db(engine: *mut McEngine, pair: usize) -> f64 {
    guarded(0.0, || engine.as_ref().map_or(0.0, |e| e.params.auto_gain_db(pair)))
}

/// The output channels an input mix's sides are added to (bit n: channel n; the low and high
/// 64 bits each), before their pairs' chains. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mix_outputs(engine: *mut McEngine, mix: usize, left_low: u64, left_high: u64, right_low: u64, right_high: u64) {
    guarded((), || {
        if let Some(engine) = engine.as_ref() {
            engine.params.set_mix_outputs(mix, wide(left_low, left_high), wide(right_low, right_high));
        }
    })
}

fn wide(low: u64, high: u64) -> u128 {
    low as u128 | (high as u128) << 64
}

/// An input mix (`mix` < MC_MAX_MIXES): whether it runs, its linear gain, its sources. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mix(engine: *mut McEngine, mix: usize, active: bool, gain: f32, sources: *const McMixSource, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let raw: &[McMixSource] = if sources.is_null() { &[] } else { std::slice::from_raw_parts(sources, count) };
        let sources: Vec<shared::MixSource> = raw
            .iter()
            .map(|s| shared::MixSource { source: s.source as usize, gain_left: s.gain_left, gain_right: s.gain_right })
            .collect();
        engine.params.set_mix(mix, active, gain, &sources);
    })
}

/// The mix sources (at most MC_MAX_SOURCES): each runs once per block through its own chain
/// (index MC_SOURCE_CHAIN_BASE + its index in the chains); mixes take them by index. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_sources(engine: *mut McEngine, sources: *const McSourceInput, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let raw: &[McSourceInput] = if sources.is_null() { &[] } else { std::slice::from_raw_parts(sources, count) };
        let inputs: Vec<shared::MixInput> = raw
            .iter()
            .map(|s| {
                let index = s.index as usize;
                match s.kind {
                    1 => shared::MixInput::App { app: index, channel: s.channel as usize },
                    5 => shared::MixInput::AppChannel { app: index, channel: s.channel as usize },
                    2 => shared::MixInput::Device(index),
                    3 => shared::MixInput::DevicePair(index),
                    4 => shared::MixInput::Main,
                    6 => shared::MixInput::Upmix { from: shared::UpmixFrom::App(index), part: s.channel as usize },
                    7 => shared::MixInput::Upmix { from: shared::UpmixFrom::DevicePair(index), part: s.channel as usize },
                    8 => shared::MixInput::Upmix { from: shared::UpmixFrom::Main, part: s.channel as usize },
                    _ => shared::MixInput::None,
                }
            })
            .collect();
        engine.params.set_sources(&inputs);
    })
}

/// Per mix source (as in `mc_engine_set_sources`): linear gain before its chain. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_source_gains(engine: *mut McEngine, gains: *const f32, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let gains: &[f32] = if gains.is_null() { &[] } else { std::slice::from_raw_parts(gains, count) };
        engine.params.set_source_gains(gains);
    })
}

/// The Mac's mix (the captured stereo sum): its linear gain before the routing. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_main_gain(engine: *mut McEngine, gain: f32) {
    guarded((), || {
        if let Some(engine) = engine.as_ref() {
            engine.params.set_main_gain(gain);
        }
    })
}

/// A captured application's peaks (as captured) since the last call, into `left` and `right`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_take_app_meters(engine: *mut McEngine, app: usize, left: *mut f32, right: *mut f32) {
    guarded((), || {
        let (l, r) = engine.as_ref().map_or((0.0, 0.0), |e| e.params.take_app_meters(app));
        if !left.is_null() {
            *left = l;
        }
        if !right.is_null() {
            *right = r;
        }
    })
}

/// The channels of a captured application that played since the last call (bit n: channel n).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_take_app_channels(engine: *mut McEngine, app: usize) -> u32 {
    guarded(0, || engine.as_ref().map_or(0, |e| e.params.take_app_channels(app)))
}

/// Balance (linear gains of the left and right side) of an input mix, or with `mix` =
/// `usize::MAX` of the Mac's mix. Live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_balance(engine: *mut McEngine, mix: usize, left: f32, right: f32) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        if mix == usize::MAX {
            engine.params.set_main_balance(left, right);
        } else {
            engine.params.set_mix_balance(mix, left, right);
        }
    })
}

/// The sides of the mixes a mix's sides play into (mix m's left: bit 2m, its right: bit 2m + 1;
/// the low and high 64 bits each), after its fader, before their chains. Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mix_into(engine: *mut McEngine, mix: usize, left_low: u64, left_high: u64, right_low: u64, right_high: u64) {
    guarded((), || {
        if let Some(engine) = engine.as_ref() {
            engine.params.set_mix_into(mix, wide(left_low, left_high), wide(right_low, right_high));
        }
    })
}

/// The order the mixes are worked out in (`count` mix indices; one playing into another comes
/// before it; the ones left out after them). Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`; `order` points to `count` bytes (or is null).
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mix_order(engine: *mut McEngine, order: *const u8, count: usize) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let order = if order.is_null() { &[][..] } else { std::slice::from_raw_parts(order, count) };
        engine.params.set_mix_order(order);
    })
}

/// A mix source's peaks after its chain since the last call (linear), into `left` and `right`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_take_source_meters(engine: *mut McEngine, source: usize, left: *mut f32, right: *mut f32) {
    guarded((), || {
        let (l, r) = engine.as_ref().map_or((0.0, 0.0), |e| e.params.take_source_meters(source));
        if !left.is_null() {
            *left = l;
        }
        if !right.is_null() {
            *right = r;
        }
    })
}

/// An input mix's peaks since the last call (linear), into `left` and `right`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_take_mix_meters(engine: *mut McEngine, mix: usize, left: *mut f32, right: *mut f32) {
    guarded((), || {
        let (l, r) = engine.as_ref().map_or((0.0, 0.0), |e| e.params.take_mix_meters(mix));
        if !left.is_null() {
            *left = l;
        }
        if !right.is_null() {
            *right = r;
        }
    })
}

fn write_loudness(values: (Option<f32>, Option<f32>), momentary: *mut f32, short_term: *mut f32) {
    // SAFETY: the caller's pointers (or null), as for the meters.
    unsafe {
        if !momentary.is_null() {
            *momentary = values.0.unwrap_or(f32::NAN);
        }
        if !short_term.is_null() {
            *short_term = values.1.unwrap_or(f32::NAN);
        }
    }
}

/// Every output channel's RMS level after its volume (linear, over about 300 ms), into `rms`
/// (`count` of them at most). Returns how many it wrote.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_channel_rms(engine: *mut McEngine, rms: *mut f32, count: usize) -> usize {
    guarded(0, || {
        let (Some(e), false) = (engine.as_ref(), rms.is_null()) else { return 0 };
        let levels = e.params.rms();
        let n = levels.len().min(count);
        std::ptr::copy_nonoverlapping(levels.as_ptr(), rms, n);
        n
    })
}

/// An input mix's RMS level (linear, over about 300 ms), into `left` and `right`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_mix_rms(engine: *mut McEngine, mix: usize, left: *mut f32, right: *mut f32) {
    guarded((), || {
        let (l, r) = engine.as_ref().map_or((0.0, 0.0), |e| e.params.mix_rms(mix));
        if !left.is_null() {
            *left = l;
        }
        if !right.is_null() {
            *right = r;
        }
    })
}

/// Where upmixes split off their LFE (Hz, 40…250). Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_upmix_crossover(engine: *mut McEngine, hz: f64) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_upmix_crossover(hz);
        }
    })
}

/// Upmixes: the center's and the LFE's level (dB), L and R full range (not high-passed). Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_upmix_levels(engine: *mut McEngine, center_db: f64, lfe_db: f64, full_range: bool) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_upmix_levels(center_db, lfe_db, full_range);
        }
    })
}

/// Whether the mix sources' RMS and loudness are measured. Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_source_detail(engine: *mut McEngine, on: bool) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_source_detail(on);
        }
    })
}

/// A mix source's RMS level after its chain (linear).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_source_rms(engine: *mut McEngine, source: usize, left: *mut f32, right: *mut f32) {
    guarded((), || {
        let (l, r) = engine.as_ref().map_or((0.0, 0.0), |e| e.params.source_rms(source));
        if !left.is_null() {
            *left = l;
        }
        if !right.is_null() {
            *right = r;
        }
    })
}

/// A mix source's loudness after its chain, in LUFS (NaN: none).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_source_loudness(engine: *mut McEngine, source: usize, momentary: *mut f32, short_term: *mut f32) {
    guarded((), || {
        let values = engine.as_ref().map_or((None, None), |e| e.params.source_loudness(source));
        write_loudness(values, momentary, short_term);
    })
}

/// Safety mute: an output pair whose level goes above `limit` (linear; 0: off) goes silent at
/// once and stays so until `mc_engine_reset_safety`. Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_safety_limit(engine: *mut McEngine, limit: f32) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_safety_limit(limit);
        }
    })
}

/// The output pairs the safety mute silenced (a bit per pair).
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_safety_tripped(engine: *mut McEngine) -> u64 {
    guarded(0, || engine.as_ref().map_or(0, |e| e.params.safety_tripped()))
}

/// Lets these output pairs (a bit each) play again after the safety mute.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_reset_safety(engine: *mut McEngine, pairs: u64) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.reset_safety(pairs);
        }
    })
}

/// Output pairs played in mono, (L + R) / 2 on both after their chains (a bit per pair). Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mono_pairs(engine: *mut McEngine, pairs: u64) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_mono_pairs(pairs);
        }
    })
}

/// Output pairs that are mono outputs: their left side only, after their chains (a bit per pair).
/// Live.
///
/// # Safety
/// `engine` as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_mono_outputs(engine: *mut McEngine, pairs: u64) {
    guarded((), || {
        if let Some(e) = engine.as_ref() {
            e.params.set_mono_outputs(pairs);
        }
    })
}

/// An output pair's loudness after its volume, in LUFS: momentary (400 ms) and short-term
/// (3 s); NaN while silent.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_pair_loudness(engine: *mut McEngine, pair: usize, momentary: *mut f32, short_term: *mut f32) {
    guarded((), || {
        let values = engine.as_ref().map_or((None, None), |e| e.params.pair_loudness(pair));
        write_loudness(values, momentary, short_term);
    })
}

/// An input mix's loudness after its gain, in LUFS (as `mc_engine_pair_loudness`).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_mix_loudness(engine: *mut McEngine, mix: usize, momentary: *mut f32, short_term: *mut f32) {
    guarded((), || {
        let values = engine.as_ref().map_or((None, None), |e| e.params.mix_loudness(mix));
        write_loudness(values, momentary, short_term);
    })
}

/// Every output channel's peak (after its volume) since the last call (linear), into `peaks`
/// (`count` of them at most). Returns how many it wrote.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_take_channel_meters(engine: *mut McEngine, peaks: *mut f32, count: usize) -> usize {
    guarded(0, || {
        let Some(engine) = engine.as_ref() else { return 0 };
        if peaks.is_null() {
            return 0;
        }
        let meters = engine.params.take_meters();
        let n = meters.len().min(count);
        std::ptr::copy_nonoverlapping(meters.as_ptr(), peaks, n);
        n
    })
}

/// Hands new chains to the audio thread (main thread); takes `chains` over (also on failure).
/// The chains they replace are freed here, later (releasing the app's effects in them).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_set_chains(engine: *mut McEngine, chains: *mut crate::McChains) {
    guarded((), || {
        if chains.is_null() {
            return;
        }
        let chains = Box::from_raw(chains);
        let Some(engine) = engine.as_ref() else { return };
        if let Ok(mut handle) = engine.handle.lock() {
            let _ = handle.set_chains(shared::Chains(chains.0));
        }
    })
}

/// Processes one I/O cycle (audio thread): the stereo mix `left`/`right`, the device's inputs
/// and the applications captured on their own (`apps`: MC_MAX_APP_CHANNELS entries each, the
/// ones it doesn't have with null data) in, every output channel out (channels beyond the engine's are
/// silenced).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn mc_engine_process(
    engine: *mut McEngine,
    left: McInput,
    right: McInput,
    device: *const McInput,
    device_count: usize,
    apps: *const McInput,
    app_count: usize,
    outputs: *const McOutput,
    output_count: usize,
    frames: usize,
) {
    guarded((), || {
        let Some(engine) = engine.as_ref() else { return };
        let audio = &mut *engine.audio.get();
        let device: &[McInput] = if device.is_null() { &[] } else { std::slice::from_raw_parts(device, device_count.min(MAX_INPUTS)) };
        let apps: &[McInput] = if apps.is_null() { &[] } else { std::slice::from_raw_parts(apps, MAX_APP_CHANNELS * app_count.min(MAX_APPS)) };
        let outputs: &[McOutput] = if outputs.is_null() { &[] } else { std::slice::from_raw_parts(outputs, output_count) };
        let mut offset = 0;
        while offset < frames {
            let n = (frames - offset).min(MAX_FRAMES);
            let blocks = &mut audio.blocks;
            blocks.lengths[0] = gather(&left, offset, n, &mut blocks.left);
            blocks.lengths[1] = gather(&right, offset, n, &mut blocks.right);
            blocks.device_count = device.len();
            for (i, input) in device.iter().enumerate() {
                blocks.lengths[i + 2] = gather(input, offset, n, &mut blocks.device[i]);
            }
            blocks.app_count = apps.len() / MAX_APP_CHANNELS;
            for (i, channels) in apps.chunks_exact(MAX_APP_CHANNELS).enumerate() {
                for (c, input) in channels.iter().enumerate() {
                    blocks.app_lengths[i][c] = gather(input, offset, n, &mut blocks.apps[i][c]);
                }
            }
            let mut written = [false; 256];
            audio.core.process(&audio.blocks, n, |channel, block_offset, samples| {
                let Some(out) = outputs.get(channel) else { return };
                if out.data.is_null() {
                    return;
                }
                let stride = out.stride.max(1);
                let start = offset + block_offset;
                for (i, s) in samples.iter().enumerate() {
                    if start + i < out.frames {
                        *out.data.add((start + i) * stride) = *s;
                    }
                }
                if let Some(w) = written.get_mut(channel) {
                    *w = true;
                }
            });
            // Channels the engine doesn't have: silence.
            for (channel, out) in outputs.iter().enumerate() {
                if out.data.is_null() || written.get(channel).copied().unwrap_or(false) {
                    continue;
                }
                let stride = out.stride.max(1);
                for i in offset..(offset + n).min(out.frames) {
                    *out.data.add(i * stride) = 0.0;
                }
            }
            offset += n;
        }
    })
}

/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_engine_free(engine: *mut McEngine) {
    guarded((), || {
        if !engine.is_null() {
            drop(Box::from_raw(engine));
        }
    })
}

// The numbers masterchain.h gives the chains (MC_MIX_CHAIN_BASE, MC_CHAINS).
const _: () = assert!(masterchain_engine::MIX_CHAIN_BASE == 128 && masterchain_engine::CHAINS == 321 && masterchain_engine::POST_CHAIN_BASE == 193 && masterchain_engine::MIX_POST_CHAIN_BASE == 257);

#[cfg(test)]
mod tests {
    use super::*;

    unsafe extern "C" fn double_left(context: *mut c_void, pair: usize, left: *mut f32, _right: *mut f32, frames: usize) {
        *(context as *mut usize) += 1;
        if pair == 0 {
            for i in 0..frames {
                *left.add(i) *= 2.0;
            }
        }
    }

    #[test]
    fn interleaved_buffers_routes_and_chain() {
        unsafe {
            let mut calls = 0usize;
            let engine = mc_engine_new(4, Some(double_left), &mut calls as *mut usize as *mut c_void);
            // Tap: interleaved stereo L = 1,2,3 R = -1,-2,-3; one device input (mono) 0.5.
            let tap = [1.0f32, -1.0, 2.0, -2.0, 3.0, -3.0];
            let mic = [0.5f32; 3];
            let left = McInput { data: tap.as_ptr(), stride: 2, frames: 3 };
            let right = McInput { data: tap.as_ptr().add(1), stride: 2, frames: 3 };
            let device = [McInput { data: mic.as_ptr(), stride: 1, frames: 3 }];
            mc_engine_set_routes(engine, [1u8, 2, 64, 0].as_ptr(), 4);
            mc_engine_set_gains(engine, [1.0f32, 1.0, 0.5, 0.5].as_ptr(), 4);
            // Output: one interleaved buffer with 5 channels (the 5th isn't the engine's).
            let mut out = [9.0f32; 15];
            let outputs: Vec<McOutput> = (0..5).map(|c| McOutput { data: out.as_mut_ptr().add(c), stride: 5, frames: 3 }).collect();
            mc_engine_process(engine, left, right, device.as_ptr(), 1, std::ptr::null(), 0, outputs.as_ptr(), 5, 3);
            let channel = |c: usize| (0..3).map(|f| out[f * 5 + c]).collect::<Vec<_>>();
            assert_eq!(channel(0), [2.0, 4.0, 6.0]); // L through the chain
            assert_eq!(channel(1), [-1.0, -2.0, -3.0]);
            assert_eq!(channel(2), [0.25, 0.25, 0.25]); // the device input at 0.5
            assert_eq!(channel(3), [0.0, 0.0, 0.0]);
            assert_eq!(channel(4), [0.0, 0.0, 0.0]);
            assert_eq!(calls, 2); // the hook on every pair
            mc_engine_free(engine);
        }
    }

    #[test]
    fn captured_applications_through_an_input_mix() {
        unsafe {
            let engine = mc_engine_new(2, None, std::ptr::null_mut());
            let silence = [0.0f32; 4];
            let none = McInput { data: silence.as_ptr(), stride: 1, frames: 4 };
            // Two apps, interleaved stereo each (the rest of their channels: none).
            let first = [0.1f32, 0.2, 0.1, 0.2, 0.1, 0.2, 0.1, 0.2];
            let second = [0.3f32; 8];
            let mut apps = [McInput { data: std::ptr::null(), stride: 1, frames: 0 }; 2 * MAX_APP_CHANNELS];
            apps[0] = McInput { data: first.as_ptr(), stride: 2, frames: 4 };
            apps[1] = McInput { data: first.as_ptr().add(1), stride: 2, frames: 4 };
            apps[MAX_APP_CHANNELS] = McInput { data: second.as_ptr(), stride: 2, frames: 4 };
            apps[MAX_APP_CHANNELS + 1] = McInput { data: second.as_ptr().add(1), stride: 2, frames: 4 };
            mc_engine_set_sources(engine, [McSourceInput { kind: 1, index: 0, channel: 0 }, McSourceInput { kind: 1, index: 1, channel: 0 }].as_ptr(), 2);
            let sources = [
                McMixSource { source: 1, gain_left: 1.0, gain_right: 0.0 },
                McMixSource { source: 0, gain_left: 1.0, gain_right: 1.0 },
            ];
            mc_engine_set_mix(engine, 3, true, 1.0, sources.as_ptr(), 2);
            mc_engine_set_routes(engine, [134u8, 135].as_ptr(), 2); // mix 4 L, R
            let (mut l, mut r) = ([0.0f32; 4], [0.0f32; 4]);
            let outputs = [McOutput { data: l.as_mut_ptr(), stride: 1, frames: 4 }, McOutput { data: r.as_mut_ptr(), stride: 1, frames: 4 }];
            mc_engine_process(engine, none, none, std::ptr::null(), 0, apps.as_ptr(), 2, outputs.as_ptr(), 2, 4);
            assert!((l[0] - 0.4).abs() < 1e-6 && (r[0] - 0.2).abs() < 1e-6, "{l:?} {r:?}");
            let (mut ml, mut mr) = (0.0f32, 0.0f32);
            mc_engine_take_mix_meters(engine, 3, &mut ml, &mut mr);
            assert!((ml - 0.4).abs() < 1e-6 && (mr - 0.2).abs() < 1e-6);
            mc_engine_free(engine);
        }
    }
}
