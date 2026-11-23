//! The 10-band EQ (`masterchain_core::eq`), with settings handed from the main thread to the
//! audio thread without blocking it: new settings wait in `pending`, and the audio thread takes
//! them only if the lock is free (otherwise it keeps the old ones for this block).

use crate::guarded;
use masterchain_core::eq::{EqProcessor, EqProfile, BAND_COUNT};
use std::cell::UnsafeCell;
use std::sync::Mutex;

pub struct McEq {
    /// Owned by the audio thread (only `mc_eq_process` touches it).
    processor: UnsafeCell<EqProcessor>,
    pending: Mutex<Option<EqProcessor>>,
}

// The processor is only used by one thread at a time (the audio thread); settings go through
// the mutex.
unsafe impl Sync for McEq {}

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
#[no_mangle]
/// # Safety
/// Pointers as described in `masterchain.h`.
pub unsafe extern "C" fn mc_eq_new(
    gains: *const f64,
    qs: *const f64,
    preamp_db: f64,
    sample_rate: f64,
) -> *mut McEq {
    guarded(std::ptr::null_mut(), || {
        let processor = EqProcessor::new(&profile(gains, qs, preamp_db), sample_rate);
        Box::into_raw(Box::new(McEq {
            processor: UnsafeCell::new(processor),
            pending: Mutex::new(None),
        }))
    })
}

/// New settings (main thread); the audio thread picks them up, keeping the filter memory.
#[no_mangle]
/// # Safety
/// Pointers as described in `masterchain.h`.
pub unsafe extern "C" fn mc_eq_update(
    eq: *mut McEq,
    gains: *const f64,
    qs: *const f64,
    preamp_db: f64,
    sample_rate: f64,
) {
    guarded((), || {
        let Some(eq) = (unsafe { eq.as_ref() }) else {
            return;
        };
        let next = EqProcessor::new(&profile(gains, qs, preamp_db), sample_rate);
        if let Ok(mut pending) = eq.pending.lock() {
            *pending = Some(next);
        }
    })
}

/// Filters `frames` samples of each channel in place (audio thread).
#[no_mangle]
/// # Safety
/// Pointers as described in `masterchain.h`.
pub unsafe extern "C" fn mc_eq_process(
    eq: *mut McEq,
    left: *mut f32,
    right: *mut f32,
    frames: usize,
) {
    guarded((), || {
        let Some(eq) = (unsafe { eq.as_ref() }) else {
            return;
        };
        if left.is_null() || right.is_null() {
            return;
        }
        let processor = unsafe { &mut *eq.processor.get() };
        if let Ok(mut pending) = eq.pending.try_lock() {
            if let Some(mut next) = pending.take() {
                next.continue_from(processor);
                // EqProcessor owns no heap memory: replacing (dropping) it here frees nothing.
                *processor = next;
            }
        }
        let (l, r) = unsafe {
            (
                std::slice::from_raw_parts_mut(left, frames),
                std::slice::from_raw_parts_mut(right, frames),
            )
        };
        processor.process(l, r);
    })
}

#[no_mangle]
/// # Safety
/// Pointers as described in `masterchain.h`.
pub unsafe extern "C" fn mc_eq_free(eq: *mut McEq) {
    guarded((), || {
        if !eq.is_null() {
            drop(unsafe { Box::from_raw(eq) });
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
            mc_eq_process(
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                10,
            );
            mc_eq_update(
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
                0.0,
                48_000.0,
            );
            mc_eq_free(std::ptr::null_mut());
        }
    }
}
