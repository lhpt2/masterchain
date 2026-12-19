//! REAPER preset libraries (`.rpl`, see `masterchain_core::rpl`): read and written by the Rust
//! foundation only; the app keeps just the values.
//!
//! The values cross as text, one line each: the library's name, then a line per preset – its
//! sliders (`index=value`, separated by spaces), a tab, its name. Tabs and line breaks in names
//! become spaces.

use crate::{guarded, returned};
use masterchain_core::rpl::{self, Bank, Preset};
use masterchain_core::reaper_presets::{au_file_name, clap_file_name, read_states, write_states, StateKind, StatePreset};
use std::ffi::{c_char, CStr};

fn one_line(text: &str) -> String {
    text.replace(['\t', '\n', '\r'], " ")
}

/// A library as the exchange text.
pub fn encode(bank: &Bank) -> String {
    let mut text = one_line(&bank.name);
    for preset in &bank.presets {
        let sliders: Vec<String> = preset.sliders.iter().map(|(index, value)| format!("{index}={value}")).collect();
        text += &format!("\n{}\t{}", sliders.join(" "), one_line(&preset.name));
    }
    text
}

/// The exchange text as a library (`None` if it isn't one).
pub fn decode(text: &str) -> Option<Bank> {
    let mut lines = text.split('\n');
    let mut bank = Bank::new(lines.next()?);
    for line in lines {
        let (sliders, name) = line.split_once('\t')?;
        let sliders = sliders
            .split(' ')
            .filter(|s| !s.is_empty())
            .map(|s| {
                let (index, value) = s.split_once('=')?;
                Some((index.parse().ok()?, value.parse().ok()?))
            })
            .collect::<Option<_>>()?;
        bank.presets.push(Preset { name: name.to_string(), sliders });
    }
    Some(bank)
}

/// Parses a preset library (the file's text); its values as the exchange text, to be freed
/// with `mc_string_free`. Null if the text isn't a library.
///
/// # Safety
/// `text`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_rpl_parse(text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        if text.is_null() {
            return std::ptr::null_mut();
        }
        rpl::parse(&CStr::from_ptr(text).to_string_lossy()).map_or(std::ptr::null_mut(), |bank| returned(encode(&bank)))
    })
}

/// A library's file text, from its values as the exchange text; to be freed with
/// `mc_string_free`. Null if `values` isn't exchange text.
///
/// # Safety
/// `values`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_rpl_serialize(values: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        if values.is_null() {
            return std::ptr::null_mut();
        }
        decode(&CStr::from_ptr(values).to_string_lossy()).map_or(std::ptr::null_mut(), |bank| returned(rpl::serialize(&bank)))
    })
}

/// A preset library with all of its presets' data, as JSON
/// `{"name": …, "presets": [{"name", "sliders": {index: value}, "data": base64}]}` (to be freed
/// with `mc_string_free`; null if the text isn't a library).
///
/// # Safety
/// `text`: a NUL-terminated string (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_rpl_read_presets(text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        if text.is_null() {
            return std::ptr::null_mut();
        }
        let Some((name, presets)) = rpl::parse_js(&CStr::from_ptr(text).to_string_lossy()) else { return std::ptr::null_mut() };
        let Ok(list) = masterchain_core::json::to_string(&presets) else { return std::ptr::null_mut() };
        let Ok(name) = masterchain_core::json::to_string(&name) else { return std::ptr::null_mut() };
        returned(format!("{{\"name\": {name}, \"presets\": {list}}}"))
    })
}

/// A preset library's file text, named `name`, for presets (JSON as `mc_reaper_presets_read`
/// gives, the plugins' own data too).
///
/// # Safety
/// `name`, `presets`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_rpl_write_presets(name: *const c_char, presets: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        if name.is_null() || presets.is_null() {
            return std::ptr::null_mut();
        }
        let Ok(list) = masterchain_core::json::from_str::<Vec<masterchain_core::reaper_presets::JsPreset>>(&CStr::from_ptr(presets).to_string_lossy()) else {
            return std::ptr::null_mut();
        };
        returned(rpl::serialize_js(&CStr::from_ptr(name).to_string_lossy(), &list))
    })
}

fn kind_of(kind: *const c_char) -> Option<StateKind> {
    if kind.is_null() {
        return None;
    }
    StateKind::from_name(&unsafe { CStr::from_ptr(kind) }.to_string_lossy())
}

fn text(ptr: *const c_char) -> Option<String> {
    (!ptr.is_null()).then(|| unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned())
}

/// The presets of an Audio Unit's (`kind` "au") or a CLAP effect's ("clap") REAPER preset file
/// as JSON `[{"name", "state": base64}]`.
///
/// # Safety
/// `kind`, `text`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_presets_read(kind: *const c_char, text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(kind), Some(text)) = (kind_of(kind), self::text(text)) else { return std::ptr::null_mut() };
        masterchain_core::json::to_string(&read_states(kind, &text)).map_or(std::ptr::null_mut(), returned)
    })
}

/// A REAPER preset file's text for such presets (JSON as `mc_plugin_presets_read` gives).
///
/// # Safety
/// `kind`, `presets`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_presets_write(kind: *const c_char, presets: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(kind), Some(json)) = (kind_of(kind), text(presets)) else { return std::ptr::null_mut() };
        let Ok(list) = masterchain_core::json::from_str::<Vec<StatePreset>>(&json) else { return std::ptr::null_mut() };
        returned(write_states(kind, &list))
    })
}

/// The name of a plugin's REAPER preset file: "au" with manufacturer code and name
/// (`au-lkjb_Luftikus.ini`), "clap" with the plugin ID (`b` unused).
///
/// # Safety
/// `kind`, `a`, `b`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_presets_file_name(kind: *const c_char, a: *const c_char, b: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let a = text(a).unwrap_or_default();
        match kind_of(kind) {
            Some(StateKind::AudioUnit) => returned(au_file_name(&a, &text(b).unwrap_or_default())),
            Some(StateKind::Clap) => returned(clap_file_name(&a)),
            None => std::ptr::null_mut(),
        }
    })
}

/// A preset library (`.rpl`) of an Audio Unit or a CLAP effect as JSON
/// `{"name", "presets": [{"name", "state"}]}`; null if the text isn't one.
///
/// # Safety
/// `kind`, `text`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_rpl_read(kind: *const c_char, text: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(kind), Some(text)) = (kind_of(kind), self::text(text)) else { return std::ptr::null_mut() };
        let Some((name, presets)) = rpl::parse_states(kind, &text) else { return std::ptr::null_mut() };
        let (Ok(name), Ok(list)) = (masterchain_core::json::to_string(&name), masterchain_core::json::to_string(&presets)) else { return std::ptr::null_mut() };
        returned(format!("{{\"name\": {name}, \"presets\": {list}}}"))
    })
}

/// A preset library's file text, named `name` (REAPER: "AU: Luftikus (lkjb)").
///
/// # Safety
/// `kind`, `name`, `presets`: NUL-terminated strings (or null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_rpl_write(kind: *const c_char, name: *const c_char, presets: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(kind), Some(name), Some(json)) = (kind_of(kind), text(name), text(presets)) else { return std::ptr::null_mut() };
        let Ok(list) = masterchain_core::json::from_str::<Vec<StatePreset>>(&json) else { return std::ptr::null_mut() };
        returned(rpl::serialize_states(kind, &name, &list))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn exchange_text_round_trip() {
        let bank = Bank {
            name: "JS: EQ".into(),
            presets: vec![
                Preset { name: "Warm\tone".into(), sliders: [(0, 3.0), (10, 1.41), (20, -1.5)].into() },
                Preset { name: "Empty".into(), sliders: Default::default() },
            ],
        };
        let text = encode(&bank);
        assert_eq!(text, "JS: EQ\n0=3 10=1.41 20=-1.5\tWarm one\n\tEmpty");
        let back = decode(&text).unwrap();
        assert_eq!(back.presets[0].name, "Warm one");
        assert_eq!(back.presets[0].sliders, bank.presets[0].sliders);
        assert_eq!(back.presets[1], bank.presets[1]);
        assert!(decode("name\nno tab").is_none());
    }

    #[test]
    fn through_the_c_interface() {
        let file = CString::new(rpl::serialize(&decode("JS: x\n0=1.5 64=2\tMy EQ").unwrap())).unwrap();
        unsafe {
            let values = mc_rpl_parse(file.as_ptr());
            assert_eq!(CStr::from_ptr(values).to_str().unwrap(), "JS: x\n0=1.5 64=2\tMy EQ");
            let again = mc_rpl_serialize(values);
            assert_eq!(CStr::from_ptr(again).to_str().unwrap(), file.to_str().unwrap());
            crate::mc_string_free(values);
            crate::mc_string_free(again);
            // with the plugins' own data
            let presets = CString::new(r#"[{"name":"Warm","sliders":{"0":3},"data":"AAEC"}]"#).unwrap();
            let library = mc_rpl_write_presets(c"JS: x".as_ptr(), presets.as_ptr());
            let read = mc_rpl_read_presets(library);
            let json = CStr::from_ptr(read).to_str().unwrap();
            assert!(json.contains("\"JS: x\"") && json.contains("AAEC") && json.contains("Warm"), "{json}");
            crate::mc_string_free(library);
            crate::mc_string_free(read);
            assert!(mc_rpl_parse(c"hello".as_ptr()).is_null());
        }
    }
}
