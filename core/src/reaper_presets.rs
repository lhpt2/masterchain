//! REAPER's own preset files: `presets/js-<plugin>.ini` in its resource folder, one per plugin,
//! holding the presets you saved in REAPER (factory presets are `.rpl` files next to the
//! plugin, see `rpl`). MasterChain reads and writes them, so a preset saved in either shows up in
//! both.
//!
//! ```text
//! [General]
//! NbPresets=2
//! [Preset0]
//! Data=<hex of the preset's data, then one byte: the sum of its bytes mod 256>
//! Len=<length of the data in bytes>
//! Name=<name>
//! ```
//!
//! A JSFX preset's data is the same as in a `.rpl`: its slider values (`-` for those not set),
//! the name, more values, a NUL byte, then the plugin's own serialized data.

use crate::rpl::{escape, number, tokenize};
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub(crate) const MAX_SLIDERS: u32 = 256;

/// A JSFX preset: its name, slider values and the plugin's own data (`@serialize`).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct JsPreset {
    pub name: String,
    /// Slider index (0-based) → value.
    #[serde(default)]
    pub sliders: BTreeMap<u32, f64>,
    /// As base64.
    #[serde(default, skip_serializing_if = "Vec::is_empty", with = "crate::effects::base64_vec")]
    pub data: Vec<u8>,
}

/// The presets of a preset file: names and their data.
pub fn parse_ini(text: &str) -> Vec<(String, Vec<u8>)> {
    let mut sections: BTreeMap<u32, (Option<String>, String, Option<usize>)> = BTreeMap::new();
    let mut count: Option<u32> = None;
    let mut current: Option<u32> = None;
    let mut general = false;
    for line in text.lines() {
        let line = line.trim_end_matches('\r');
        if let Some(section) = line.trim().strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
            general = section.eq_ignore_ascii_case("General");
            current = section.strip_prefix("Preset").and_then(|n| n.parse().ok());
            continue;
        }
        let Some((key, value)) = line.split_once('=') else { continue };
        if general {
            if key.trim() == "NbPresets" {
                count = value.trim().parse().ok();
            }
            continue;
        }
        let Some(index) = current else { continue };
        let entry = sections.entry(index).or_default();
        match key.trim() {
            "Name" => entry.0 = Some(value.to_string()),
            // long data may come in parts: Data, Data_1, Data_2 …
            k if k == "Data" || k.starts_with("Data_") => entry.1.push_str(value.trim()),
            "Len" => entry.2 = value.trim().parse().ok(),
            _ => {}
        }
    }
    sections
        .into_iter()
        .filter(|(index, _)| count.is_none_or(|c| *index < c))
        .filter_map(|(_, (name, hex, len))| {
            let name = name.filter(|n| !n.is_empty())?;
            let mut bytes = decode_hex(&hex)?;
            let len = len.unwrap_or(bytes.len().saturating_sub(1)).min(bytes.len());
            bytes.truncate(len);
            Some((name, bytes))
        })
        .collect()
}

/// A preset file's text for presets (names and their data).
pub fn serialize_ini(presets: &[(String, Vec<u8>)]) -> String {
    let mut text = format!("[General]\nNbPresets={}\n", presets.len());
    for (index, (name, data)) in presets.iter().enumerate() {
        let checksum = data.iter().fold(0u8, |sum, b| sum.wrapping_add(*b));
        let mut hex: String = data.iter().map(|b| format!("{b:02X}")).collect();
        hex += &format!("{checksum:02X}");
        // Names on one line, never empty (REAPER hides such presets).
        let name = name.replace(['\r', '\n'], " ");
        let name = if name.trim().is_empty() { "Preset".into() } else { name };
        text += &format!("\n[Preset{index}]\nData={hex}\nLen={}\nName={name}\n", data.len());
    }
    text
}

fn decode_hex(hex: &str) -> Option<Vec<u8>> {
    if !hex.len().is_multiple_of(2) {
        return None;
    }
    (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..i + 2], 16).ok()).collect()
}

/// A JSFX preset's data (as in `.rpl` files and REAPER's preset files).
pub fn js_blob(preset: &JsPreset) -> Vec<u8> {
    let mut fields = Vec::with_capacity(MAX_SLIDERS as usize + 1);
    for index in 0..MAX_SLIDERS {
        if index == 64 {
            fields.push(escape(&preset.name));
        }
        fields.push(preset.sliders.get(&index).map_or("-".to_string(), |v| number(*v)));
    }
    let mut bytes = fields.join(" ").into_bytes();
    bytes.push(0);
    bytes.extend_from_slice(&preset.data);
    bytes
}

/// A JSFX preset from its data.
pub fn js_preset(name: &str, blob: &[u8]) -> JsPreset {
    let end = blob.iter().position(|&b| b == 0).unwrap_or(blob.len());
    let fields = tokenize(&String::from_utf8_lossy(&blob[..end]));
    let mut sliders = BTreeMap::new();
    // Fields 0–63: sliders 1–64; field 64: the name again; then sliders 65–256.
    for (position, field) in fields.iter().enumerate() {
        if position == 64 {
            continue;
        }
        let index = if position < 64 { position } else { position - 1 } as u32;
        if index < MAX_SLIDERS && field != "-" {
            if let Ok(value) = field.parse::<f64>() {
                sliders.insert(index, value);
            }
        }
    }
    let data = blob.get(end + 1..).unwrap_or_default().to_vec();
    JsPreset { name: name.into(), sliders, data }
}

/// The JSFX presets of a preset file.
pub fn read_js(text: &str) -> Vec<JsPreset> {
    parse_ini(text).iter().map(|(name, blob)| js_preset(name, blob)).collect()
}

/// A preset file's text for JSFX presets.
pub fn write_js(presets: &[JsPreset]) -> String {
    serialize_ini(&presets.iter().map(|p| (p.name.clone(), js_blob(p))).collect::<Vec<_>>())
}

/// The presets of a preset file (none if it doesn't exist).
pub fn load(path: &std::path::Path) -> Vec<JsPreset> {
    std::fs::read(path).map(|bytes| read_js(&String::from_utf8_lossy(&bytes))).unwrap_or_default()
}

/// Writes a preset file (its folder made if needed; no presets: the file goes).
pub fn save(path: &std::path::Path, presets: &[JsPreset]) -> std::io::Result<()> {
    if presets.is_empty() {
        return match std::fs::remove_file(path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        };
    }
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let temporary = path.with_extension("ini.tmp");
    std::fs::write(&temporary, write_js(presets))?;
    std::fs::rename(temporary, path)
}

/// Adds a preset, or replaces the one of the same name (keeping its place).
pub fn set(presets: &mut Vec<JsPreset>, preset: JsPreset) {
    match presets.iter_mut().find(|p| p.name == preset.name) {
        Some(existing) => *existing = preset,
        None => presets.push(preset),
    }
}

/// The name of a JSFX's preset file in REAPER's `presets` folder, for its path under REAPER's
/// `Effects` folder (or a full path into it): `loser/3BandEQ` → `js-loser_3BandEQ.ini`.
pub fn js_file_name(path: &str) -> String {
    let relative = if path.starts_with('/') { crate::reaper::jsfx_reaper_path(path) } else { path.replace('\\', "/") };
    format!("js-{}.ini", relative.replace(['/', '\\', ':'], "_"))
}

// ---- Audio Units and CLAP: presets that are the plugin's state ---------------------------

/// A preset of an Audio Unit or a CLAP effect: its name and the plugin's state (an Audio Unit's
/// property list; a CLAP effect's state as its state extension gives it).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct StatePreset {
    pub name: String,
    #[serde(default, with = "crate::effects::base64_vec")]
    pub state: Vec<u8>,
}

/// The kinds of plugins whose presets are their state.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StateKind {
    AudioUnit,
    Clap,
}

impl StateKind {
    pub fn from_name(name: &str) -> Option<Self> {
        match name {
            "au" => Some(Self::AudioUnit),
            "clap" => Some(Self::Clap),
            _ => None,
        }
    }
}

/// A preset's data as REAPER keeps it (preset files, `.rpl`):
/// - Audio Unit: REAPER's header (as in a chain), the property list, then the preset's name
///   (its length with the NUL, the name, NUL) and 5 zero bytes;
/// - CLAP: text lines separated by NUL – `CFG 4 0 0 <name>`, `<STATE`, the state in base64
///   lines, `>` – as in a chain.
pub fn state_blob(kind: StateKind, preset: &StatePreset) -> Vec<u8> {
    match kind {
        StateKind::AudioUnit => {
            let mut out = Vec::new();
            for v in [1001u32, 0, 2, 1, 0, 2, 0, 2, 1, 0, 2, 0, preset.state.len() as u32] {
                out.extend_from_slice(&v.to_le_bytes());
            }
            out.extend_from_slice(&preset.state);
            let name = preset.name.replace('\0', "");
            out.extend_from_slice(&(name.len() as u32 + 1).to_le_bytes());
            out.extend_from_slice(name.as_bytes());
            out.extend_from_slice(&[0; 6]);
            out
        }
        StateKind::Clap => {
            let mut lines = vec![format!("CFG 4 0 0 {}", escape(&preset.name)), "<STATE".to_string()];
            let encoded = base64::engine::general_purpose::STANDARD.encode(&preset.state);
            lines.extend(encoded.as_bytes().chunks(256).map(|c| String::from_utf8_lossy(c).into_owned()));
            lines.push(">".into());
            let mut out = lines.join("\0").into_bytes();
            out.push(0);
            out
        }
    }
}

/// The state in a preset's data (see `state_blob`); `None` if it holds none.
pub fn state_of(kind: StateKind, blob: &[u8]) -> Option<Vec<u8>> {
    match kind {
        StateKind::AudioUnit => crate::reaper::au_state(blob),
        StateKind::Clap => {
            let parts: Vec<&[u8]> = blob.split(|b| *b == 0).collect();
            let start = parts.iter().position(|p| p.trim_ascii() == b"<STATE")? + 1;
            let text: String = parts[start..].iter().take_while(|p| p.trim_ascii() != b">").map(|p| String::from_utf8_lossy(p).trim().to_string()).collect();
            crate::rpl::decode_base64(&text)
        }
    }
}

/// The presets of a preset file of an Audio Unit or a CLAP effect (those without a state left
/// out).
pub fn read_states(kind: StateKind, text: &str) -> Vec<StatePreset> {
    parse_ini(text).into_iter().filter_map(|(name, blob)| Some(StatePreset { state: state_of(kind, &blob)?, name })).collect()
}

/// A preset file's text for presets of an Audio Unit or a CLAP effect.
pub fn write_states(kind: StateKind, presets: &[StatePreset]) -> String {
    serialize_ini(&presets.iter().map(|p| (p.name.clone(), state_blob(kind, p))).collect::<Vec<_>>())
}

/// How REAPER names a plugin in its preset file names: what isn't a letter or digit becomes `_`.
fn file_part(text: &str) -> String {
    text.chars().map(|c| if c.is_alphanumeric() { c } else { '_' }).collect()
}

/// The preset file of an Audio Unit in REAPER's `presets` folder: `au-<maker>_<name>.ini`.
pub fn au_file_name(manufacturer: &str, name: &str) -> String {
    format!("au-{}_{}.ini", file_part(manufacturer), file_part(name))
}

/// The preset file of a CLAP effect in REAPER's `presets` folder: `clap-<ID>.ini`
/// (`michaelwillis.dragonfly.plate` → `clap-michaelwillis_dragonfly_plate.ini`).
pub fn clap_file_name(id: &str) -> String {
    format!("clap-{}.ini", file_part(id))
}

#[cfg(test)]
mod tests {
    use super::*;

    // Saved in REAPER (macOS): a preset of the Audio Unit Luftikus, of the CLAP Dragonfly Plate.
    const REAPER_AU: &str = include_str!("../testdata/au-lkjb_Luftikus.ini");
    const REAPER_CLAP: &str = include_str!("../testdata/clap-michaelwillis_dragonfly_plate.ini");
    // The same CLAP preset as REAPER saves it to a file: the plugin's state.
    const REAPER_CLAP_STATE: &[u8] = include_bytes!("../testdata/dragonfly.CLAPPRESET");

    #[test]
    fn audio_unit_presets_as_reaper_keeps_them() {
        let presets = read_states(StateKind::AudioUnit, REAPER_AU);
        assert_eq!(presets.len(), 1);
        assert_eq!(presets[0].name, "luftikus_reaper");
        assert!(presets[0].state.starts_with(b"<?xml") && presets[0].state.ends_with(b"</plist>\n"));
        // written back byte for byte as REAPER wrote it
        assert_eq!(parse_ini(&write_states(StateKind::AudioUnit, &presets)), parse_ini(REAPER_AU));
        assert_eq!(au_file_name("lkjb", "Luftikus"), "au-lkjb_Luftikus.ini");
    }

    #[test]
    fn clap_presets_as_reaper_keeps_them() {
        let presets = read_states(StateKind::Clap, REAPER_CLAP);
        assert_eq!(presets.len(), 1);
        assert_eq!(presets[0].name, "dragonfly_reaper");
        assert_eq!(presets[0].state, REAPER_CLAP_STATE);
        let again = read_states(StateKind::Clap, &write_states(StateKind::Clap, &presets));
        assert_eq!(again, presets);
        assert_eq!(clap_file_name("michaelwillis.dragonfly.plate"), "clap-michaelwillis_dragonfly_plate.ini");
    }
    use base64::Engine;

    // As REAPER wrote it (from a shared preset collection): loser/3BandEQ.
    const REAPER_FILE: &str = "[Preset0]\nName=CK - 3-Band EQ - Low Pass\nData=2D32342E30303030303020302E30303030303020302E303030303030203830302E303030303030202D32342E303030303030202D352E303030303030202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D202D20434B202D20332D42616E64204551202D204C6F77205061737362\nLen=202\n[General]\nNbPresets=1\n";

    #[test]
    fn reads_a_file_reaper_wrote() {
        let presets = read_js(REAPER_FILE);
        assert_eq!(presets.len(), 1);
        assert_eq!(presets[0].name, "CK - 3-Band EQ - Low Pass");
        assert_eq!(presets[0].sliders, [(0, -24.0), (1, 0.0), (2, 0.0), (3, 800.0), (4, -24.0), (5, -5.0)].into());
    }

    #[test]
    fn written_the_way_reaper_reads_it() {
        let presets = vec![
            JsPreset { name: "Warm".into(), sliders: [(0, 3.0), (20, -1.5)].into(), data: vec![] },
            JsPreset { name: "With data".into(), sliders: [(0, 1.0)].into(), data: vec![0, 1, 2, 255] },
        ];
        let text = write_js(&presets);
        assert!(text.starts_with("[General]\nNbPresets=2\n"));
        // the checksum: the last byte of Data is the sum of the data's bytes
        for (name, blob) in parse_ini(&text) {
            let sum = blob.iter().fold(0u8, |s, b| s.wrapping_add(*b));
            let data_line = text.split(&format!("Name={name}")).next().unwrap().lines().rev().find(|l| l.starts_with("Data=")).unwrap();
            assert!(data_line.ends_with(&format!("{sum:02X}")));
        }
        assert_eq!(read_js(&text), presets);
    }

    #[test]
    fn the_same_data_as_rpl() {
        let preset = JsPreset { name: "x y".into(), sliders: [(0, 1.5), (70, 2.0)].into(), data: vec![] };
        let bank = crate::rpl::Bank { name: "b".into(), presets: vec![crate::rpl::Preset { name: "x y".into(), sliders: preset.sliders.clone() }] };
        let rpl = crate::rpl::serialize(&bank);
        let b64: String = rpl.lines().filter(|l| !l.trim_start().starts_with('<') && l.trim() != ">").map(str::trim).collect();
        assert_eq!(base64::engine::general_purpose::STANDARD.decode(b64).unwrap(), js_blob(&preset));
    }

    #[test]
    fn through_a_file() {
        let dir = std::env::temp_dir().join(format!("presets-{}", uuid::Uuid::new_v4()));
        let path = dir.join(js_file_name("loser/3BandEQ"));
        let mut presets = load(&path);
        assert!(presets.is_empty());
        set(&mut presets, JsPreset { name: "A".into(), sliders: [(0, 1.0)].into(), data: vec![] });
        set(&mut presets, JsPreset { name: "B".into(), sliders: [(0, 2.0)].into(), data: vec![] });
        set(&mut presets, JsPreset { name: "A".into(), sliders: [(0, 5.0)].into(), data: vec![] });
        save(&path, &presets).unwrap();
        assert_eq!(load(&path), presets);
        assert_eq!(load(&path)[0].sliders[&0], 5.0);
        save(&path, &[]).unwrap();
        assert!(!path.exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn file_names() {
        assert_eq!(js_file_name("loser/3BandEQ"), "js-loser_3BandEQ.ini");
        assert_eq!(js_file_name("/Users/me/Library/Application Support/REAPER/Effects/MasterChain/10-band EQ"), "js-MasterChain_10-band EQ.ini");
    }

    // A plugin's own data (ReEQ's settings): NUL bytes and all, through the file and back.
    #[test]
    fn serialized_data_through_the_file() {
        let data: Vec<u8> = (0..2000u32).map(|i| (i * 7 % 256) as u8).collect();
        let preset = JsPreset { name: "Bright".into(), sliders: [(0, 1.0), (3, -2.5)].into(), data: data.clone() };
        let back = read_js(&write_js(std::slice::from_ref(&preset)));
        assert_eq!(back, vec![preset]);
    }
}
