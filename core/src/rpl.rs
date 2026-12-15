//! REAPER's preset library format (`.rpl`): a plugin's factory presets (the file next to it,
//! as in REAPER). Your presets are REAPER's preset files (`reaper_presets`); a preset's data is the same in both (`reaper_presets::js_blob`).
//!
//! ```text
//! <REAPER_PRESET_LIBRARY `JS: name`
//!   <PRESET `Preset name`
//!     base64( "v0 v1 - v3 … (64 values) name (192 more values)" NUL serialized-data )
//!   >
//! >
//! ```

use crate::reaper_presets::{js_blob, js_preset, state_blob, state_of, JsPreset, StateKind, StatePreset};
use base64::Engine;
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Clone, Debug, PartialEq)]
pub struct Preset {
    pub name: String,
    /// Slider index (0-based) → value.
    pub sliders: BTreeMap<u32, f64>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Bank {
    pub name: String,
    pub presets: Vec<Preset>,
}

impl Bank {
    pub fn new(name: &str) -> Self {
        Self { name: name.to_string(), presets: Vec::new() }
    }

    /// Reads a preset library file; `None` if it doesn't exist or isn't one.
    pub fn load(path: &Path) -> Option<Self> {
        let bytes = std::fs::read(path).ok()?;
        parse(&String::from_utf8_lossy(&bytes))
    }
}

/// Parses a preset library; `None` if the text isn't one.
pub fn parse(text: &str) -> Option<Bank> {
    let (name, presets) = parse_js(text)?;
    Some(Bank { name, presets: presets.into_iter().map(|p| Preset { name: p.name, sliders: p.sliders }).collect() })
}

/// Parses a preset library with all of its presets' data (the plugins' own data too): its name
/// and presets; `None` if the text isn't one.
pub fn parse_js(text: &str) -> Option<(String, Vec<JsPreset>)> {
    let tokens = tokenize(text);
    if tokens.first().map(String::as_str) != Some("<REAPER_PRESET_LIBRARY") || tokens.len() < 2 {
        return None;
    }
    let mut presets = Vec::new();
    let mut i = 2;
    while i < tokens.len() {
        let token = &tokens[i];
        i += 1;
        if token != "<PRESET" || i >= tokens.len() {
            continue;
        }
        let name = tokens[i].clone();
        i += 1;
        let mut base64 = String::new();
        while i < tokens.len() && tokens[i] != ">" {
            base64.push_str(&tokens[i]);
            i += 1;
        }
        i += 1; // ">"
        presets.push(js_preset(&name, &decode_base64(&base64).unwrap_or_default()));
    }
    Some((tokens[1].clone(), presets))
}

/// Splits like WDL's LineParser: whitespace separates, and a token may be quoted with `"`,
/// `'` or `` ` `` to contain spaces.
pub fn tokenize(text: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut quote: Option<char> = None;
    let mut in_token = false;
    for c in text.chars() {
        if let Some(q) = quote {
            if c == q {
                quote = None;
                tokens.push(std::mem::take(&mut current));
                in_token = false;
            } else {
                current.push(c);
            }
        } else if c.is_whitespace() {
            if in_token {
                tokens.push(std::mem::take(&mut current));
                in_token = false;
            }
        } else if !in_token && matches!(c, '"' | '\'' | '`') {
            quote = Some(c);
            in_token = true;
        } else {
            current.push(c);
            in_token = true;
        }
    }
    if in_token {
        tokens.push(current);
    }
    tokens
}

/// Base64 as REAPER writes it (in lines; padding may be missing); None if it isn't.
pub(crate) fn decode_base64(text: &str) -> Option<Vec<u8>> {
    let mut padded: String = text.chars().filter(|c| !c.is_whitespace()).collect();
    while !padded.len().is_multiple_of(4) {
        padded.push('=');
    }
    base64::engine::general_purpose::STANDARD.decode(padded).ok()
}

/// A preset library of an Audio Unit or a CLAP effect: its name and presets (those without a
/// state left out); `None` if the text isn't one.
pub fn parse_states(kind: StateKind, text: &str) -> Option<(String, Vec<StatePreset>)> {
    let tokens = tokenize(text);
    if tokens.first().map(String::as_str) != Some("<REAPER_PRESET_LIBRARY") || tokens.len() < 2 {
        return None;
    }
    let mut presets = Vec::new();
    let mut i = 2;
    while i < tokens.len() {
        let token = &tokens[i];
        i += 1;
        if token != "<PRESET" || i >= tokens.len() {
            continue;
        }
        let name = tokens[i].clone();
        i += 1;
        let mut encoded = String::new();
        while i < tokens.len() && tokens[i] != ">" {
            encoded.push_str(&tokens[i]);
            i += 1;
        }
        i += 1;
        if let Some(state) = decode_base64(&encoded).and_then(|blob| state_of(kind, &blob)) {
            presets.push(StatePreset { name, state });
        }
    }
    Some((tokens[1].clone(), presets))
}

/// A preset library of an Audio Unit or a CLAP effect, as REAPER exports one (its name, e.g.
/// `AU: Luftikus (lkjb)`).
pub fn serialize_states(kind: StateKind, name: &str, presets: &[StatePreset]) -> String {
    let mut text = format!("<REAPER_PRESET_LIBRARY {}\r\n", escape(name));
    for preset in presets {
        text += &format!("  <PRESET `{}`\r\n", preset.name.replace('`', "'"));
        let encoded = base64::engine::general_purpose::STANDARD.encode(state_blob(kind, preset));
        for chunk in encoded.as_bytes().chunks(128) {
            text += "    ";
            text += std::str::from_utf8(chunk).unwrap_or_default();
            text += "\r\n";
        }
        text += "  >\r\n";
    }
    text + ">\r\n"
}

/// A file name for a name: characters no file name may have replaced; empty: `fallback`.
pub fn file_name(name: &str, fallback: &str, extension: &str) -> String {
    let cleaned: String = name.trim().chars().map(|c| if "/:\\".contains(c) { '-' } else { c }).collect();
    format!("{}.{extension}", if cleaned.is_empty() { fallback } else { &cleaned })
}

pub fn serialize(bank: &Bank) -> String {
    let presets: Vec<JsPreset> = bank.presets.iter().map(|p| JsPreset { name: p.name.clone(), sliders: p.sliders.clone(), data: Vec::new() }).collect();
    serialize_js(&bank.name, &presets)
}

/// A preset library with all of its presets' data (the plugins' own too), as REAPER exports
/// one (FX window → Presets → Export preset library).
pub fn serialize_js(name: &str, presets: &[JsPreset]) -> String {
    let mut text = format!("<REAPER_PRESET_LIBRARY {}\n", escape(name));
    for preset in presets {
        text += &format!("  <PRESET `{}`\n", preset.name.replace('`', "'"));
        let encoded = base64::engine::general_purpose::STANDARD.encode(js_blob(preset));
        for chunk in encoded.as_bytes().chunks(128) {
            text += "    ";
            text += std::str::from_utf8(chunk).unwrap_or_default();
            text += "\n";
        }
        text += "  >\n";
    }
    text + ">\n"
}

/// A number the way ysfx writes it: plain decimal, trailing zeros removed.
pub fn number(value: f64) -> String {
    if !value.is_finite() {
        return "0".into();
    }
    let mut text = format!("{value:.10}");
    while text.ends_with('0') {
        text.pop();
    }
    if text.ends_with('.') {
        text.pop();
    }
    if text == "-0" {
        "0".into()
    } else {
        text
    }
}

/// Quotes a token if it contains spaces or quotes, like ysfx's `escapeString`.
pub(crate) fn escape(text: &str) -> String {
    let (double, single, backtick, space) = (text.contains('"'), text.contains('\''), text.contains('`'), text.contains(' '));
    if !double && !single && !backtick && !space && !text.is_empty() {
        text.to_string()
    } else if !double {
        format!("\"{text}\"")
    } else if !single {
        format!("'{text}'")
    } else if !backtick {
        format!("`{text}`")
    } else {
        format!("`{}`", text.replace('`', "'"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn audio_unit_preset_library_as_reaper_exports_it() {
        let text = include_str!("../testdata/luftikus_lib.RPL");
        let (name, presets) = parse_states(StateKind::AudioUnit, text).unwrap();
        assert_eq!(name, "AU: Luftikus (lkjb)");
        assert_eq!(presets, crate::reaper_presets::read_states(StateKind::AudioUnit, include_str!("../testdata/au-lkjb_Luftikus.ini")));
        assert_eq!(serialize_states(StateKind::AudioUnit, &name, &presets), text);
    }

    #[test]
    fn clap_preset_library_as_reaper_exports_it() {
        let text = include_str!("../testdata/dragonfly_lib.RPL");
        let (name, presets) = parse_states(StateKind::Clap, text).unwrap();
        assert_eq!(name, "CLAP: Dragonfly Plate Reverb (Michael Willis)");
        assert_eq!(presets.len(), 1);
        assert_eq!(presets[0].name, "dragonfly_reaper");
        assert_eq!(presets[0].state, include_bytes!("../testdata/dragonfly.CLAPPRESET"));
    }

    #[test]
    fn clap_preset_library_round_trip() {
        let presets = vec![StatePreset { name: "A b".into(), state: include_bytes!("../testdata/dragonfly.CLAPPRESET").to_vec() }];
        let text = serialize_states(StateKind::Clap, "CLAP: Dragonfly Plate", &presets);
        assert_eq!(parse_states(StateKind::Clap, &text), Some(("CLAP: Dragonfly Plate".into(), presets)));
    }
    use crate::eq::EqProfile;

    fn preset(name: &str, sliders: &[(u32, f64)]) -> Preset {
        Preset { name: name.into(), sliders: sliders.iter().copied().collect() }
    }

    #[test]
    fn round_trip() {
        let bank = Bank {
            name: "MasterChain 10-band EQ".into(),
            presets: vec![preset("Warm", &[(0, 3.0), (1, 2.5), (10, 1.41), (20, -1.5)]), preset("Bass 'n' \"Treble\"", &[(0, -12.0), (9, 12.0)])],
        };
        let text = serialize(&bank);
        assert!(text.starts_with("<REAPER_PRESET_LIBRARY \"MasterChain 10-band EQ\"\n"));
        assert_eq!(parse(&text), Some(bank));
    }

    #[test]
    fn reads_reaper_style_library() {
        // As REAPER writes it: line breaks inside the base64, a name in backticks, and binary
        // serialized data after the NUL byte.
        let text = format!("3 - 0.25 {} Preset", vec!["-"; 61].join(" "));
        let mut data = text.into_bytes();
        data.extend([0, 1, 2, 3]);
        let encoded = base64::engine::general_purpose::STANDARD.encode(&data);
        let library = format!("<REAPER_PRESET_LIBRARY `JS: Some plugin`\n  <PRESET `Preset`\n    {}\n    {}\n  >\n>", &encoded[..40], &encoded[40..]);
        let bank = parse(&library).unwrap();
        assert_eq!(bank.name, "JS: Some plugin");
        assert_eq!(bank.presets[0].name, "Preset");
        assert_eq!(bank.presets[0].sliders, [(0, 3.0), (2, 0.25)].into_iter().collect());
        // with the plugin's own data, for taking the presets over whole
        let (name, presets) = parse_js(&library).unwrap();
        assert_eq!(presets[0].data, vec![1, 2, 3]);
        // and written again with it
        assert_eq!(parse_js(&serialize_js(&name, &presets)).unwrap(), (name, presets));
    }

    #[test]
    fn not_a_library() {
        assert_eq!(parse("hello"), None);
        assert_eq!(parse(""), None);
    }

    #[test]
    fn numbers() {
        assert_eq!(number(1.0), "1");
        assert_eq!(number(-0.5), "-0.5");
        assert_eq!(number(1.41), "1.41");
        assert_eq!(number(-0.0), "0");
    }

    #[test]
    fn eq_preset_survives_the_file() {
        let mut profile = EqProfile::flat(uuid::Uuid::new_v4());
        profile.gains = (1..=10).map(f64::from).collect();
        profile.preamp = -3.0;
        let bank = Bank { name: "EQ".into(), presets: vec![Preset { name: "p".into(), sliders: profile.preset_sliders().into_iter().collect() }] };
        let mut loaded = EqProfile::flat(uuid::Uuid::new_v4());
        loaded.apply_preset_sliders(&parse(&serialize(&bank)).unwrap().presets[0].sliders);
        assert_eq!(loaded.gains, profile.gains);
        assert_eq!(loaded.preamp, -3.0);
        assert_eq!(loaded.q(0), profile.q(0));
    }
}
