//! JSFX effects (crate masterchain-ysfx, the same as on Linux): loading, sliders and audio in
//! Rust. The app draws the plugin's window itself, with ysfx's C API on the instance this
//! returns (`mc_jsfx_handle`) – ysfx is in this library once, for both.

use crate::guarded;
use masterchain_ysfx::Jsfx;
use std::ffi::{c_char, c_void, CStr};
use std::sync::Arc;

/// The app's handle; chains handed to the engine (`mc_chains_add_jsfx`) share the effect.
pub struct McJsfx(pub(crate) Arc<Jsfx>);

/// The engine's view of a JSFX effect.
pub(crate) struct JsfxPlugin(pub(crate) Arc<Jsfx>);

impl masterchain_engine::Plugin for JsfxPlugin {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        self.0.process(left, right);
    }
}

/// Finds the JSFX plugins in `folders` (separated by newlines; recursive, at most `max_files`
/// files looked at) – see `masterchain_core::jsfx`. Returns them as text (one line each, fields
/// separated by tabs: path, name, folder, tags, visible sliders, graphics, MIDI only,
/// instrument), to be freed with `mc_string_free`; null on failure.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_scan(folders: *const c_char, max_files: usize) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        if folders.is_null() {
            return std::ptr::null_mut();
        }
        let folders: Vec<std::path::PathBuf> = CStr::from_ptr(folders)
            .to_string_lossy()
            .lines()
            .filter(|l| !l.is_empty())
            .map(std::path::PathBuf::from)
            .collect();
        let text = masterchain_core::jsfx::encode(&masterchain_core::jsfx::scan(&folders, max_files));
        std::ffi::CString::new(text).map_or(std::ptr::null_mut(), |c| c.into_raw())
    })
}

/// Frees a string this library returned.
///
/// # Safety
/// `text` must come from this library (or be null), and not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn mc_string_free(text: *mut c_char) {
    guarded((), || {
        if !text.is_null() {
            drop(std::ffi::CString::from_raw(text));
        }
    })
}

/// Loads and compiles the JSFX at `path`. On failure returns null and writes the plugin's error
/// messages to `error` (`error_size` bytes, NUL-terminated; may be null). Free with
/// `mc_jsfx_free`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_load(path: *const c_char, sample_rate: f64, block_size: usize, error: *mut c_char, error_size: usize) -> *mut McJsfx {
    guarded(std::ptr::null_mut(), || {
        let write_error = |message: &str| {
            if !error.is_null() && error_size > 0 {
                let bytes = message.as_bytes();
                let n = bytes.len().min(error_size - 1);
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), error as *mut u8, n);
                *error.add(n) = 0;
            }
        };
        if path.is_null() {
            write_error("no path");
            return std::ptr::null_mut();
        }
        let path = CStr::from_ptr(path).to_string_lossy();
        match Jsfx::load(&path, sample_rate, block_size.max(1), &[]) {
            Ok(fx) => Box::into_raw(Box::new(McJsfx(Arc::new(fx)))),
            Err(message) => {
                write_error(&message);
                std::ptr::null_mut()
            }
        }
    })
}

/// The ysfx instance (`ysfx_t *`) for ysfx's C API: plugin info, presets, state, graphics.
/// Main thread, as before; the audio thread only runs `mc_jsfx_process`.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_handle(jsfx: *mut McJsfx) -> *mut c_void {
    guarded(std::ptr::null_mut(), || jsfx.as_ref().map_or(std::ptr::null_mut(), |j| j.0.raw()))
}

/// Sets a slider (any thread); it takes effect at the next processed block.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_set_slider(jsfx: *mut McJsfx, index: u32, value: f64) {
    guarded((), || {
        if let Some(j) = jsfx.as_ref() {
            j.0.set_slider(index, value);
        }
    })
}

/// Whether a value set with `mc_jsfx_set_slider` still waits for the next block (any thread):
/// the effect's own value of that slider isn't the one set yet.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_slider_pending(jsfx: *mut McJsfx, index: u32) -> bool {
    guarded(false, || jsfx.as_ref().is_some_and(|j| j.0.is_pending(index)))
}

/// Processes `frames` samples of each channel in place (audio thread).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_process(jsfx: *mut McJsfx, left: *mut f32, right: *mut f32, frames: usize) {
    guarded((), || {
        let Some(j) = jsfx.as_ref() else { return };
        if left.is_null() || right.is_null() {
            return;
        }
        j.0.process(std::slice::from_raw_parts_mut(left, frames), std::slice::from_raw_parts_mut(right, frames));
    })
}

/// Releases the app's handle; chains that still use the effect keep it until they are replaced
/// (the ysfx instance stays valid until then).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_jsfx_free(jsfx: *mut McJsfx) {
    guarded((), || {
        if !jsfx.is_null() {
            drop(Box::from_raw(jsfx));
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn loads_processes_and_reports_errors() {
        let dir = std::env::temp_dir().join(format!("mc-ffi-jsfx-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let good = dir.join("gain.jsfx");
        std::fs::write(&good, "desc:Half\nslider1:0.5<0,1,0.01>Gain\n@sample\nspl0 *= slider1;\nspl1 *= slider1;\n").unwrap();
        let bad = dir.join("bad.jsfx");
        std::fs::write(&bad, "desc:Bad\n@sample\nspl0 = (;\n").unwrap();
        unsafe {
            let mut error = [0 as c_char; 256];
            let path = CString::new(good.to_str().unwrap()).unwrap();
            let fx = mc_jsfx_load(path.as_ptr(), 48_000.0, 64, error.as_mut_ptr(), error.len());
            assert!(!fx.is_null());
            assert!(!mc_jsfx_handle(fx).is_null());
            let (mut l, mut r) = (vec![1.0f32; 100], vec![-1.0f32; 100]);
            mc_jsfx_process(fx, l.as_mut_ptr(), r.as_mut_ptr(), 100);
            assert!((l[99] - 0.5).abs() < 1e-6 && (r[99] + 0.5).abs() < 1e-6);
            mc_jsfx_set_slider(fx, 0, 0.25);
            mc_jsfx_process(fx, l.as_mut_ptr(), r.as_mut_ptr(), 100);
            assert!((l[0] - 0.125).abs() < 1e-6);
            mc_jsfx_free(fx);

            let path = CString::new(bad.to_str().unwrap()).unwrap();
            assert!(mc_jsfx_load(path.as_ptr(), 48_000.0, 64, error.as_mut_ptr(), error.len()).is_null());
            assert!(!CStr::from_ptr(error.as_ptr()).to_bytes().is_empty());
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}
