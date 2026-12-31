//! The Rust foundation as a C library for the macOS app (header: `include/masterchain.h`).
//!
//! Rules for every exported function:
//! - Pointers may be null where the header says so; everything else is checked by the caller.
//! - Nothing panics across the boundary: each function catches a panic and returns a neutral
//!   value (a panic unwinding into Swift would be undefined behavior).
//! - Functions marked "audio thread" don't allocate, block or call into the system.

#[cfg(feature = "own-streams")]
mod bridge;
mod chains;
#[cfg(feature = "clap")]
mod clap;
mod control;
mod engine;
mod eq;
#[cfg(feature = "jsfx")]
mod jsfx;
mod mixer;
mod plugin_formats;
mod readable;
mod reaper;
mod rpl;

#[cfg(feature = "own-streams")]
pub use bridge::*;
pub use chains::*;
#[cfg(feature = "clap")]
pub use clap::*;
pub use control::*;
pub use engine::*;
pub use eq::*;
#[cfg(feature = "jsfx")]
pub use jsfx::*;
pub use mixer::*;
pub use plugin_formats::*;
pub use readable::*;
pub use reaper::*;
pub use rpl::*;

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

/// A string handed to the app (to be freed with `mc_string_free`); NUL bytes left out.
pub(crate) fn returned(text: String) -> *mut c_char {
    std::ffi::CString::new(text.replace('\0', "")).map_or(std::ptr::null_mut(), |c| c.into_raw())
}

/// A string from the app (null: none).
///
/// # Safety
/// `text`: a NUL-terminated string or null.
pub(crate) unsafe fn text_of(text: *const c_char) -> Option<String> {
    (!text.is_null()).then(|| std::ffi::CStr::from_ptr(text).to_string_lossy().into_owned())
}

/// Writes `text` to the app's buffer (`size` bytes), cut to fit and NUL-terminated; nothing if
/// the buffer is null or empty. Returns whether it was written.
///
/// # Safety
/// `buffer`: null or `size` writable bytes.
#[cfg(any(feature = "jsfx", feature = "clap"))]
pub(crate) unsafe fn write_text(buffer: *mut c_char, size: usize, text: &str) -> bool {
    if buffer.is_null() || size == 0 {
        return false;
    }
    let bytes = text.as_bytes();
    let n = bytes.len().min(size - 1);
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), buffer as *mut u8, n);
    *buffer.add(n) = 0;
    true
}

/// Runs `f`, turning a panic into `fallback`.
pub(crate) fn guarded<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

/// A volume slider's level (0…1) as a linear gain (`masterchain_core::volume`: squared).
#[no_mangle]
pub extern "C" fn mc_volume_gain(level: f64) -> f32 {
    guarded(0.0, || masterchain_core::volume::gain_for_level(level))
}

/// The library's version (static string).
#[no_mangle]
pub extern "C" fn mc_version() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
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

#[cfg(all(test, any(feature = "jsfx", feature = "clap")))]
mod write_text_tests {
    use super::write_text;
    use std::ffi::{c_char, CStr};

    #[test]
    fn cut_to_fit_and_terminated() {
        let mut buffer = [0x55 as c_char; 6];
        assert!(unsafe { write_text(buffer.as_mut_ptr(), buffer.len(), "MasterChain") });
        assert_eq!(unsafe { CStr::from_ptr(buffer.as_ptr()) }.to_str(), Ok("Maste"));
        let mut buffer = [0x55 as c_char; 8];
        assert!(unsafe { write_text(buffer.as_mut_ptr(), buffer.len(), "EQ") });
        assert_eq!(unsafe { CStr::from_ptr(buffer.as_ptr()) }.to_str(), Ok("EQ"));
        assert!(!unsafe { write_text(std::ptr::null_mut(), 8, "x") });
        assert!(!unsafe { write_text(buffer.as_mut_ptr(), 0, "x") });
    }
}
