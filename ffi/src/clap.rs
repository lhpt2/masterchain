//! CLAP effects (crate masterchain-clap, the same as on Linux): finding them, loading them,
//! their parameters, state and latency. The engine runs them natively (`mc_chains_add_clap`);
//! the app only shows them. Everything here but `mc_clap_set` runs on the main thread (the
//! plugins' main thread on macOS).

use crate::{guarded, write_text};
use masterchain_clap::{Clap, Plugin};
use std::ffi::{c_char, CStr, CString};
use std::sync::{Arc, Mutex};

/// The app's handle; chains handed to the engine (`mc_chains_add_clap`) share the plugin.
pub struct McClap {
    pub(crate) plugin: Arc<Plugin>,
    /// The parameters' texts, for `McClapParam` (valid as long as the handle).
    names: Vec<(CString, CString, Vec<CString>)>,
}

/// The engine's view of a CLAP effect.
pub(crate) struct ClapPlugin(pub(crate) Arc<Plugin>);

impl masterchain_engine::Plugin for ClapPlugin {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        self.0.process(left, right);
    }
}

/// An installed effect, as `mc_clap_effect` gives it (strings valid until `mc_clap_rescan`).
#[repr(C)]
pub struct McClapInfo {
    pub id: *const c_char,
    pub name: *const c_char,
    pub vendor: *const c_char,
    /// The `.clap` file or bundle.
    pub path: *const c_char,
    /// Its CLAP features, comma-separated (e.g. "audio-effect,reverb").
    pub features: *const c_char,
}

/// A parameter, as `mc_clap_param` gives it (strings valid as long as the handle).
#[repr(C)]
pub struct McClapParam {
    pub id: u32,
    pub name: *const c_char,
    /// Its group ("module", e.g. "Filter/Envelope"), may be empty.
    pub module: *const c_char,
    pub min: f64,
    pub max: f64,
    pub default_value: f64,
    pub stepped: bool,
    /// Names of the values of a stepped parameter with few values (`mc_clap_param_choice`).
    pub choice_count: usize,
}

/// The effects found (one entry: id, name, vendor, path, features).
static FOUND: Mutex<Vec<[CString; 5]>> = Mutex::new(Vec::new());
static SCANNED: Mutex<bool> = Mutex::new(false);

fn c(text: &str) -> CString {
    CString::new(text.replace('\0', "")).unwrap_or_default()
}

fn scan() {
    let mut scanned = SCANNED.lock().unwrap();
    if *scanned {
        return;
    }
    let effects = Clap::new().effects();
    *FOUND.lock().unwrap() = effects
        .iter()
        .map(|d| [c(&d.id), c(&d.name), c(&d.vendor), c(&d.path.to_string_lossy()), c(&d.features.join(","))])
        .collect();
    *scanned = true;
}

/// How many CLAP effects are installed (looked for once, in `$CLAP_PATH`,
/// ~/Library/Audio/Plug-Ins/CLAP and /Library/Audio/Plug-Ins/CLAP; `mc_clap_rescan` looks
/// again). Main thread.
#[no_mangle]
pub extern "C" fn mc_clap_effect_count() -> usize {
    guarded(0, || {
        scan();
        FOUND.lock().unwrap().len()
    })
}

/// Effect `index` (< `mc_clap_effect_count`). False if there is none.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_effect(index: usize, info: *mut McClapInfo) -> bool {
    guarded(false, || {
        scan();
        let found = FOUND.lock().unwrap();
        let (Some(entry), Some(info)) = (found.get(index), info.as_mut()) else { return false };
        *info = McClapInfo {
            id: entry[0].as_ptr(),
            name: entry[1].as_ptr(),
            vendor: entry[2].as_ptr(),
            path: entry[3].as_ptr(),
            features: entry[4].as_ptr(),
        };
        true
    })
}

/// Looks for the installed effects again (the strings of earlier `McClapInfo`s become
/// invalid). Main thread.
#[no_mangle]
pub extern "C" fn mc_clap_rescan() {
    guarded((), || {
        Clap::new().rescan();
        *SCANNED.lock().unwrap() = false;
    })
}

/// Sets the folders looked in besides the usual ones (`count` paths; may be null) and looks for
/// the installed effects again (as `mc_clap_rescan`). Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_set_folders(paths: *const *const c_char, count: usize) {
    guarded((), || {
        let folders = if paths.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(paths, count)
                .iter()
                .filter(|p| !p.is_null())
                .map(|p| std::path::PathBuf::from(CStr::from_ptr(*p).to_string_lossy().into_owned()))
                .collect()
        };
        masterchain_clap::set_extra_paths(folders);
        mc_clap_rescan();
    })
}

/// How many folders are looked in (`$CLAP_PATH`, the usual ones, the extra ones).
#[no_mangle]
pub extern "C" fn mc_clap_search_path_count() -> usize {
    guarded(0, || masterchain_clap::search_paths().len())
}

/// Search folder `index`, written to `buffer` (`size` bytes, NUL-terminated); false if there is
/// none.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_search_path(index: usize, buffer: *mut c_char, size: usize) -> bool {
    guarded(false, || {
        let paths = masterchain_clap::search_paths();
        paths.get(index).is_some_and(|path| write_text(buffer, size, &path.to_string_lossy()))
    })
}

/// Loads the effect with this ID, with saved parameter values (`count` of them) and/or its
/// whole saved state (`state`, `state_size` bytes; may be null). On failure returns null and
/// writes why to `error` (`error_size` bytes, NUL-terminated; may be null). Free with
/// `mc_clap_free`. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_load(id: *const c_char, sample_rate: f64, block_size: usize,
                                      param_ids: *const u32, param_values: *const f64, count: usize,
                                      state: *const u8, state_size: usize,
                                      error: *mut c_char, error_size: usize) -> *mut McClap {
    guarded(std::ptr::null_mut(), || {
        let write_error = |message: &str| {
            write_text(error, error_size, message);
        };
        if id.is_null() {
            write_error("no plugin ID");
            return std::ptr::null_mut();
        }
        let id = CStr::from_ptr(id).to_string_lossy().into_owned();
        let values: Vec<(u32, f64)> = if param_ids.is_null() || param_values.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(param_ids, count).iter().copied().zip(std::slice::from_raw_parts(param_values, count).iter().copied()).collect()
        };
        let state = (!state.is_null() && state_size > 0).then(|| std::slice::from_raw_parts(state, state_size));
        match Clap::new().instantiate(&id, sample_rate, block_size.max(16), &values, state) {
            Ok(plugin) => {
                let names = plugin.params.iter().map(|p| (c(&p.name), c(&p.module), p.choices.iter().map(|s| c(s)).collect())).collect();
                Box::into_raw(Box::new(McClap { plugin: Arc::new(plugin), names }))
            }
            Err(message) => {
                write_error(&message);
                std::ptr::null_mut()
            }
        }
    })
}

/// How many parameters the effect has.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_param_count(clap: *mut McClap) -> usize {
    guarded(0, || clap.as_ref().map_or(0, |c| c.plugin.params.len()))
}

/// Parameter `index` (< `mc_clap_param_count`). False if there is none.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_param(clap: *mut McClap, index: usize, param: *mut McClapParam) -> bool {
    guarded(false, || {
        let (Some(clap), Some(out)) = (clap.as_ref(), param.as_mut()) else { return false };
        let (Some(p), Some((name, module, choices))) = (clap.plugin.params.get(index), clap.names.get(index)) else { return false };
        *out = McClapParam {
            id: p.id,
            name: name.as_ptr(),
            module: module.as_ptr(),
            min: p.min,
            max: p.max,
            default_value: p.default,
            stepped: p.stepped,
            choice_count: choices.len(),
        };
        true
    })
}

/// The name of value `choice` of stepped parameter `index` (null if there is none).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_param_choice(clap: *mut McClap, index: usize, choice: usize) -> *const c_char {
    guarded(std::ptr::null(), || {
        clap.as_ref()
            .and_then(|c| c.names.get(index))
            .and_then(|(_, _, choices)| choices.get(choice))
            .map_or(std::ptr::null(), |s| s.as_ptr())
    })
}

/// A parameter's current value (NaN if it has no such parameter). Any thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_value(clap: *mut McClap, id: u32) -> f64 {
    guarded(f64::NAN, || clap.as_ref().and_then(|c| c.plugin.value(id)).unwrap_or(f64::NAN))
}

/// Sets a parameter (any thread); it takes effect at the next processed block.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_set(clap: *mut McClap, id: u32, value: f64) {
    guarded((), || {
        if let Some(c) = clap.as_ref() {
            c.plugin.set(id, value);
        }
    })
}

/// The plugin's whole state (CLAP state extension), `*size` bytes; null if it has none. Free
/// with `mc_clap_state_free`. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_save_state(clap: *mut McClap, size: *mut usize) -> *mut u8 {
    guarded(std::ptr::null_mut(), || {
        let (Some(c), Some(size)) = (clap.as_ref(), size.as_mut()) else { return std::ptr::null_mut() };
        let Some(data) = c.plugin.save_state() else { return std::ptr::null_mut() };
        let boxed = data.into_boxed_slice();
        *size = boxed.len();
        Box::into_raw(boxed) as *mut u8
    })
}

/// Loads a whole saved state into the running effect (a preset); its parameters' values are read
/// back. False if it has no state support or refused it. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`; `data`: `size` bytes.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_load_state(clap: *mut McClap, data: *const u8, size: usize) -> bool {
    guarded(false, || {
        let Some(c) = clap.as_ref() else { return false };
        if data.is_null() || size == 0 {
            return false;
        }
        c.plugin.load_state(std::slice::from_raw_parts(data, size))
    })
}

/// Frees what `mc_clap_save_state` returned.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_state_free(data: *mut u8, size: usize) {
    guarded((), || {
        if !data.is_null() {
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(data, size)));
        }
    })
}

/// The plugin's latency in frames (0 if it reports none). Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_latency(clap: *mut McClap) -> u32 {
    guarded(0, || clap.as_ref().map_or(0, |c| c.plugin.latency()))
}

// --- Plugin windows (macOS: embedded into an NSView of the app) --------------------------

/// Whether the effect has a window to embed. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_supported(clap: *mut McClap) -> bool {
    guarded(false, || clap.as_ref().is_some_and(|c| c.plugin.has_gui()))
}

/// Puts the effect's window into `nsview` (an NSView) and shows it; its size in points goes to
/// `width` and `height`. False if it couldn't (why: `error`, `error_size` bytes; may be null).
/// Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_open(clap: *mut McClap, nsview: *mut std::ffi::c_void, width: *mut u32, height: *mut u32,
                                          error: *mut c_char, error_size: usize) -> bool {
    guarded(false, || {
        let Some(c) = clap.as_ref() else { return false };
        match c.plugin.open_gui_in(nsview) {
            Ok((w, h)) => {
                if let Some(width) = width.as_mut() {
                    *width = w;
                }
                if let Some(height) = height.as_mut() {
                    *height = h;
                }
                true
            }
            Err(message) => {
                write_text(error, error_size, &message);
                false
            }
        }
    })
}

/// Closes the effect's window. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_close(clap: *mut McClap) {
    guarded((), || {
        if let Some(c) = clap.as_ref() {
            c.plugin.close_gui();
        }
    })
}

/// Whether the user may resize the effect's window. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_can_resize(clap: *mut McClap) -> bool {
    guarded(false, || clap.as_ref().is_some_and(|c| c.plugin.gui_can_resize()))
}

/// Asks the effect's window for the size in `width` and `height` (points); they get the size it
/// took. False if it didn't. Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_set_size(clap: *mut McClap, width: *mut u32, height: *mut u32) -> bool {
    guarded(false, || {
        let (Some(c), Some(w), Some(h)) = (clap.as_ref(), width.as_mut(), height.as_mut()) else { return false };
        match c.plugin.set_gui_size(*w, *h) {
            Some((nw, nh)) => {
                *w = nw;
                *h = nh;
                true
            }
            None => false,
        }
    })
}

/// The size the effect asked its window to have since the last call (any thread). False if none.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_take_resize_request(clap: *mut McClap, width: *mut u32, height: *mut u32) -> bool {
    guarded(false, || {
        let (Some(c), Some(w), Some(h)) = (clap.as_ref(), width.as_mut(), height.as_mut()) else { return false };
        match c.plugin.take_gui_resize_request() {
            Some((nw, nh)) => {
                *w = nw;
                *h = nh;
                true
            }
            None => false,
        }
    })
}

/// Whether the effect closed its window itself since the last call (any thread).
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn mc_clap_gui_take_closed(clap: *mut McClap) -> bool {
    guarded(false, || clap.as_ref().is_some_and(|c| c.plugin.take_gui_closed()))
}

/// Releases the app's handle; chains that still use the effect keep it until they are replaced.
/// Main thread.
///
/// # Safety
/// Pointers as described in `masterchain.h`.
#[no_mangle]
pub unsafe extern "C" fn mc_clap_free(clap: *mut McClap) {
    guarded((), || {
        if !clap.is_null() {
            drop(Box::from_raw(clap));
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bad_input_is_harmless() {
        unsafe {
            let mut error = [0 as c_char; 128];
            assert!(mc_clap_load(std::ptr::null(), 48_000.0, 512, std::ptr::null(), std::ptr::null(), 0, std::ptr::null(), 0, error.as_mut_ptr(), error.len()).is_null());
            // Looking for an installed plugin runs on the main thread (as CLAP wants it): on macOS
            // through the main queue, which a test's main thread never serves – it would wait
            // forever. There the app checks it.
            #[cfg(not(target_os = "macos"))]
            {
                let id = CString::new("org.example.not-installed").unwrap();
                assert!(mc_clap_load(id.as_ptr(), 48_000.0, 512, std::ptr::null(), std::ptr::null(), 0, std::ptr::null(), 0, error.as_mut_ptr(), error.len()).is_null());
                assert!(CStr::from_ptr(error.as_ptr()).to_string_lossy().contains("isn't installed"));
                assert!(!mc_clap_effect(usize::MAX, std::ptr::null_mut()));
            }
            assert_eq!(mc_clap_param_count(std::ptr::null_mut()), 0);
            assert!(mc_clap_value(std::ptr::null_mut(), 1).is_nan());
            mc_clap_set(std::ptr::null_mut(), 1, 0.5);
            assert_eq!(mc_clap_latency(std::ptr::null_mut()), 0);
            mc_clap_free(std::ptr::null_mut());
            mc_clap_state_free(std::ptr::null_mut(), 0);
            // Extra folders are looked in after the usual ones.
            let folder = CString::new("/tmp/masterchain-clap-test").unwrap();
            // Setting them looks for plugins again: on macOS (main queue, see above) only set.
            #[cfg(not(target_os = "macos"))]
            mc_clap_set_folders([folder.as_ptr()].as_ptr(), 1);
            #[cfg(target_os = "macos")]
            masterchain_clap::set_extra_paths(vec![folder.to_string_lossy().into_owned().into()]);
            let mut buffer = [0 as c_char; 512];
            let last = mc_clap_search_path_count() - 1;
            assert!(mc_clap_search_path(last, buffer.as_mut_ptr(), buffer.len()));
            assert_eq!(CStr::from_ptr(buffer.as_ptr()).to_str().unwrap(), "/tmp/masterchain-clap-test");
            assert!(!mc_clap_search_path(last + 1, buffer.as_mut_ptr(), buffer.len()));
            #[cfg(not(target_os = "macos"))]
            mc_clap_set_folders(std::ptr::null(), 0);
            #[cfg(target_os = "macos")]
            masterchain_clap::set_extra_paths(Vec::new());
        }
    }
}
