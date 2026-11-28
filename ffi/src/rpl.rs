//! REAPER preset libraries (`.rpl`, see `masterchain_core::rpl`): read and written by the Rust
//! foundation only; the app keeps just the values.
//!
//! The values cross as text, one line each: the library's name, then a line per preset – its
//! sliders (`index=value`, separated by spaces), a tab, its name. Tabs and line breaks in names
//! become spaces.

use crate::guarded;
use masterchain_core::rpl::{self, Bank, Preset};
use std::ffi::{c_char, CStr, CString};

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

fn returned(text: String) -> *mut c_char {
    CString::new(text).map_or(std::ptr::null_mut(), |c| c.into_raw())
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

#[cfg(test)]
mod tests {
    use super::*;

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
            assert!(mc_rpl_parse(c"hello".as_ptr()).is_null());
        }
    }
}
