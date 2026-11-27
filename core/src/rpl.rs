//! REAPER's preset library format (`.rpl`), for presets that are slider values: JSFX presets
//! and the built-in EQ's. Written the way ysfx (and REAPER) write it, so REAPER can import the
//! files and the macOS app reads them too.
//!
//! ```text
//! <REAPER_PRESET_LIBRARY `JS: name`
//!   <PRESET `Preset name`
//!     base64( "v0 v1 - v3 … (64 values) name (192 more values)" NUL serialized-data )
//!   >
//! >
//! ```

use base64::Engine;
use std::collections::BTreeMap;
use std::path::Path;

const MAX_SLIDERS: u32 = 256;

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

    /// Adds a preset, or replaces the one with the same name (keeping its place).
    pub fn set(&mut self, preset: Preset) {
        match self.presets.iter_mut().find(|p| p.name == preset.name) {
            Some(existing) => *existing = preset,
            None => self.presets.push(preset),
        }
    }

    pub fn remove(&mut self, name: &str) {
        self.presets.retain(|p| p.name != name);
    }

    /// Reads a preset library file; `None` if it doesn't exist or isn't one.
    pub fn load(path: &Path) -> Option<Self> {
        let bytes = std::fs::read(path).ok()?;
        parse(&String::from_utf8_lossy(&bytes))
    }

    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let temporary = path.with_extension("rpl.tmp");
        std::fs::write(&temporary, serialize(self))?;
        std::fs::rename(temporary, path)
    }
}

/// Parses a preset library; `None` if the text isn't one.
pub fn parse(text: &str) -> Option<Bank> {
    let tokens = tokenize(text);
    if tokens.first().map(String::as_str) != Some("<REAPER_PRESET_LIBRARY") || tokens.len() < 2 {
        return None;
    }
    let mut bank = Bank::new(&tokens[1]);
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
        bank.presets.push(Preset { name, sliders: sliders_from_blob(&decode_base64(&base64)) });
    }
    Some(bank)
}

/// Slider values from a preset's data: the text before the first NUL byte.
fn sliders_from_blob(blob: &[u8]) -> BTreeMap<u32, f64> {
    let end = blob.iter().position(|&b| b == 0).unwrap_or(blob.len());
    let fields = tokenize(&String::from_utf8_lossy(&blob[..end]));
    let mut sliders = BTreeMap::new();
    // Fields 0–63: sliders 1–64; field 64: the name again; then sliders 65–256.
    for (position, field) in fields.iter().enumerate() {
        if position == 64 {
            continue;
        }
        let index = if position < 64 { position } else { position - 1 } as u32;
        if index >= MAX_SLIDERS || field == "-" {
            continue;
        }
        if let Ok(value) = field.parse::<f64>() {
            sliders.insert(index, value);
        }
    }
    sliders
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

fn decode_base64(text: &str) -> Vec<u8> {
    let mut padded = text.to_string();
    while !padded.len().is_multiple_of(4) {
        padded.push('=');
    }
    base64::engine::general_purpose::STANDARD.decode(padded).unwrap_or_default()
}

pub fn serialize(bank: &Bank) -> String {
    let mut text = format!("<REAPER_PRESET_LIBRARY {}\n", escape(&bank.name));
    for preset in &bank.presets {
        text += &format!("  <PRESET `{}`\n", preset.name.replace('`', "'"));
        let encoded = base64::engine::general_purpose::STANDARD.encode(blob(preset));
        for chunk in encoded.as_bytes().chunks(128) {
            text += "    ";
            text += std::str::from_utf8(chunk).unwrap_or_default();
            text += "\n";
        }
        text += "  >\n";
    }
    text + ">\n"
}

fn blob(preset: &Preset) -> Vec<u8> {
    let mut fields = Vec::with_capacity(MAX_SLIDERS as usize + 1);
    for index in 0..MAX_SLIDERS {
        if index == 64 {
            fields.push(escape(&preset.name));
        }
        fields.push(preset.sliders.get(&index).map_or("-".to_string(), |v| number(*v)));
    }
    let mut bytes = fields.join(" ").into_bytes();
    bytes.push(0);
    bytes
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
fn escape(text: &str) -> String {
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
    use crate::eq::EqProfile;

    fn preset(name: &str, sliders: &[(u32, f64)]) -> Preset {
        Preset { name: name.into(), sliders: sliders.iter().copied().collect() }
    }

    #[test]
    fn round_trip() {
        let mut bank = Bank::new("MasterChain 10-band EQ");
        bank.set(preset("Warm", &[(0, 3.0), (1, 2.5), (10, 1.41), (20, -1.5)]));
        bank.set(preset("Bass 'n' \"Treble\"", &[(0, -12.0), (9, 12.0)]));
        let text = serialize(&bank);
        assert!(text.starts_with("<REAPER_PRESET_LIBRARY \"MasterChain 10-band EQ\"\n"));
        assert_eq!(parse(&text), Some(bank));
    }

    #[test]
    fn set_replaces_by_name_and_remove() {
        let mut bank = Bank { name: "b".into(), presets: vec![preset("A", &[(0, 1.0)]), preset("B", &[])] };
        bank.set(preset("A", &[(0, 2.0)]));
        assert_eq!(bank.presets.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["A", "B"]);
        assert_eq!(bank.presets[0].sliders[&0], 2.0);
        bank.remove("A");
        assert_eq!(bank.presets.len(), 1);
    }

    #[test]
    fn blob_layout_matches_ysfx() {
        // 64 values, the name, then 192 more; missing sliders are "-"; NUL at the end.
        let b = blob(&preset("My EQ", &[(0, 1.5), (64, 2.0)]));
        assert_eq!(b.last(), Some(&0));
        let fields = tokenize(std::str::from_utf8(&b[..b.len() - 1]).unwrap());
        assert_eq!(fields.len(), 257);
        assert_eq!(fields[0], "1.5");
        assert_eq!(fields[1], "-");
        assert_eq!(fields[64], "My EQ");
        assert_eq!(fields[65], "2");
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

    #[test]
    fn library_through_a_file() {
        let dir = std::env::temp_dir().join(format!("mc-rpl-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let path = dir.join("Presets").join("eq.rpl");
        let mut bank = Bank::new("MasterChain EQ");
        bank.set(Preset { name: "Warm".into(), sliders: [(0, 6.0), (1, 4.0), (10, -4.5)].into_iter().collect() });
        bank.set(Preset { name: "Bright \"air\" – 2".into(), sliders: [(9, 3.25)].into_iter().collect() });
        bank.set(Preset { name: "Flat".into(), sliders: Default::default() });
        bank.save(&path).unwrap();
        // Written whole or not at all: nothing temporary left.
        assert!(!path.with_extension("rpl.tmp").exists());

        let read = Bank::load(&path).unwrap();
        assert_eq!(read, bank);
        // Changed and saved over: the change is there, the rest as before.
        let mut changed = read.clone();
        changed.set(Preset { name: "Warm".into(), sliders: [(0, 3.0)].into_iter().collect() });
        changed.remove("Flat");
        changed.save(&path).unwrap();
        let again = Bank::load(&path).unwrap();
        assert_eq!(again.presets.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["Warm", "Bright \"air\" – 2"]);
        assert_eq!(again.presets[0].sliders[&0], 3.0);
        assert!(Bank::load(&dir.join("none.rpl")).is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
