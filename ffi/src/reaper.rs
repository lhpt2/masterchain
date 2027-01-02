//! REAPER files (see `masterchain_core::reaper`): effect chains (`.RfxChain`) and presets. The
//! values cross as JSON in the macOS app's own format (`ChainPreset`); the files' text is made and read here.

use crate::{guarded, returned, text_of};
use masterchain_core::chain::ChainPreset;
use masterchain_core::json;
use masterchain_core::reaper;
use std::ffi::c_char;

/// An `.RfxChain` file's text for a chain (JSON as `ChainPreset`). NULL if it isn't one.
///
/// # Safety
/// `chain`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_chain_to_rfx(chain: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(chain) = text_of(chain).and_then(|t| json::from_str::<ChainPreset>(&t).ok()) else { return std::ptr::null_mut() };
        returned(reaper::chain_to_rfx(&chain))
    })
}

/// A chain from an `.RfxChain` file's text: JSON `{"chain": ChainPreset, "skipped": n}` (n:
/// effects of kinds MasterChain doesn't run, left out).
///
/// # Safety
/// `text`, `name`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_rfx_to_chain(text: *const c_char, name: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(text) = text_of(text) else { return std::ptr::null_mut() };
        let (chain, skipped) = reaper::rfx_to_chain(&text, &text_of(name).unwrap_or_default());
        let Ok(chain) = json::to_string(&chain) else { return std::ptr::null_mut() };
        returned(format!("{{\"chain\": {chain}, \"skipped\": {skipped}}}"))
    })
}

/// The built-in EQ as a JSFX (for REAPER's `Effects/MasterChain/10-band EQ`).
#[no_mangle]
pub extern "C" fn mc_reaper_eq_jsfx() -> *mut c_char {
    guarded(std::ptr::null_mut(), || returned(reaper::eq_jsfx()))
}

/// The gain staging as a JSFX, for REAPER's `Effects/MasterChain/Gain`.
#[no_mangle]
pub extern "C" fn mc_reaper_gain_jsfx() -> *mut c_char {
    guarded(std::ptr::null_mut(), || returned(reaper::gain_jsfx()))
}

/// REAPER's preset file of a JSFX (`presets/js-….ini`): its presets as JSON
/// `[{"name", "sliders": {index: value}, "data": base64}]`.
///
/// # Safety
/// `text`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_presets_read(text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(text) = text_of(text) else { return std::ptr::null_mut() };
        json::to_string(&masterchain_core::reaper_presets::read_js(&text)).map_or(std::ptr::null_mut(), returned)
    })
}

/// A JSFX preset file's text for presets (JSON as `mc_reaper_presets_read` gives).
///
/// # Safety
/// `presets`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_presets_write(presets: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(presets) = text_of(presets).and_then(|t| json::from_str::<Vec<masterchain_core::reaper_presets::JsPreset>>(&t).ok()) else {
            return std::ptr::null_mut();
        };
        returned(masterchain_core::reaper_presets::write_js(&presets))
    })
}

/// The name of a JSFX's preset file in REAPER's `presets` folder, for its path (under REAPER's
/// `Effects` folder, or relative to it).
///
/// # Safety
/// `path`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_presets_file_name(path: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || match text_of(path) {
        Some(path) => returned(masterchain_core::reaper_presets::js_file_name(&path)),
        None => std::ptr::null_mut(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    fn take(p: *mut c_char) -> String {
        assert!(!p.is_null());
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_string();
        unsafe { crate::mc_string_free(p) };
        s
    }

    #[test]
    fn through_the_c_interface() {
        // a chain as the macOS app writes it
        let chain = CString::new(r#"{"name":"V","version":1,"slots":[{"effect":{"jsfx":{"path":"/x/Effects/loser/comp","sliders":{"0":-12}}},"bypassed":true,"inputGain":0,"outputGain":0}]}"#).unwrap();
        let rfx = take(unsafe { mc_reaper_chain_to_rfx(chain.as_ptr()) });
        assert!(rfx.contains("BYPASS 1 0 0\n<JS loser/comp \"\"\n  -12 -"));
        let text = CString::new(rfx).unwrap();
        let back = take(unsafe { mc_reaper_rfx_to_chain(text.as_ptr(), c"V".as_ptr()) });
        assert!(back.contains("\"skipped\": 0"));
        assert!(back.contains("loser/comp"));
        assert!(take(mc_reaper_eq_jsfx()).starts_with("desc:"));
        assert!(take(mc_reaper_gain_jsfx()).starts_with("desc:"));
        assert!(unsafe { mc_reaper_chain_to_rfx(c"nope".as_ptr()) }.is_null());
        // presets
        let presets = CString::new(r#"[{"name":"Warm","sliders":{"0":3,"20":-1.5},"data":"AAEC"}]"#).unwrap();
        let ini = take(unsafe { mc_reaper_presets_write(presets.as_ptr()) });
        assert!(ini.contains("NbPresets=1"));
        let ini = CString::new(ini).unwrap();
        let back = take(unsafe { mc_reaper_presets_read(ini.as_ptr()) });
        assert!(back.contains("\"Warm\"") && back.contains("AAEC"));
        assert_eq!(take(unsafe { mc_reaper_presets_file_name(c"loser/3BandEQ".as_ptr()) }), "js-loser_3BandEQ.ini");
    }
}
