//! REAPER files (see `masterchain_core::reaper`): effect chains (`.RfxChain`) and the input
//! mixer as tracks (`.RTrackTemplate`, `.RPP`). The values cross as JSON in the macOS app's
//! own format (`ChainPreset`, `MasterChainScene.Mixer`); the files' text is made and read here.

use crate::guarded;
use masterchain_core::chain::ChainPreset;
use masterchain_core::json;
use masterchain_core::reaper::{self, Mixer};
use std::ffi::{c_char, CStr, CString};

fn returned(text: String) -> *mut c_char {
    CString::new(text.replace('\0', "")).map_or(std::ptr::null_mut(), |c| c.into_raw())
}

unsafe fn text_of(text: *const c_char) -> Option<String> {
    (!text.is_null()).then(|| CStr::from_ptr(text).to_string_lossy().into_owned())
}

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

/// The input mixer (JSON as `MasterChainScene.Mixer`) as tracks: a project (`.RPP`) if
/// `project`, else a track template. NULL if it isn't a mixer.
///
/// # Safety
/// `mixer`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_mixer_to_tracks(mixer: *const c_char, project: bool) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(mixer) = text_of(mixer).and_then(|t| json::from_str::<Mixer>(&t).ok()) else { return std::ptr::null_mut() };
        returned(reaper::mixer_to_tracks(&mixer, project))
    })
}

/// A track template or project as an input mixer: JSON `{"mixer": Mixer, "skippedEffects": n,
/// "skippedTracks": [names]}`. Tracks outside folders form a mix named `name`.
///
/// # Safety
/// `text`, `name`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_reaper_tracks_to_mixer(text: *const c_char, name: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(text) = text_of(text) else { return std::ptr::null_mut() };
        let imported = reaper::tracks_to_mixer(&text, &text_of(name).unwrap_or_default());
        json::to_string(&imported).map_or(std::ptr::null_mut(), returned)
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
        let mixer = CString::new(r#"{"mixes":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"Live","sources":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A11","kind":{"input":{"channel":1}},"gainDB":-3,"pan":0,"muted":false,"solo":false,"linkedGain":false}],"volumeDB":0,"muted":false,"solo":false,"pan":0,"outputPairs":[0]}],"chains":[],"inputGains":{}}"#).unwrap();
        let tracks = take(unsafe { mc_reaper_mixer_to_tracks(mixer.as_ptr(), false) });
        assert!(tracks.contains("NAME Live"));
        let t = CString::new(tracks).unwrap();
        let imported = take(unsafe { mc_reaper_tracks_to_mixer(t.as_ptr(), c"R".as_ptr()) });
        assert!(imported.contains("\"skippedEffects\": 0"));
        assert!(imported.contains("\"channel\": 1"));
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
