//! The effect chains for the engine: per effect its gain staging and meters (a [`Stage`] the
//! app keeps and reads), and what it is – an EQ or JSFX effect from this library, or the app's
//! own processing (Audio Units) called back.

use crate::eq::{EqPlugin, McEq};
use crate::guarded;
#[cfg(feature = "clap")]
use crate::clap::{ClapPlugin, McClap};
#[cfg(feature = "jsfx")]
use crate::jsfx::{JsfxPlugin, McJsfx};
use masterchain_core::eq::db_to_gain;
use masterchain_engine::{Effect, Plugin, Processor, Stage};
use std::ffi::c_void;
use std::sync::Arc;
use uuid::Uuid;

/// An effect's gain staging and meters, shared with the chains that run it.
pub struct McStage(pub(crate) Arc<Stage>);

/// A new stage with these gains (dB). Free with `mc_stage_free`.
#[no_mangle]
pub extern "C" fn mc_stage_new(input_db: f64, output_db: f64) -> *mut McStage {
    guarded(std::ptr::null_mut(), || Box::into_raw(Box::new(McStage(Arc::new(Stage::new(db_to_gain(input_db), db_to_gain(output_db)))))))
}

/// The gains before and after the effect, in dB (any thread, live).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_set_gains(stage: *mut McStage, input_db: f64, output_db: f64) {
    guarded((), || {
        if let Some(s) = stage.as_ref() {
            s.0.set_gains(db_to_gain(input_db), db_to_gain(output_db));
        }
    })
}

/// Dry/wet of an effect, 0 (dry) … 1 (wet); live.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_set_mix(stage: *mut McStage, wet: f64) {
    guarded((), || {
        if let Some(s) = stage.as_ref() {
            s.0.set_mix(wet as f32);
        }
    })
}

/// An effect's latency in frames: its dry signal (dry/wet) is delayed as much. Set before the
/// chain is handed over (the delay line is made then).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_set_latency(stage: *mut McStage, frames: u32) {
    guarded((), || {
        if let Some(s) = stage.as_ref() {
            s.0.set_latency(frames);
        }
    })
}

/// Peak after the input gain (linear, falling 20 dB/s).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_input_peak(stage: *mut McStage) -> f32 {
    guarded(0.0, || stage.as_ref().map_or(0.0, |s| s.0.input_peak()))
}

/// Peak after the output gain.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_output_peak(stage: *mut McStage) -> f32 {
    guarded(0.0, || stage.as_ref().map_or(0.0, |s| s.0.output_peak()))
}

/// The output gain (dB) that makes the effect as loud as its input, into `db`; false while it
/// got no signal.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_matching_output_gain_db(stage: *mut McStage, db: *mut f64) -> bool {
    guarded(false, || match stage.as_ref().and_then(|s| s.0.matching_output_gain_db()) {
        Some(value) if !db.is_null() => {
            *db = value;
            true
        }
        _ => false,
    })
}

/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_stage_free(stage: *mut McStage) {
    guarded((), || {
        if !stage.is_null() {
            drop(Box::from_raw(stage));
        }
    })
}

/// Processes a stereo block in place (audio thread).
pub type McProcess = Option<unsafe extern "C" fn(context: *mut c_void, left: *mut f32, right: *mut f32, frames: usize)>;
/// Called once the chains no longer use `context` (main thread).
pub type McRelease = Option<unsafe extern "C" fn(context: *mut c_void)>;

/// The app's own processing in a chain.
struct External {
    process: McProcess,
    release: McRelease,
    context: *mut c_void,
}

// The app guarantees `process` may run on the audio thread and `release` on the main thread.
unsafe impl Send for External {}

impl Plugin for External {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        if let Some(process) = self.process {
            let frames = left.len().min(right.len());
            // SAFETY: as the app promised when adding it.
            unsafe { process(self.context, left.as_mut_ptr(), right.as_mut_ptr(), frames) };
        }
    }
}

impl Drop for External {
    fn drop(&mut self) {
        if let Some(release) = self.release {
            // SAFETY: chains are dropped on the main thread (when replaced, or with the engine).
            unsafe { release(self.context) };
        }
    }
}

/// Chains being put together (main thread), handed over with `mc_engine_set_chains`.
pub struct McChains(pub(crate) Vec<Vec<Effect>>);

/// Empty chains for `pairs` pairs.
#[no_mangle]
pub extern "C" fn mc_chains_new(pairs: usize) -> *mut McChains {
    guarded(std::ptr::null_mut(), || Box::into_raw(Box::new(McChains((0..pairs).map(|_| Vec::new()).collect()))))
}

unsafe fn add(chains: *mut McChains, pair: usize, processor: Processor, stage: *mut McStage) {
    let Some(chains) = chains.as_mut() else { return };
    let stage = stage.as_ref().map_or_else(|| Arc::new(Stage::default()), |s| s.0.clone());
    if let Some(chain) = chains.0.get_mut(pair) {
        chain.push(Effect::with_stage(Uuid::new_v4(), processor, stage));
    }
}

/// Adds an EQ to a pair's chain (shared with the app's handle).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_chains_add_eq(chains: *mut McChains, pair: usize, eq: *mut McEq, stage: *mut McStage) {
    guarded((), || {
        if let Some(eq) = eq.as_ref() {
            add(chains, pair, Processor::Plugin(Box::new(EqPlugin(eq.0.clone()))), stage);
        }
    })
}

/// Adds a JSFX effect to a pair's chain (shared with the app's handle).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(feature = "jsfx")]
#[no_mangle]
pub unsafe extern "C" fn mc_chains_add_jsfx(chains: *mut McChains, pair: usize, jsfx: *mut McJsfx, stage: *mut McStage) {
    guarded((), || {
        if let Some(jsfx) = jsfx.as_ref() {
            add(chains, pair, Processor::Plugin(Box::new(JsfxPlugin(jsfx.0.clone()))), stage);
        }
    })
}

/// Adds a CLAP effect to a pair's chain (shared with the app's handle).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(feature = "clap")]
#[no_mangle]
pub unsafe extern "C" fn mc_chains_add_clap(chains: *mut McChains, pair: usize, clap: *mut McClap, stage: *mut McStage) {
    guarded((), || {
        if let Some(clap) = clap.as_ref() {
            add(chains, pair, Processor::Plugin(Box::new(ClapPlugin(clap.plugin.clone()))), stage);
        }
    })
}

/// Adds the app's own processing to a pair's chain: `process(context, …)` on the audio thread;
/// `release(context)` on the main thread once no chain uses it any more (or right away if it
/// can't be added).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_chains_add_external(chains: *mut McChains, pair: usize, process: McProcess, release: McRelease, context: *mut c_void, stage: *mut McStage) {
    guarded((), || {
        // Made first, so `release` runs even if the chains or the pair don't exist.
        let external = External { process, release, context };
        add(chains, pair, Processor::Plugin(Box::new(external)), stage);
    })
}

/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_chains_free(chains: *mut McChains) {
    guarded((), || {
        if !chains.is_null() {
            drop(Box::from_raw(chains));
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    static RELEASED: AtomicUsize = AtomicUsize::new(0);

    unsafe extern "C" fn halve(_context: *mut c_void, left: *mut f32, right: *mut f32, frames: usize) {
        for i in 0..frames {
            *left.add(i) *= 0.5;
            *right.add(i) *= 0.5;
        }
    }

    unsafe extern "C" fn released(_context: *mut c_void) {
        RELEASED.fetch_add(1, Ordering::SeqCst);
    }

    unsafe fn run(engine: *mut McEngine, frames: usize) -> (Vec<f32>, Vec<f32>) {
        let tap = vec![1.0f32; frames];
        let (mut l, mut r) = (vec![0.0f32; frames], vec![0.0f32; frames]);
        let input = McInput { data: tap.as_ptr(), stride: 1, frames };
        let outputs = [McOutput { data: l.as_mut_ptr(), stride: 1, frames }, McOutput { data: r.as_mut_ptr(), stride: 1, frames }];
        mc_engine_process(engine, input, input, std::ptr::null(), 0, std::ptr::null(), 0, outputs.as_ptr(), 2, frames);
        (l, r)
    }

    #[test]
    fn chains_with_stages_eq_and_app_effects() {
        unsafe {
            let engine = mc_engine_new(2, None, std::ptr::null_mut());
            mc_engine_set_routes(engine, [1u8, 2].as_ptr(), 2);
            mc_engine_set_sample_rate(engine, 48_000.0);
            let stage = mc_stage_new(6.0, 0.0);
            let eq = mc_eq_new(std::ptr::null(), std::ptr::null(), 0.0, 48_000.0);
            let chains = mc_chains_new(1);
            mc_chains_add_eq(chains, 0, eq, std::ptr::null_mut());
            mc_chains_add_external(chains, 0, Some(halve), Some(released), std::ptr::null_mut(), stage);
            mc_chains_add_external(chains, 5, Some(halve), Some(released), std::ptr::null_mut(), stage); // no such pair
            assert_eq!(RELEASED.load(Ordering::SeqCst), 1);
            mc_engine_set_chains(engine, chains);
            mc_eq_free(eq); // the chain keeps it
            let (l, _) = run(engine, 480);
            // +6 dB in, halved: ≈ 1.
            assert!((l[0] - 0.998).abs() < 0.01, "{}", l[0]);
            assert!((mc_stage_input_peak(stage) - 1.995).abs() < 0.01);
            let mut db = 0.0;
            assert!(mc_stage_matching_output_gain_db(stage, &mut db));
            assert!((db - 6.02).abs() < 0.01, "{db}");
            mc_stage_set_gains(stage, 0.0, 0.0);
            let (l, _) = run(engine, 480);
            assert!((l[0] - 0.5).abs() < 1e-3);
            // New chains: the old ones are freed on the next handover (here: with the engine).
            mc_engine_set_chains(engine, mc_chains_new(1));
            run(engine, 16);
            mc_engine_set_chains(engine, mc_chains_new(1));
            assert_eq!(RELEASED.load(Ordering::SeqCst), 2);
            assert_eq!(mc_engine_auto_gain_db(engine, 0), 0.0);
            mc_stage_free(stage);
            mc_engine_free(engine);
        }
    }
}
