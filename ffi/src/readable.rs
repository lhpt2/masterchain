//! Effect chains readable in files and back (`masterchain_core::readable`): the macOS app hands
//! over the JSON of what it saves and gets the readable form – the plugins' states written to
//! `plugin-states` beside its files – and the other way round.

use crate::{guarded, returned, text_of};
use masterchain_core::json::{self, Opaque};
use masterchain_core::readable::{self, Names};
use std::ffi::c_char;
use std::path::Path;

/// Runs `convert` on the JSON `value`; the result as JSON (null: not JSON).
unsafe fn convert(value: *const c_char, base: *const c_char, names: *const c_char, convert: fn(&mut Opaque, &Path, &Names)) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(value), Some(base)) = (text_of(value), text_of(base)) else { return std::ptr::null_mut() };
        let Ok(mut value) = json::from_str::<Opaque>(&value) else { return std::ptr::null_mut() };
        let names = text_of(names).and_then(|t| json::from_str::<Opaque>(&t).ok()).map(|n| Names::from_json(&n)).unwrap_or_default();
        convert(&mut value, Path::new(&base), &names);
        json::to_string(&value).map_or(std::ptr::null_mut(), returned)
    })
}

/// Chains in `value` (JSON: a scene, a chain, anything with chains in it) readable, their
/// plugins' states written to `<base>/plugin-states`. `names`: JSON with `jsfxFolders` and the
/// `clap` effects' parameter names, or null. Free the result with `mc_string_free`.
///
/// # Safety
/// All arguments NUL-terminated strings (`names` may be null).
#[no_mangle]
pub unsafe extern "C" fn mc_chains_to_file(value: *const c_char, base: *const c_char, names: *const c_char) -> *mut c_char {
    convert(value, base, names, readable::to_file)
}

/// The reverse of `mc_chains_to_file`: readable chains as the app decodes them (states read
/// from `<base>/plugin-states`).
///
/// # Safety
/// As `mc_chains_to_file`.
#[no_mangle]
pub unsafe extern "C" fn mc_chains_from_file(value: *const c_char, base: *const c_char, names: *const c_char) -> *mut c_char {
    convert(value, base, names, readable::from_file)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    #[test]
    fn chains_go_there_and_back() {
        let dir = std::env::temp_dir().join(format!("mc-ffi-readable-{}", std::process::id()));
        let base = CString::new(dir.to_str().unwrap()).unwrap();
        let value = CString::new(r#"{"effect":{"clap":{"id":"org.x","name":"X","params":{"7":0.25},"state":"AQL/"}}}"#).unwrap();
        let file = unsafe { mc_chains_to_file(value.as_ptr(), base.as_ptr(), std::ptr::null()) };
        let shown = unsafe { CStr::from_ptr(file).to_str().unwrap().to_string() };
        assert!(shown.contains("clapstate") && shown.contains("\"id\": 7"), "{shown}");
        let shown = CString::new(shown).unwrap();
        let back = unsafe { mc_chains_from_file(shown.as_ptr(), base.as_ptr(), std::ptr::null()) };
        let back = unsafe { CStr::from_ptr(back).to_str().unwrap().to_string() };
        assert!(back.contains("\"state\": \"AQL/\"") && back.contains("\"7\": 0.25"), "{back}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
