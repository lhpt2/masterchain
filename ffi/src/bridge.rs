//! The clock bridge (`masterchain_engine::clockbridge`): engine clock → an interface's own clock.

use std::sync::atomic::Ordering;
use std::sync::Arc;

use masterchain_engine::clockbridge::{bridge, BridgeIn, BridgeOut, BridgeStats, Quality};

use crate::guarded;

pub struct McBridgeIn(BridgeIn);
pub struct McBridgeOut(BridgeOut);
pub struct McBridgeStats(Arc<BridgeStats>);

/// # Safety
/// `input`, `output`, `stats`: valid pointers to write the handles to.
#[no_mangle]
pub unsafe extern "C" fn mc_bridge_new(
    channels: usize,
    engine_rate: f64,
    device_rate: f64,
    target_frames: usize,
    poly: bool,
    input: *mut *mut McBridgeIn,
    output: *mut *mut McBridgeOut,
    stats: *mut *mut McBridgeStats,
) -> bool {
    guarded(false, || {
        if engine_rate <= 0.0 || device_rate <= 0.0 || channels == 0 {
            return false;
        }
        let quality = if poly { Quality::Poly } else { Quality::Sinc };
        let (writer, reader) = bridge(channels, engine_rate, device_rate, target_frames, quality);
        *stats = Box::into_raw(Box::new(McBridgeStats(writer.stats())));
        *input = Box::into_raw(Box::new(McBridgeIn(writer)));
        *output = Box::into_raw(Box::new(McBridgeOut(reader)));
        true
    })
}

/// Audio thread (the engine's). `samples`: `frames` interleaved frames.
///
/// # Safety
/// `bridge` from `mc_bridge_new`; `samples` valid for frames × channels floats.
#[no_mangle]
pub unsafe extern "C" fn mc_bridge_write(bridge: *mut McBridgeIn, samples: *const f32, frames: usize, channels: usize, now: f64) {
    guarded((), || {
        let Some(bridge) = bridge.as_mut() else { return };
        bridge.0.write(std::slice::from_raw_parts(samples, frames * channels), now);
    })
}

/// Audio thread (the interface's). Fills `samples` (`frames` interleaved frames).
///
/// # Safety
/// `bridge` from `mc_bridge_new`; `samples` valid for frames × channels floats.
#[no_mangle]
pub unsafe extern "C" fn mc_bridge_read(bridge: *mut McBridgeOut, samples: *mut f32, frames: usize, channels: usize, now: f64) {
    guarded((), || {
        let Some(bridge) = bridge.as_mut() else { return };
        bridge.0.read(std::slice::from_raw_parts_mut(samples, frames * channels), now);
    })
}

/// Any thread: fill (input frames), overruns, underruns, correction (ppm).
///
/// # Safety
/// `stats` from `mc_bridge_new`; the out pointers valid.
#[no_mangle]
pub unsafe extern "C" fn mc_bridge_stats(stats: *const McBridgeStats, fill: *mut u64, overruns: *mut u64, underruns: *mut u64, ppm: *mut i64) {
    guarded((), || {
        let Some(stats) = stats.as_ref() else { return };
        *fill = stats.0.fill.load(Ordering::Relaxed);
        *overruns = stats.0.overruns.load(Ordering::Relaxed);
        *underruns = stats.0.underruns.load(Ordering::Relaxed);
        *ppm = stats.0.correction_ppm.load(Ordering::Relaxed);
    })
}

/// Frees all three (null allowed), once neither audio thread uses them.
///
/// # Safety
/// Pointers from `mc_bridge_new`, each freed once.
#[no_mangle]
pub unsafe extern "C" fn mc_bridge_free(input: *mut McBridgeIn, output: *mut McBridgeOut, stats: *mut McBridgeStats) {
    guarded((), || {
        if !input.is_null() {
            drop(Box::from_raw(input));
        }
        if !output.is_null() {
            drop(Box::from_raw(output));
        }
        if !stats.is_null() {
            drop(Box::from_raw(stats));
        }
    })
}
