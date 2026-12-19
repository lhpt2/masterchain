//! The same plugin in another format (`masterchain_core::plugin_formats`) for the app. Binary
//! states cross as base64 text.

use crate::{guarded, returned, text_of};
use base64::Engine;
use masterchain_core::json::{self, Opaque};
use masterchain_core::plugin_formats::{self, Parameter};
use std::ffi::c_char;

fn b64(text: *const c_char) -> Option<Vec<u8>> {
    base64::engine::general_purpose::STANDARD.decode(unsafe { text_of(text) }?.trim()).ok()
}

/// Whether an Audio Unit (name, vendor) and a CLAP effect (name, vendor – null if it isn't
/// installed –, ID) are the same plugin.
///
/// # Safety
/// NUL-terminated strings (`clap_vendor` may be null).
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_is_same(
    name: *const c_char,
    vendor: *const c_char,
    clap_name: *const c_char,
    clap_vendor: *const c_char,
    clap_id: *const c_char,
) -> bool {
    guarded(false, || {
        let (Some(name), Some(clap_name)) = (text_of(name), text_of(clap_name)) else { return false };
        let (vendor, clap_vendor, clap_id) = (text_of(vendor).unwrap_or_default(), text_of(clap_vendor), text_of(clap_id).unwrap_or_default());
        plugin_formats::is_same_plugin(&name, &vendor, &clap_name, clap_vendor.as_deref(), &clap_id)
    })
}

/// A CLAP state (base64) out of an Audio Unit's state (base64 of its property list); null if it
/// holds none. Free with `mc_string_free`.
///
/// # Safety
/// A NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_clap_state_from_au(state: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let Some(bytes) = b64(state) else { return std::ptr::null_mut() };
        plugin_formats::clap_state_from_audio_unit_state(&bytes)
            .map_or(std::ptr::null_mut(), |s| returned(base64::engine::general_purpose::STANDARD.encode(s)))
    })
}

/// An Audio Unit state (base64 of a binary property list) holding a CLAP effect's state (base64)
/// for the component; null if there is none. Free with `mc_string_free`.
///
/// # Safety
/// NUL-terminated strings.
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_au_state_from_clap(state: *const c_char, kind: u32, subtype: u32, manufacturer: u32, name: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(bytes), Some(name)) = (b64(state), text_of(name)) else { return std::ptr::null_mut() };
        plugin_formats::audio_unit_state_from_clap_state(&bytes, kind, subtype, manufacturer, &name)
            .map_or(std::ptr::null_mut(), |s| returned(base64::engine::general_purpose::STANDARD.encode(s)))
    })
}

fn parameters(text: *const c_char) -> Vec<Parameter> {
    let Some(Opaque::Array(list)) = unsafe { text_of(text) }.and_then(|t| json::from_str::<Opaque>(&t).ok()) else { return Vec::new() };
    let number = |p: &Opaque, key: &str| match p.get(key) {
        Some(Opaque::Float(f)) => *f,
        Some(Opaque::Int(i)) => *i as f64,
        Some(Opaque::UInt(u)) => *u as f64,
        _ => 0.0,
    };
    list.iter()
        .map(|p| Parameter {
            name: if let Some(Opaque::Str(s)) = p.get("name") { s.clone() } else { String::new() },
            min: number(p, "min"),
            max: number(p, "max"),
            value: number(p, "value"),
        })
        .collect()
}

/// The values for the target's parameters from the source's of the same name (both JSON lists of
/// `{name, min, max, value}`): a JSON object, target index → value. Free with `mc_string_free`.
///
/// # Safety
/// NUL-terminated strings.
#[no_mangle]
pub unsafe extern "C" fn mc_plugin_transfer(source: *const c_char, target: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let map = plugin_formats::transfer(&parameters(source), &parameters(target));
        let object = Opaque::Object(map.into_iter().map(|(i, v)| (i.to_string(), Opaque::Float(v))).collect());
        json::to_string(&object).map_or(std::ptr::null_mut(), returned)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    #[test]
    fn plugins_across_formats() {
        let c = |t: &str| CString::new(t).unwrap();
        let (name, vendor, id) = (c("TDR Kotelnikov"), c("Tokyo Dawn Labs"), c("com.tokyodawn.kotelnikov"));
        assert!(unsafe { mc_plugin_is_same(name.as_ptr(), vendor.as_ptr(), name.as_ptr(), std::ptr::null(), id.as_ptr()) });
        let state = c("AQID+g==");
        let au = unsafe { mc_plugin_au_state_from_clap(state.as_ptr(), 1, 2, 3, name.as_ptr()) };
        let au = c(unsafe { CStr::from_ptr(au) }.to_str().unwrap());
        let back = unsafe { mc_plugin_clap_state_from_au(au.as_ptr()) };
        assert_eq!(unsafe { CStr::from_ptr(back) }.to_str().unwrap(), "AQID+g==");
        let (source, target) = (c(r#"[{"name":"Mix","min":0,"max":100,"value":25}]"#), c(r#"[{"name":"mix","min":0,"max":1,"value":1}]"#));
        let values = unsafe { mc_plugin_transfer(source.as_ptr(), target.as_ptr()) };
        assert!(unsafe { CStr::from_ptr(values) }.to_str().unwrap().contains("0.25"));
    }
}
