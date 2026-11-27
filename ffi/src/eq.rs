//! The 10-band EQ (`masterchain_core::eq`), with settings handed from the main thread to the
//! audio thread without blocking it: new settings wait in `pending`, and the audio thread takes
//! them only if the lock is free (otherwise it keeps the old ones for this block).
//!
//! The app holds one handle per EQ; chains handed to the engine (`mc_chains_add_eq`) share it,
//! so settings and filter memory carry over when the chains change.

use crate::guarded;
use masterchain_core::eq::{EqProcessor, EqProfile, BAND_COUNT};
use std::cell::UnsafeCell;
use std::sync::{Arc, Mutex};

pub(crate) struct EqShared {
    /// Owned by the audio thread (only `process` touches it).
    processor: UnsafeCell<EqProcessor>,
    pending: Mutex<Option<EqProcessor>>,
}

// The processor is only used by one thread at a time (the audio thread); settings go through
// the mutex.
unsafe impl Sync for EqShared {}
unsafe impl Send for EqShared {}

impl EqShared {
    /// Audio thread (one at a time).
    pub(crate) fn process(&self, left: &mut [f32], right: &mut [f32]) {
        // SAFETY: only the audio thread processes, one block at a time.
        let processor = unsafe { &mut *self.processor.get() };
        if let Ok(mut pending) = self.pending.try_lock() {
            if let Some(mut next) = pending.take() {
                next.continue_from(processor);
                // EqProcessor owns no heap memory: replacing (dropping) it here frees nothing.
                *processor = next;
            }
        }
        processor.process(left, right);
    }
}

/// The engine's view of an EQ.
pub(crate) struct EqPlugin(pub(crate) Arc<EqShared>);

impl masterchain_engine::Plugin for EqPlugin {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        self.0.process(left, right);
    }
}

pub struct McEq(pub(crate) Arc<EqShared>);

fn profile(gains: *const f64, qs: *const f64, preamp_db: f64) -> EqProfile {
    let read = |p: *const f64| -> Option<Vec<f64>> {
        (!p.is_null()).then(|| unsafe { std::slice::from_raw_parts(p, BAND_COUNT) }.to_vec())
    };
    let mut profile = EqProfile::flat(uuid::Uuid::nil());
    if let Some(gains) = read(gains) {
        profile.gains = gains;
    }
    if let Some(qs) = read(qs) {
        profile.qs = qs;
    }
    profile.preamp = preamp_db;
    profile
}

/// A new EQ. `gains`/`qs`: 10 values each (null: 0 dB / the default Q). Free with `mc_eq_free`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_eq_new(gains: *const f64, qs: *const f64, preamp_db: f64, sample_rate: f64) -> *mut McEq {
    guarded(std::ptr::null_mut(), || {
        let processor = EqProcessor::new(&profile(gains, qs, preamp_db), sample_rate);
        let shared = EqShared { processor: UnsafeCell::new(processor), pending: Mutex::new(None) };
        Box::into_raw(Box::new(McEq(Arc::new(shared))))
    })
}

/// New settings (main thread); the audio thread picks them up, keeping the filter memory.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_eq_update(eq: *mut McEq, gains: *const f64, qs: *const f64, preamp_db: f64, sample_rate: f64) {
    guarded((), || {
        let Some(eq) = eq.as_ref() else { return };
        let next = EqProcessor::new(&profile(gains, qs, preamp_db), sample_rate);
        if let Ok(mut pending) = eq.0.pending.lock() {
            *pending = Some(next);
        }
    })
}

/// Filters `frames` samples of each channel in place (audio thread) – for an EQ outside the
/// engine's chains.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_eq_process(eq: *mut McEq, left: *mut f32, right: *mut f32, frames: usize) {
    guarded((), || {
        let Some(eq) = eq.as_ref() else { return };
        if left.is_null() || right.is_null() {
            return;
        }
        eq.0.process(std::slice::from_raw_parts_mut(left, frames), std::slice::from_raw_parts_mut(right, frames));
    })
}

/// Releases the app's handle; chains that still use the EQ keep it until they are replaced.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_eq_free(eq: *mut McEq) {
    guarded((), || {
        if !eq.is_null() {
            drop(Box::from_raw(eq));
        }
    })
}

/// The EQ's response in dB, its preamp included, at `count` frequencies (into `out`): what the
/// app draws as its curve. `gains`/`qs`: `bands` values each (missing bands flat).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_eq_curve(
    gains: *const f64,
    qs: *const f64,
    bands: usize,
    preamp: f64,
    sample_rate: f64,
    frequencies: *const f64,
    out: *mut f64,
    count: usize,
) {
    guarded((), || {
        if frequencies.is_null() || out.is_null() || sample_rate <= 0.0 {
            return;
        }
        let values = |p: *const f64| if p.is_null() { Vec::new() } else { std::slice::from_raw_parts(p, bands.min(BAND_COUNT)).to_vec() };
        let mut profile = EqProfile::flat(uuid::Uuid::nil());
        profile.gains = values(gains);
        let qs = values(qs);
        if !qs.is_empty() {
            profile.qs = qs;
        }
        profile.preamp = preamp;
        let sections = profile.sections(sample_rate);
        let frequencies = std::slice::from_raw_parts(frequencies, count);
        let out = std::slice::from_raw_parts_mut(out, count);
        for (value, frequency) in out.iter_mut().zip(frequencies) {
            *value = sections.iter().map(|s| s.magnitude_db(*frequency, sample_rate)).sum::<f64>() + preamp;
        }
    })
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_like_the_core_and_takes_new_settings() {
        unsafe {
            let gains = [6.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, -6.0];
            let eq = mc_eq_new(gains.as_ptr(), std::ptr::null(), -3.0, 48_000.0);
            let input: Vec<f32> = (0..512).map(|i| (i as f32 * 0.05).sin()).collect();
            let (mut l, mut r) = (input.clone(), input.clone());
            mc_eq_process(eq, l.as_mut_ptr(), r.as_mut_ptr(), l.len());

            let mut profile = EqProfile::flat(uuid::Uuid::nil());
            profile.gains = gains.to_vec();
            profile.preamp = -3.0;
            let (mut el, mut er) = (input.clone(), input.clone());
            EqProcessor::new(&profile, 48_000.0).process(&mut el, &mut er);
            assert_eq!(l, el);
            assert_eq!(r, er);

            // Flat with 0 dB preamp after an update: passes the signal through.
            mc_eq_update(eq, std::ptr::null(), std::ptr::null(), 0.0, 48_000.0);
            let mut l2 = input.clone();
            let mut r2 = input.clone();
            mc_eq_process(eq, l2.as_mut_ptr(), r2.as_mut_ptr(), l2.len());
            assert_eq!(l2, input);
            mc_eq_free(eq);
        }
    }

    #[test]
    fn null_pointers_do_nothing() {
        unsafe {
            mc_eq_process(std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut(), 10);
            mc_eq_update(std::ptr::null_mut(), std::ptr::null(), std::ptr::null(), 0.0, 48_000.0);
            mc_eq_free(std::ptr::null_mut());
        }
    }
}

#[cfg(test)]
mod curve_tests {
    use super::*;

    #[test]
    fn the_curve_has_the_gains_at_the_band_centers_and_the_preamp() {
        let mut gains = [0.0; BAND_COUNT];
        gains[5] = 12.0; // 1 kHz
        gains[0] = 40.0; // clamped to 12
        let frequencies = [31.0, 1000.0, 20.0];
        let mut out = [0.0; 3];
        unsafe { mc_eq_curve(gains.as_ptr(), std::ptr::null(), BAND_COUNT, -3.0, 48_000.0, frequencies.as_ptr(), out.as_mut_ptr(), 3) };
        assert!((out[0] - 9.0).abs() < 0.2, "{out:?}");
        assert!((out[1] - 9.0).abs() < 0.2, "{out:?}");
        unsafe { mc_eq_curve(std::ptr::null(), std::ptr::null(), 0, 0.0, 48_000.0, frequencies.as_ptr(), out.as_mut_ptr(), 3) };
        assert!(out.iter().all(|v| v.abs() < 1e-9));
        assert!((crate::mc_volume_gain(0.5) - 0.25).abs() < 1e-6);
    }
}

