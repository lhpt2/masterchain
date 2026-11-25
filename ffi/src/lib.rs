//! The Rust foundation as a C library for the macOS app (header: `include/masterchain.h`).
//!
//! Rules for every exported function:
//! - Pointers may be null where the header says so; everything else is checked by the caller.
//! - Nothing panics across the boundary: each function catches a panic and returns a neutral
//!   value (a panic unwinding into Swift would be undefined behavior).
//! - Functions marked "audio thread" don't allocate, block or call into the system.

mod chains;
mod clap;
mod engine;
mod eq;
mod jsfx;

pub use chains::*;
pub use clap::*;
pub use engine::*;
pub use eq::*;
pub use jsfx::*;

use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

/// Runs `f`, turning a panic into `fallback`.
pub(crate) fn guarded<T>(fallback: T, f: impl FnOnce() -> T) -> T {
    catch_unwind(AssertUnwindSafe(f)).unwrap_or(fallback)
}

/// The library's version (static string).
#[no_mangle]
pub extern "C" fn mc_version() -> *const c_char {
    concat!(env!("CARGO_PKG_VERSION"), "\0").as_ptr() as *const c_char
}
