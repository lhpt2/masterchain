//! REAPER interoperability: effect chains as `.RfxChain`, the input mixer as tracks
//! (`.RTrackTemplate`, `.RPP`) – both ways.
//!
//! - **Chains**: JSFX by their path under REAPER's `Effects` folder and their slider values;
//!   Audio Units by manufacturer and name with their state (a property list, as REAPER keeps
//!   it); CLAP by ID with their state; LV2 by URI (without values); the built-in EQ as
//!   `MasterChain/10-band EQ`, a JSFX with the same filters ([`EQ_JSFX`], installed into
//!   REAPER's `Effects` folder by the app). Bypass goes along; gain staging and dry/wet don't
//!   exist per effect in REAPER and are left out.
//! - **Mixer**: a mix is a folder track (its volume, pan, mute, solo, its own chain, a
//!   hardware output per output pair), its sources are the tracks in the folder (level, pan,
//!   mute, solo, their chain; inputs of the interface as the track's input, monitored). What
//!   only MasterChain knows (which application, input gain) rides along in the tracks' `<EXT`
//!   data, which REAPER keeps; reading a template or project made in REAPER works without it:
//!   folders become mixes, tracks with an audio input become input sources.
//!
//! The chunk text itself (`<NAME tokens` … `>`, one line each) is read and written by
//! [`Chunk`].

use crate::chain::{ChainPreset, Effect, Slot};
use crate::effects::AuComponent;
use crate::eq::{EqProfile, BAND_COUNT};
use crate::rpl::{decode_base64, number, tokenize};
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use uuid::Uuid;

pub const CHAIN_EXTENSION: &str = "RfxChain";
pub const TRACK_TEMPLATE_EXTENSION: &str = "RTrackTemplate";
pub const PROJECT_EXTENSION: &str = "RPP";

/// The built-in EQ's path under REAPER's `Effects` folder.
pub const EQ_JSFX_PATH: &str = "MasterChain/10-band EQ";

// ---- Chunks ------------------------------------------------------------------------------

/// A line in a chunk: tokens, or a chunk of its own.
#[derive(Clone, Debug, PartialEq)]
pub enum Line {
    Tokens(Vec<String>),
    /// Written as it is (a JSFX's values, base64 data).
    Raw(String),
    Chunk(Chunk),
}

/// `<NAME tokens…` – lines – `>`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Chunk {
    pub name: String,
    /// The tokens after the name on its first line.
    pub args: Vec<String>,
    pub lines: Vec<Line>,
}

impl Chunk {
    pub fn new(name: &str, args: &[&str]) -> Self {
        Self { name: name.into(), args: args.iter().map(|a| a.to_string()).collect(), lines: Vec::new() }
    }

    pub fn line(&mut self, tokens: &[&str]) -> &mut Self {
        self.lines.push(Line::Tokens(tokens.iter().map(|t| t.to_string()).collect()));
        self
    }

    pub fn raw(&mut self, line: String) -> &mut Self {
        self.lines.push(Line::Raw(line));
        self
    }

    pub fn child(&mut self, chunk: Chunk) -> &mut Self {
        self.lines.push(Line::Chunk(chunk));
        self
    }

    /// The tokens of the first line starting with `key` (after the key).
    pub fn get(&self, key: &str) -> Option<&[String]> {
        self.lines.iter().find_map(|l| match l {
            Line::Tokens(t) if t.first().is_some_and(|k| k == key) => Some(&t[1..]),
            _ => None,
        })
    }

    pub fn number(&self, key: &str, index: usize) -> Option<f64> {
        self.get(key)?.get(index)?.parse().ok()
    }

    pub fn chunks<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Chunk> + 'a {
        self.lines.iter().filter_map(move |l| match l {
            Line::Chunk(c) if c.name == name => Some(c),
            _ => None,
        })
    }

    pub fn chunk(&self, name: &str) -> Option<&Chunk> {
        self.lines.iter().find_map(|l| match l {
            Line::Chunk(c) if c.name == name => Some(c),
            _ => None,
        })
    }

    /// The lines that are plain data (base64), joined.
    pub fn data(&self) -> String {
        self.lines
            .iter()
            .filter_map(|l| match l {
                Line::Tokens(t) if t.len() == 1 => Some(t[0].as_str()),
                Line::Raw(r) => Some(r.as_str()),
                _ => None,
            })
            .collect()
    }

    pub fn write(&self, out: &mut String, depth: usize) {
        let indent = "  ".repeat(depth);
        out.push_str(&indent);
        out.push('<');
        out.push_str(&self.name);
        for a in &self.args {
            out.push(' ');
            out.push_str(&quote(a));
        }
        out.push('\n');
        for line in &self.lines {
            match line {
                Line::Tokens(t) => {
                    out.push_str(&"  ".repeat(depth + 1));
                    out.push_str(&t.iter().map(|t| quote(t)).collect::<Vec<_>>().join(" "));
                    out.push('\n');
                }
                Line::Raw(r) => {
                    out.push_str(&"  ".repeat(depth + 1));
                    out.push_str(r);
                    out.push('\n');
                }
                Line::Chunk(c) => c.write(out, depth + 1),
            }
        }
        out.push_str(&indent);
        out.push_str(">\n");
    }
}

/// A token as REAPER writes it: bare if it can be, else in the first quote it doesn't contain.
pub fn quote(token: &str) -> String {
    if !token.is_empty() && !token.contains(char::is_whitespace) && !token.starts_with(['"', '\'', '`']) {
        return token.into();
    }
    for q in ['"', '\'', '`'] {
        if !token.contains(q) {
            return format!("{q}{token}{q}");
        }
    }
    format!("\"{}\"", token.replace('"', "'"))
}

/// The lines of a text as chunk lines: top-level token lines and chunks.
pub fn parse(text: &str) -> Vec<Line> {
    let mut stack: Vec<Chunk> = vec![Chunk::default()];
    for raw in text.lines() {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix('<') {
            let mut tokens = tokenize(rest);
            let name = if tokens.is_empty() { String::new() } else { tokens.remove(0) };
            stack.push(Chunk { name, args: tokens, lines: Vec::new() });
        } else if trimmed == ">" {
            if stack.len() > 1 {
                let done = stack.pop().unwrap();
                stack.last_mut().unwrap().lines.push(Line::Chunk(done));
            }
        } else {
            stack.last_mut().unwrap().lines.push(Line::Tokens(tokenize(trimmed)));
        }
    }
    // unclosed chunks: close them
    while stack.len() > 1 {
        let done = stack.pop().unwrap();
        stack.last_mut().unwrap().lines.push(Line::Chunk(done));
    }
    stack.pop().unwrap().lines
}

fn guid() -> String {
    format!("{{{}}}", Uuid::new_v4().to_string().to_uppercase())
}

pub(crate) fn base64_lines(data: &[u8]) -> Vec<String> {
    let text = base64::engine::general_purpose::STANDARD.encode(data);
    text.as_bytes().chunks(128).map(|c| String::from_utf8_lossy(c).into_owned()).collect()
}

fn fourcc(code: u32) -> String {
    code.to_be_bytes().iter().map(|&b| if b.is_ascii_graphic() { b as char } else { '?' }).collect()
}

// ---- Effects -----------------------------------------------------------------------------

/// A JSFX path as REAPER names it: the part under its `Effects` folder.
pub fn jsfx_reaper_path(path: &str) -> String {
    let path = path.replace('\\', "/");
    match path.rfind("/Effects/") {
        Some(i) => path[i + "/Effects/".len()..].to_string(),
        None => path.rsplit('/').next().unwrap_or(&path).to_string(),
    }
}

/// REAPER's header of an Audio Unit's data: 2 inputs, 2 outputs, each pin on its own channel;
/// then the length of the property list.
pub(crate) fn au_data(state: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut int = |v: u32| out.extend_from_slice(&v.to_le_bytes());
    for v in [1001, 0, 2, 1, 0, 2, 0, 2, 1, 0, 2, 0, state.len() as u32] {
        int(v);
    }
    out.extend_from_slice(state);
    out.extend_from_slice(&[1, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    out
}

/// The state in REAPER's data of an Audio Unit: after its header (1001, 0, the inputs' and the
/// outputs' pin masks, each a count and 8 bytes per pin), the length and the state itself; data
/// of another layout: the property list in it.
pub(crate) fn au_state(data: &[u8]) -> Option<Vec<u8>> {
    let int = |o: usize| data.get(o..o + 4).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize);
    if int(0) == Some(1001) {
        let outputs = 12 + int(8)? * 8;
        let length_at = outputs + 4 + int(outputs)? * 8;
        let start = length_at + 4;
        if let Some(state) = int(length_at).and_then(|l| data.get(start..start + l)) {
            return Some(state.to_vec());
        }
    }
    let start = [b"<?xml".as_slice(), b"bplist".as_slice()].iter().filter_map(|m| data.windows(m.len()).position(|w| w == *m)).min()?;
    let end = data.windows(8).position(|w| w == b"</plist>").map_or(data.len(), |p| p + 8);
    Some(data[start..end.max(start)].to_vec())
}

fn effect_chunk(effect: &Effect) -> Chunk {
    match effect {
        Effect::Eq { profile } => {
            // its name as REAPER's alias for the plugin
            let mut chunk = Chunk::new("JS", &[EQ_JSFX_PATH, &profile.name]);
            let sliders: BTreeMap<u32, f64> = profile.preset_sliders().into_iter().collect();
            chunk.raw(js_values(&sliders));
            chunk
        }
        Effect::Jsfx { path, sliders } => {
            let mut chunk = Chunk::new("JS", &[&jsfx_reaper_path(path), ""]);
            chunk.raw(js_values(sliders));
            chunk
        }
        Effect::AudioUnit { component, state } => {
            let maker = if component.manufacturer_name.is_empty() { fourcc(component.manufacturer) } else { component.manufacturer_name.clone() };
            let mut chunk = Chunk::new("AU", &[&format!("AU: {} ({maker})", component.name), &format!("{maker}: {}", component.name), ""]);
            for line in base64_lines(&au_data(state.as_deref().unwrap_or_default())) {
                chunk.raw(line);
            }
            chunk
        }
        Effect::Clap { id, name, state, .. } => {
            let mut chunk = Chunk::new("CLAP", &[&format!("CLAP: {name}"), id, ""]);
            chunk.line(&["CFG", "4", "0", "0", ""]);
            if let Some(state) = state {
                let mut s = Chunk::new("STATE", &[]);
                for line in base64_lines(state) {
                    s.raw(line);
                }
                chunk.child(s);
            }
            chunk
        }
        Effect::Lv2 { uri, name, .. } => Chunk::new("LV2", &[&format!("LV2: {name}"), uri, ""]),
    }
}

/// A JSFX's state line as REAPER writes it: sliders 1 … 64, `-` for those not set; with
/// sliders beyond (up to 256) then the preset name (none here) and sliders 65 … 256.
fn js_values(sliders: &BTreeMap<u32, f64>) -> String {
    let value = |i: u32| sliders.get(&i).map_or("-".into(), |v| number(*v));
    let mut fields: Vec<String> = (0..64u32).map(value).collect();
    let last = sliders.keys().copied().filter(|&i| i < crate::reaper_presets::MAX_SLIDERS).max().unwrap_or(0);
    if last >= 64 {
        fields.push("\"\"".into());
        fields.extend((64..=last).map(value));
    }
    fields.join(" ")
}

/// The slider values of a JSFX's state line (field 64, if there, is the preset name).
fn js_sliders(chunk: &Chunk) -> BTreeMap<u32, f64> {
    let line = chunk.lines.iter().find_map(|l| match l {
        Line::Tokens(t) => Some(t),
        _ => None,
    });
    let Some(tokens) = line else { return BTreeMap::new() };
    tokens
        .iter()
        .enumerate()
        .filter(|(position, _)| *position != 64)
        .map(|(position, v)| ((if position < 64 { position } else { position - 1 }) as u32, v))
        .filter(|(i, _)| *i < crate::reaper_presets::MAX_SLIDERS)
        .filter_map(|(i, v)| Some((i, v.parse().ok()?)))
        .collect()
}

/// An effect from its chunk (`None`: a kind MasterChain doesn't run, e.g. VST).
fn effect_of(chunk: &Chunk) -> Option<Effect> {
    match chunk.name.as_str() {
        "JS" => {
            let path = chunk.args.first()?.clone();
            let sliders = js_sliders(chunk);
            if path.trim_end_matches(".jsfx") == EQ_JSFX_PATH {
                let mut profile = EqProfile::flat(Uuid::new_v4());
                profile.name = chunk.args.get(1).filter(|n| !n.is_empty()).cloned().unwrap_or_else(|| "10-band EQ".into());
                profile.apply_preset_sliders(&sliders);
                return Some(Effect::Eq { profile });
            }
            Some(Effect::Jsfx { path, sliders })
        }
        "AU" => {
            // "Maker: Name" (second argument), else "AU: Name (Maker)"
            let (maker, name) = chunk
                .args
                .get(1)
                .and_then(|s| s.split_once(": "))
                .map(|(m, n)| (m.to_string(), n.to_string()))
                .or_else(|| {
                    let s = chunk.args.first()?.split_once(": ")?.1;
                    let (n, m) = s.rsplit_once(" (")?;
                    Some((m.trim_end_matches(')').to_string(), n.to_string()))
                })?;
            let state = decode_base64(&chunk.data()).and_then(|d| au_state(&d));
            let component = AuComponent { component_type: 0, subtype: 0, manufacturer: 0, name, manufacturer_name: maker };
            Some(Effect::AudioUnit { component, state })
        }
        "CLAP" => {
            let title = chunk.args.first().cloned().unwrap_or_default();
            let name = title.split_once(": ").map_or(title.clone(), |(_, n)| n.to_string());
            let id = chunk.args.get(1)?.clone();
            let state = chunk.chunk("STATE").and_then(|s| decode_base64(&s.data()));
            Some(Effect::Clap { id, name, params: BTreeMap::new(), state })
        }
        "LV2" => {
            let title = chunk.args.first().cloned().unwrap_or_default();
            let name = title.split_once(": ").map_or(title.clone(), |(_, n)| n.to_string());
            Some(Effect::Lv2 { uri: chunk.args.get(1)?.clone(), name, controls: BTreeMap::new() })
        }
        _ => None,
    }
}

/// The built-in gain staging's JSFX (`gain_jsfx`) under REAPER's `Effects` folder: an effect's
/// input and output gain are this plugin before and after it, named by `GAIN_IN` / `GAIN_OUT`,
/// so REAPER plays the chain as MasterChain does, and MasterChain reads them back as the
/// effect's gain staging.
pub const GAIN_JSFX_PATH: &str = "MasterChain/Gain";
pub const GAIN_IN: &str = "MasterChain input gain";
pub const GAIN_OUT: &str = "MasterChain output gain";

/// What only MasterChain uses, in a `<MASTERCHAIN` chunk REAPER skips: after an effect, its
/// window, process and the Audio Unit's codes; before the first effect, the chain's rack window.
const OWN: &str = "MASTERCHAIN";

/// A value as one line of JSON.
fn json_line<T: Serialize>(value: &T) -> Option<String> {
    let text = crate::json::to_string(value).ok()?;
    Some(text.lines().map(str::trim).collect::<Vec<_>>().join(" "))
}

fn fx_entry(lines: &mut Vec<Line>, bypassed: bool, chunk: Chunk, wet: Option<f64>, own: Option<Chunk>) {
    lines.push(Line::Tokens(vec!["BYPASS".into(), if bypassed { "1" } else { "0" }.into(), "0".into(), "0".into()]));
    lines.push(Line::Chunk(chunk));
    if let Some(wet) = wet {
        lines.push(Line::Tokens(vec!["WET".into(), number(wet)]));
    }
    lines.push(Line::Tokens(vec!["FLOATPOS".into(), "0".into(), "0".into(), "0".into(), "0".into()]));
    lines.push(Line::Tokens(vec!["FXID".into(), guid()]));
    lines.push(Line::Tokens(vec!["WAK".into(), "0".into(), "0".into()]));
    if let Some(own) = own {
        lines.push(Line::Chunk(own));
    }
}

fn gain_chunk(alias: &str, db: f64) -> Chunk {
    let mut chunk = Chunk::new("JS", &[GAIN_JSFX_PATH, alias]);
    chunk.raw(js_values(&[(0, db)].into()));
    chunk
}

/// MasterChain's own data of an effect (`None`: nothing beyond what REAPER keeps).
fn own_chunk(slot: &Slot) -> Option<Chunk> {
    let mut own = Chunk::new(OWN, &[]);
    match &slot.effect {
        // where the plugin is on this computer (REAPER finds it under its Effects folder)
        Effect::Jsfx { path, .. } if path.starts_with('/') => {
            own.line(&["PATH", path]);
        }
        Effect::AudioUnit { component, .. } => {
            own.line(&["AU", &component.component_type.to_string(), &component.subtype.to_string(), &component.manufacturer.to_string()]);
        }
        Effect::Clap { params, .. } if !params.is_empty() => {
            let values: Vec<String> = params.iter().map(|(k, v)| format!("{k}={}", number(*v))).collect();
            own.lines.push(Line::Tokens(std::iter::once("PARAMS".to_string()).chain(values).collect()));
        }
        Effect::Lv2 { controls, .. } if !controls.is_empty() => {
            let values: Vec<String> = controls.iter().map(|(k, v)| format!("{k}={}", number(f64::from(*v)))).collect();
            own.lines.push(Line::Tokens(std::iter::once("CONTROLS".to_string()).chain(values).collect()));
        }
        _ => {}
    }
    if slot.separate_process {
        own.line(&["SEPARATE_PROCESS", "1"]);
    }
    // A JSFX's own data (`@serialize`): its settings, for plugins that keep them there.
    if let Some(data) = slot.jsfx_data.as_ref().filter(|d| !d.is_empty()) {
        let mut chunk = Chunk::new("JSDATA", &[]);
        for line in base64_lines(data) {
            chunk.raw(line);
        }
        own.child(chunk);
    }
    if let Some(window) = slot.window.as_ref().and_then(json_line) {
        own.line(&["WINDOW", &window]);
    }
    (!own.lines.is_empty()).then_some(own)
}

/// The lines of an effect chain (what an `.RfxChain` holds, and a track's `<FXCHAIN`): each
/// effect with its gain staging around it and its dry/wet as REAPER's own.
fn chain_lines(slots: &[Slot]) -> Vec<Line> {
    let mut lines = Vec::new();
    for slot in slots {
        if slot.input_gain != 0.0 {
            fx_entry(&mut lines, slot.bypassed, gain_chunk(GAIN_IN, slot.input_gain), None, None);
        }
        let wet = slot.wet.filter(|w| *w < 1.0).map(|w| w.clamp(0.0, 1.0));
        fx_entry(&mut lines, slot.bypassed, effect_chunk(&slot.effect), wet, own_chunk(slot));
        if slot.output_gain != 0.0 {
            fx_entry(&mut lines, slot.bypassed, gain_chunk(GAIN_OUT, slot.output_gain), None, None);
        }
    }
    lines
}

/// One effect of a chain as REAPER lists it.
struct Entry<'a> {
    bypassed: bool,
    chunk: &'a Chunk,
    wet: Option<f64>,
    own: Option<&'a Chunk>,
}

fn is_effect(name: &str) -> bool {
    ["JS", "AU", "CLAP", "LV2", "VST", "DX", "VIDEO_EFFECT", "CONTAINER"].contains(&name)
}

/// The gain JSFX's role (`Some(true)`: input gain) and value.
fn gain_of(chunk: &Chunk) -> Option<(bool, f64)> {
    if chunk.name != "JS" || chunk.args.first()?.trim_end_matches(".jsfx") != GAIN_JSFX_PATH {
        return None;
    }
    let input = match chunk.args.get(1).map(String::as_str) {
        Some(GAIN_IN) => true,
        Some(GAIN_OUT) => false,
        _ => return None,
    };
    Some((input, js_sliders(chunk).get(&0).copied().unwrap_or(0.0)))
}

fn apply_own(slot: &mut Slot, own: &Chunk) {
    if own.get("SEPARATE_PROCESS").is_some_and(|v| v.first().is_some_and(|v| v == "1")) {
        slot.separate_process = true;
    }
    if let Some(data) = own.chunk("JSDATA").and_then(|c| decode_base64(&c.data())).filter(|d| !d.is_empty()) {
        slot.jsfx_data = Some(data);
    }
    if let Some(window) = own.get("WINDOW").and_then(|v| v.first()).and_then(|w| crate::json::from_str(w).ok()) {
        slot.window = Some(window);
    }
    let pairs = |key: &str| -> Vec<(String, f64)> {
        own.get(key)
            .map(|v| v.iter().filter_map(|p| p.split_once('=')).filter_map(|(k, v)| Some((k.to_string(), v.parse().ok()?))).collect())
            .unwrap_or_default()
    };
    match &mut slot.effect {
        Effect::Jsfx { path, .. } => {
            if let Some(full) = own.get("PATH").and_then(|v| v.first()) {
                *path = full.clone();
            }
        }
        Effect::AudioUnit { component, .. } => {
            if let Some(codes) = own.get("AU") {
                let n: Vec<u32> = codes.iter().filter_map(|c| c.parse().ok()).collect();
                if let [t, s, m] = n[..] {
                    component.component_type = t;
                    component.subtype = s;
                    component.manufacturer = m;
                }
            }
        }
        Effect::Clap { params, .. } => {
            params.extend(pairs("PARAMS").into_iter().filter_map(|(k, v)| Some((k.parse().ok()?, v))));
        }
        Effect::Lv2 { controls, .. } => {
            controls.extend(pairs("CONTROLS").into_iter().map(|(k, v)| (k, v as f32)));
        }
        _ => {}
    }
}

/// The effects among chain lines (gain staging folded back into the effects), the chain's own
/// MasterChain data, and how many effects were left out (kinds MasterChain doesn't run).
fn slots_of(lines: &[Line]) -> (Vec<Slot>, Option<&Chunk>, usize) {
    // REAPER's list: BYPASS, the plugin, WET …, MasterChain's data
    let mut entries: Vec<Entry> = Vec::new();
    let mut chain_own = None;
    let mut bypassed = false;
    for line in lines {
        match line {
            Line::Tokens(t) if t.first().is_some_and(|k| k == "BYPASS") => bypassed = t.get(1).is_some_and(|v| v != "0"),
            Line::Tokens(t) if t.first().is_some_and(|k| k == "WET") => {
                if let Some(e) = entries.last_mut() {
                    e.wet = t.get(1).and_then(|v| v.parse::<f64>().ok()).map(|w| w.clamp(0.0, 1.0));
                }
            }
            Line::Chunk(c) if is_effect(&c.name) => {
                entries.push(Entry { bypassed, chunk: c, wet: None, own: None });
                bypassed = false;
            }
            Line::Chunk(c) if c.name == OWN => match entries.last_mut() {
                Some(e) => e.own = Some(c),
                None => chain_own = Some(c),
            },
            _ => {}
        }
    }
    let mut slots: Vec<Slot> = Vec::new();
    let mut skipped = 0;
    let mut input_gain = 0.0;
    for entry in entries {
        match gain_of(entry.chunk) {
            Some((true, db)) => {
                input_gain += db;
                continue;
            }
            Some((false, db)) if !slots.is_empty() => {
                slots.last_mut().unwrap().output_gain += db;
                continue;
            }
            _ => {}
        }
        let Some(effect) = effect_of(entry.chunk) else {
            skipped += 1;
            input_gain = 0.0;
            continue;
        };
        let mut slot = Slot {
            effect,
            bypassed: entry.bypassed,
            input_gain: std::mem::take(&mut input_gain),
            output_gain: 0.0,
            wet: entry.wet.filter(|w| *w < 1.0),
            window: None,
            separate_process: false,
            jsfx_data: None,
        };
        if let Some(own) = entry.own {
            apply_own(&mut slot, own);
        }
        slots.push(slot);
    }
    (slots, chain_own, skipped)
}

/// A chain as an `.RfxChain` file's text – MasterChain's own chain file, which REAPER reads too.
pub fn chain_to_rfx(chain: &ChainPreset) -> String {
    let mut lines = Vec::new();
    if let Some(rack) = chain.rack.as_ref().and_then(json_line) {
        let mut own = Chunk::new(OWN, &[]);
        own.line(&["RACK", &rack]);
        lines.push(Line::Chunk(own));
    }
    lines.extend(chain_lines(&chain.slots));
    let mut out = String::new();
    for line in lines {
        match line {
            Line::Tokens(t) => {
                out.push_str(&t.iter().map(|t| quote(t)).collect::<Vec<_>>().join(" "));
                out.push('\n');
            }
            Line::Raw(r) => {
                out.push_str(&r);
                out.push('\n');
            }
            Line::Chunk(c) => c.write(&mut out, 0),
        }
    }
    out
}

/// An `.RfxChain` file (or a track's `<FXCHAIN` contents) as a chain named `name`; with the
/// number of effects left out.
pub fn rfx_to_chain(text: &str, name: &str) -> (ChainPreset, usize) {
    let lines = parse(text);
    // a whole <FXCHAIN … > pasted: its contents
    let lines = match lines.iter().find_map(|l| match l {
        Line::Chunk(c) if c.name == "FXCHAIN" => Some(c.lines.clone()),
        _ => None,
    }) {
        Some(inner) => inner,
        None => lines,
    };
    let (slots, own, skipped) = slots_of(&lines);
    let rack = own.and_then(|o| o.get("RACK")).and_then(|v| v.first()).and_then(|r| crate::json::from_str(r).ok());
    (ChainPreset { version: 1, name: name.into(), slots, rack }, skipped)
}

/// A chain's file name as an `.RfxChain`.
pub fn chain_file_name(name: &str) -> String {
    crate::rpl::file_name(name, "Chain", CHAIN_EXTENSION)
}

// ---- The input mixer -----------------------------------------------------------------------

pub use crate::mixer::{InputMix, MixSource, SourceKind};

/// A chain of a source or mix: its key, effects, bypass, auto gain.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceChain {
    pub key: String,
    pub chain: ChainPreset,
    #[serde(default)]
    pub bypassed: bool,
    #[serde(default)]
    pub auto_gain: bool,
}

/// The input mixer as scenes hold it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Mixer {
    #[serde(default)]
    pub mixes: Vec<InputMix>,
    #[serde(default)]
    pub chains: Vec<SourceChain>,
    #[serde(default)]
    pub input_gains: BTreeMap<String, f64>,
}

impl Mixer {
    fn chain(&self, key: &str) -> Option<&SourceChain> {
        // mix keys: case doesn't matter (UUIDs)
        self.chains.iter().find(|c| c.key == key || c.key.eq_ignore_ascii_case(key))
    }
}

fn db_to_gain(db: f64) -> f64 {
    10f64.powf(db / 20.0)
}

fn gain_to_db(gain: f64) -> f64 {
    if gain <= 0.0 {
        -150.0
    } else {
        20.0 * gain.log10()
    }
}

fn track(name: &str, volume_db: f64, pan: f64, muted: bool, solo: bool, bus: (i32, i32)) -> Chunk {
    let mut t = Chunk::new("TRACK", &[]);
    let vol = number(db_to_gain(volume_db));
    let pan = number(pan.clamp(-1.0, 1.0));
    t.line(&["NAME", name]);
    t.line(&["VOLPAN", &vol, &pan, "-1", "-1", "1"]);
    t.line(&["MUTESOLO", if muted { "1" } else { "0" }, if solo { "2" } else { "0" }, "0"]);
    t.line(&["ISBUS", &bus.0.to_string(), &bus.1.to_string()]);
    t.line(&["NCHAN", "2"]);
    t.line(&["TRACKID", &guid()]);
    t
}

fn fx_chain(chain: Option<&SourceChain>) -> Option<Chunk> {
    let chain = chain.filter(|c| !c.chain.slots.is_empty())?;
    let mut fx = Chunk::new("FXCHAIN", &[]);
    fx.line(&["SHOW", "0"]).line(&["LASTSEL", "0"]).line(&["DOCKED", "0"]);
    fx.lines.extend(chain_lines(&chain.chain.slots));
    Some(fx)
}

/// MasterChain's own data of a track (kept by REAPER as extension data).
fn ext(values: &[(&str, String)]) -> Chunk {
    let mut e = Chunk::new("EXT", &[]);
    for (k, v) in values {
        e.line(&[&format!("masterchain_{k}"), v]);
    }
    e
}

/// The mixer as tracks: per mix a folder track with its sources inside. `project`: a whole
/// `.RPP` (else the tracks of a track template).
pub fn mixer_to_tracks(mixer: &Mixer, project: bool) -> String {
    let mut tracks = Vec::new();
    for mix in &mixer.mixes {
        let mut folder = track(&mix.name, mix.volume_db, mix.pan, mix.muted, mix.solo, if mix.sources.is_empty() { (0, 0) } else { (1, 1) });
        folder.line(&["FX", if mixer.chain(&mix.chain_key()).is_some_and(|c| c.bypassed) { "0" } else { "1" }]);
        // on its output pairs (hardware outputs), not to the master
        let pairs = mix.output_pairs();
        folder.line(&["MAINSEND", if pairs.is_empty() { "1" } else { "0" }, "0"]);
        for pair in &pairs {
            folder.line(&["HWOUT", &(pair * 2).to_string(), "0", "1", "0", "0", "0", "0", "-1"]);
        }
        if let Some(fx) = fx_chain(mixer.chain(&mix.chain_key())) {
            folder.child(fx);
        }
        folder.child(ext(&[("mix", mix.id.to_string().to_uppercase()), ("outputs", serde_outputs(&mix.outputs))]));
        tracks.push(folder);
        let count = mix.sources.len();
        for (i, source) in mix.sources.iter().enumerate() {
            let bus = if i + 1 == count { (2, -1) } else { (0, 0) };
            let mut t = track(&source.kind.title(), source.gain_db, source.pan, source.muted, source.solo, bus);
            let key = source.chain_key();
            let chain = mixer.chain(&key);
            t.line(&["FX", if chain.is_some_and(|c| c.bypassed) { "0" } else { "1" }]);
            // an input of the interface: the track's input, monitored (so it plays live)
            match &source.kind {
                SourceKind::Input { channel } => {
                    t.line(&["REC", "0", &channel.to_string(), "1", "0", "0", "0", "0", "0"]);
                }
                SourceKind::InputPair { first_channel } => {
                    t.line(&["REC", "0", &(1024 + first_channel).to_string(), "1", "0", "0", "0", "0", "0"]);
                }
                _ => {}
            }
            t.line(&["MAINSEND", "1", "0"]);
            if let Some(fx) = fx_chain(chain) {
                t.child(fx);
            }
            let mut values = vec![("source", crate::json::to_string(&source.kind).unwrap_or_default().replace('\n', " "))];
            if source.chain.is_some() {
                values.push(("chain", key.clone()));
            }
            if let Some(gain) = mixer.input_gains.get(&key).filter(|g| **g != 0.0) {
                values.push(("input_gain", number(*gain)));
            }
            if chain.is_some_and(|c| c.auto_gain) {
                values.push(("auto_gain", "1".into()));
            }
            if source.linked_gain {
                values.push(("linked", "1".into()));
            }
            t.child(ext(&values));
            tracks.push(t);
        }
    }
    let mut out = String::new();
    if project {
        let mut p = Chunk::new("REAPER_PROJECT", &["0.1", "7.0/MasterChain", "0"]);
        p.line(&["SAMPLERATE", "48000", "0", "0"]);
        p.line(&["MASTER_NCH", "2", "2"]);
        for t in tracks {
            p.child(t);
        }
        p.write(&mut out, 0);
    } else {
        for t in tracks {
            t.write(&mut out, 0);
        }
    }
    out
}

/// A mix's outputs per channel: "0 2|1 3" (channels by "|", their outputs by " ").
fn serde_outputs(outputs: &[Vec<i64>]) -> String {
    outputs.iter().map(|o| o.iter().map(i64::to_string).collect::<Vec<_>>().join(" ")).collect::<Vec<_>>().join("|")
}

fn parse_outputs(text: &str) -> Vec<Vec<i64>> {
    text.split('|').map(|c| c.split_whitespace().filter_map(|o| o.parse().ok()).collect()).collect()
}

/// What reading tracks gave: the mixer, and what was left out.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportedMixer {
    pub mixer: Mixer,
    /// Effects MasterChain doesn't run (VST, …).
    pub skipped_effects: usize,
    /// Tracks that are no source MasterChain knows (no audio input, no MasterChain data).
    pub skipped_tracks: Vec<String>,
}

struct TrackInfo<'a> {
    chunk: &'a Chunk,
    depth_change: i32,
}

fn ext_value(track: &Chunk, key: &str) -> Option<String> {
    let e = track.chunk("EXT")?;
    let tokens = e.get(&format!("masterchain_{key}"))?;
    Some(tokens.join(" "))
}

fn chain_of(track: &Chunk, key: &str, name: &str, skipped: &mut usize) -> Option<SourceChain> {
    let fx = track.chunk("FXCHAIN")?;
    let (slots, _, s) = slots_of(&fx.lines);
    *skipped += s;
    if slots.is_empty() {
        return None;
    }
    let bypassed = track.number("FX", 0) == Some(0.0);
    let auto_gain = ext_value(track, "auto_gain").is_some_and(|v| v == "1");
    Some(SourceChain { key: key.into(), chain: ChainPreset { version: 1, name: name.into(), slots, rack: None }, bypassed, auto_gain })
}

fn volpan(track: &Chunk) -> (f64, f64) {
    let volume = track.number("VOLPAN", 0).map_or(0.0, gain_to_db).clamp(-60.0, 12.0);
    let pan = track.number("VOLPAN", 1).unwrap_or(0.0).clamp(-1.0, 1.0);
    (volume, pan)
}

fn mute_solo(track: &Chunk) -> (bool, bool) {
    (track.number("MUTESOLO", 0).is_some_and(|v| v != 0.0), track.number("MUTESOLO", 1).is_some_and(|v| v != 0.0))
}

/// A source from a track: from MasterChain's data, else from its audio input.
fn source_of(track: &Chunk) -> Option<MixSource> {
    let kind = ext_value(track, "source").and_then(|s| crate::json::from_str::<SourceKind>(&s).ok()).or_else(|| {
        let input = track.number("REC", 1)? as i64;
        match input {
            0..=1023 => Some(SourceKind::Input { channel: input }),
            1024..=2047 => Some(SourceKind::InputPair { first_channel: input - 1024 }),
            _ => None,
        }
    })?;
    let (gain_db, pan) = volpan(track);
    let (muted, solo) = mute_solo(track);
    Some(MixSource {
        id: Uuid::new_v4(),
        kind,
        gain_db,
        pan,
        muted,
        solo,
        chain: ext_value(track, "chain"),
        linked_gain: ext_value(track, "linked").is_some_and(|v| v == "1"),
        extra: Default::default(),
    })
}

/// Tracks (a track template, or a project) as an input mixer: each folder a mix, the tracks
/// in it (at any depth) its sources; tracks outside folders, if they are sources, a mix of
/// their own named `name`.
pub fn tracks_to_mixer(text: &str, name: &str) -> ImportedMixer {
    let lines = parse(text);
    let root: Vec<&Chunk> = lines
        .iter()
        .flat_map(|l| match l {
            Line::Chunk(c) if c.name == "REAPER_PROJECT" => c.chunks("TRACK").collect::<Vec<_>>(),
            Line::Chunk(c) if c.name == "TRACK" => vec![c],
            _ => vec![],
        })
        .collect();
    let tracks: Vec<TrackInfo> = root
        .into_iter()
        .map(|chunk| {
            let bus = chunk.get("ISBUS").map(|t| (t.first().and_then(|v| v.parse::<i32>().ok()).unwrap_or(0), t.get(1).and_then(|v| v.parse::<i32>().ok()).unwrap_or(0))).unwrap_or((0, 0));
            TrackInfo { chunk, depth_change: if bus.0 == 1 { 1 } else if bus.0 == 2 { bus.1.min(-1) } else { 0 } }
        })
        .collect();

    let mut result = ImportedMixer::default();
<<<<<<< HEAD
    let mut loose = InputMix::new(name);
    loose.set_playing(0, true);
=======
    let mut loose = InputMix { id: Uuid::new_v4(), name: name.into(), sources: vec![], volume_db: 0.0, muted: false, solo: false, pan: 0.0, output_pairs: vec![0], pair_routes: BTreeMap::new(), into_mixes: vec![], into_routes: BTreeMap::new(), extra: Default::default() };
>>>>>>> own_aggregate
    let mut depth = 0i32;
    let mut current: Option<InputMix> = None;
    let mut used_keys: std::collections::BTreeSet<String> = Default::default();

    fn add_chain(result: &mut ImportedMixer, chain: Option<SourceChain>) {
        if let Some(chain) = chain {
            if result.mixer.chains.iter().all(|c| c.key != chain.key) {
                result.mixer.chains.push(chain);
            }
        }
    }

    for info in &tracks {
        let t = info.chunk;
        let track_name = t.get("NAME").and_then(|n| n.first()).cloned().unwrap_or_default();
        if depth == 0 && info.depth_change > 0 {
            // a folder at the top: a mix
            let (volume_db, pan) = volpan(t);
            let (muted, solo) = mute_solo(t);
            let id = ext_value(t, "mix").and_then(|s| Uuid::parse_str(&s).ok()).unwrap_or_else(Uuid::new_v4);
            let mut pairs: Vec<i64> = t
                .lines
                .iter()
                .filter_map(|l| match l {
                    Line::Tokens(tok) if tok.first().is_some_and(|k| k == "HWOUT") => tok.get(1)?.parse::<i64>().ok(),
                    _ => None,
                })
                .filter(|ch| (0..1024).contains(ch))
                .map(|ch| ch / 2)
                .collect();
            pairs.sort();
            pairs.dedup();
            if pairs.is_empty() {
                pairs.push(0);
            }
            let mut mix = InputMix { id, name: if track_name.is_empty() { "Mix".into() } else { track_name.clone() }, ..InputMix::new("") };
            (mix.volume_db, mix.muted, mix.solo, mix.pan) = (volume_db, muted, solo, pan);
            match ext_value(t, "outputs") {
                Some(text) => mix.outputs = parse_outputs(&text),
                None => pairs.iter().for_each(|&p| mix.set_playing(p, true)),
            }
<<<<<<< HEAD
=======
            let pair_routes = ext_value(t, "routes").map(|s| parse_routes(&s)).unwrap_or_default();
            let mix = InputMix { id, name: if track_name.is_empty() { "Mix".into() } else { track_name.clone() }, sources: vec![], volume_db, muted, solo, pan, output_pairs, pair_routes, into_mixes: vec![], into_routes: BTreeMap::new(), extra: Default::default() };
>>>>>>> own_aggregate
            let key = mix.chain_key();
            let mut skipped = result.skipped_effects;
            let chain = chain_of(t, &key, &mix.name, &mut skipped);
            result.skipped_effects = skipped;
            add_chain(&mut result, chain);
            current = Some(mix);
        } else {
            match source_of(t) {
                Some(mut source) => {
                    let mut key = source.chain_key();
                    // the same source again with other effects: a chain of its own
                    let mut skipped = result.skipped_effects;
                    let chain = chain_of(t, &key, &track_name, &mut skipped);
                    result.skipped_effects = skipped;
                    if let Some(existing) = result.mixer.chains.iter().find(|c| c.key == key) {
                        if chain.as_ref().map(|c| &c.chain.slots) != Some(&existing.chain.slots) {
                            key = format!("{}#{}", source.kind.key(), Uuid::new_v4().to_string().to_uppercase());
                            source.chain = Some(key.clone());
                        }
                    } else if used_keys.contains(&key) && chain.is_some() {
                        key = format!("{}#{}", source.kind.key(), Uuid::new_v4().to_string().to_uppercase());
                        source.chain = Some(key.clone());
                    }
                    used_keys.insert(key.clone());
                    if let Some(gain) = ext_value(t, "input_gain").and_then(|g| g.parse::<f64>().ok()) {
                        result.mixer.input_gains.insert(key.clone(), gain);
                    }
                    add_chain(&mut result, chain.map(|mut c| {
                        c.key = key.clone();
                        c
                    }));
                    match (depth > 0, current.as_mut()) {
                        (true, Some(mix)) => mix.sources.push(source),
                        _ => loose.sources.push(source),
                    }
                }
                None => result.skipped_tracks.push(if track_name.is_empty() { "(unnamed)".into() } else { track_name.clone() }),
            }
        }
        depth = (depth + info.depth_change).max(0);
        if depth == 0 {
            if let Some(mix) = current.take() {
                result.mixer.mixes.push(mix);
            }
        }
    }
    if let Some(mix) = current.take() {
        result.mixer.mixes.push(mix);
    }
    if !loose.sources.is_empty() {
        result.mixer.mixes.push(loose);
    }
    result
}

// ---- The EQ as JSFX ----------------------------------------------------------------------

/// MasterChain's 10-band EQ as a JSFX (the same RBJ peaking filters and sliders as the
/// built-in one and its `.rpl` presets: 1–10 gains, 11–20 Qs, 21 preamp), for REAPER's
/// `Effects/MasterChain` folder.
pub fn eq_jsfx() -> String {
    let names = ["31 Hz", "63 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"];
    let mut s = String::from("desc:MasterChain 10-band EQ\n//tags: equalizer\n//author: MasterChain\n\n");
    for (i, n) in names.iter().enumerate() {
        s += &format!("slider{}:0<-12,12,0.1>{n} (dB)\n", i + 1);
    }
    for (i, n) in names.iter().enumerate() {
        s += &format!("slider{}:{}<0.3,8,0.01>{n} Q\n", i + 1 + BAND_COUNT, crate::eq::DEFAULT_Q);
    }
    s += "slider21:0<-24,12,0.1>Preamp (dB)\n\nin_pin:left\nin_pin:right\nout_pin:left\nout_pin:right\n\n";
    s += "@init\nfreq = 1000; // band frequencies at 1000…\n";
    for (i, f) in crate::eq::FREQUENCIES.iter().enumerate() {
        s += &format!("freq[{i}] = {f};\n");
    }
    s += r#"coef = 100; // 5 coefficients per band
state = 200; // 8 values per band (left and right)
memset(state, 0, 80);

@slider
pre = 10 ^ (slider21 / 20);
b = 0;
loop(10,
  g = slider(b + 1);
  q = max(0.3, min(8, slider(b + 11)));
  c = coef + b * 5;
  g == 0 ? (
    c[0] = 1; c[1] = 0; c[2] = 0; c[3] = 0; c[4] = 0;
  ) : (
    f = min(freq[b], srate * 0.45);
    A = 10 ^ (g / 40);
    w0 = 2 * $pi * f / srate;
    alpha = sin(w0) / (2 * q);
    cw = cos(w0);
    a0 = 1 + alpha / A;
    c[0] = (1 + alpha * A) / a0;
    c[1] = -2 * cw / a0;
    c[2] = (1 - alpha * A) / a0;
    c[3] = -2 * cw / a0;
    c[4] = (1 - alpha / A) / a0;
  );
  b += 1;
);

@sample
spl0 *= pre;
spl1 *= pre;
b = 0;
loop(10,
  c = coef + b * 5;
  s = state + b * 8;
  y = c[0] * spl0 + c[1] * s[0] + c[2] * s[1] - c[3] * s[2] - c[4] * s[3];
  s[1] = s[0]; s[0] = spl0; s[3] = s[2]; s[2] = y; spl0 = y;
  y = c[0] * spl1 + c[1] * s[4] + c[2] * s[5] - c[3] * s[6] - c[4] * s[7];
  s[5] = s[4]; s[4] = spl1; s[7] = s[6]; s[6] = y; spl1 = y;
  b += 1;
);
"#;
    s
}

/// MasterChain's gain staging as a JSFX (`GAIN_JSFX_PATH`): a gain in dB, nothing else.
pub fn gain_jsfx() -> String {
    "desc:MasterChain gain (an effect's input or output gain)\n//tags: utility gain\n//author: MasterChain\n\n\
     slider1:0<-60,24,0.1>Gain (dB)\n\nin_pin:left\nin_pin:right\nout_pin:left\nout_pin:right\n\n\
     @slider\ngain = 10 ^ (slider1 / 20);\n\n@sample\nspl0 *= gain;\nspl1 *= gain;\n"
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn slot(effect: Effect, bypassed: bool) -> Slot {
        Slot { effect, bypassed, input_gain: 0.0, output_gain: 0.0, wet: None, window: None, separate_process: false, jsfx_data: None }
    }

    fn chain() -> ChainPreset {
        let mut profile = EqProfile::flat(Uuid::new_v4());
        profile.name = "Warm".into();
        profile.gains[0] = 3.0;
        profile.qs[2] = 2.5;
        profile.preamp = -4.5;
        let au = AuComponent { component_type: 0x61756678, subtype: 0x64656c79, manufacturer: 0x6170706c, name: "AUDelay".into(), manufacturer_name: "Apple".into() };
        ChainPreset {
            version: 1,
            name: "Vocal".into(),
            slots: vec![
                slot(Effect::Eq { profile }, false),
                slot(Effect::Jsfx { path: "/Users/me/Library/Application Support/REAPER/Effects/loser/3BandEQ".into(), sliders: [(0, -12.0), (2, 4.5)].into() }, true),
                slot(Effect::AudioUnit { component: au, state: Some(b"<?xml version=\"1.0\"?><plist><dict/></plist>".to_vec()) }, false),
                slot(Effect::Clap { id: "org.surge-synth-team.surge-xt-fx".into(), name: "Surge XT Effects".into(), params: BTreeMap::new(), state: Some(vec![1, 2, 3, 250]) }, false),
            ],
            rack: None,
        }
    }

    #[test]
    fn quoting() {
        assert_eq!(quote("abc"), "abc");
        assert_eq!(quote(""), "\"\"");
        assert_eq!(quote("a b"), "\"a b\"");
        assert_eq!(quote("say \"hi\""), "'say \"hi\"'");
        assert_eq!(tokenize(&quote("it's \"x\" now")), vec!["it's \"x\" now"]);
    }

    #[test]
    fn chain_through_an_rfxchain() {
        let text = chain_to_rfx(&chain());
        assert!(text.contains("<JS \"MasterChain/10-band EQ\" Warm"));
        assert!(text.contains("<JS loser/3BandEQ \"\"\n  -12 - 4.5 -"));
        assert!(text.contains("<AU \"AU: AUDelay (Apple)\" \"Apple: AUDelay\" \"\""));
        assert!(text.contains("<CLAP \"CLAP: Surge XT Effects\" org.surge-synth-team.surge-xt-fx \"\""));
        assert!(text.starts_with("BYPASS 0 0 0\n"));
        let (back, skipped) = rfx_to_chain(&text, "Vocal");
        assert_eq!(skipped, 0);
        assert_eq!(back.slots.len(), 4);
        let original = chain();
        // the EQ: its values again
        let (Effect::Eq { profile: a }, Effect::Eq { profile: b }) = (&back.slots[0].effect, &original.slots[0].effect) else { panic!() };
        assert_eq!((a.name.clone(), a.gains.clone(), a.qs.clone(), a.preamp), (b.name.clone(), b.gains.clone(), b.qs.clone(), b.preamp));
        // the JSFX: under REAPER's name, its sliders, bypassed
        assert_eq!(back.slots[1].effect, original.slots[1].effect);
        // REAPER itself goes by the name under its Effects folder
        let (reaper_only, _) = rfx_to_chain(&text.replace("PATH ", "IGNORED "), "Vocal");
        assert_eq!(reaper_only.slots[1].effect, Effect::Jsfx { path: "loser/3BandEQ".into(), sliders: [(0, -12.0), (2, 4.5)].into() });
        assert!(back.slots[1].bypassed);
        // the AU: maker, name, state
        let Effect::AudioUnit { component, state } = &back.slots[2].effect else { panic!() };
        assert_eq!((component.manufacturer_name.as_str(), component.name.as_str()), ("Apple", "AUDelay"));
        assert_eq!((component.component_type, component.subtype, component.manufacturer), (0x61756678, 0x64656c79, 0x6170706c));
        assert_eq!(state.as_deref(), Some(b"<?xml version=\"1.0\"?><plist><dict/></plist>".as_slice()));
        // the CLAP: ID and state
        assert_eq!(back.slots[3].effect, Effect::Clap { id: "org.surge-synth-team.surge-xt-fx".into(), name: "Surge XT Effects".into(), params: BTreeMap::new(), state: Some(vec![1, 2, 3, 250]) });
    }

    #[test]
    fn everything_of_masterchain_in_one_file_reaper_reads() {
        let mut c = chain();
        c.slots[1].input_gain = -2.0;
        c.slots[1].output_gain = 1.5;
        c.slots[1].wet = Some(0.4);
        c.slots[2].separate_process = true;
        c.slots[2].window = Some(crate::json::from_str(r#"{"x": 10, "y": 20, "title": "it's \"mine\""}"#).unwrap());
        c.slots[3].effect = Effect::Clap { id: "a.b".into(), name: "C".into(), params: [(3, 0.25)].into(), state: None };
        c.rack = Some(crate::json::from_str(r#"{"zoom": 2}"#).unwrap());
        let text = chain_to_rfx(&c);
        // REAPER's own: the gain stages as plugins around the effect, its dry/wet
        assert!(text.contains("<JS MasterChain/Gain \"MasterChain input gain\"\n  -2 -"));
        assert!(text.contains("<JS MasterChain/Gain \"MasterChain output gain\"\n  1.5 -"));
        assert!(text.contains("WET 0.4\n"));
        // the rest in MasterChain's chunks
        assert!(text.starts_with("<MASTERCHAIN\n  RACK "));
        assert!(text.contains("SEPARATE_PROCESS 1"));
        assert!(text.contains("PARAMS 3=0.25"));
        let (back, skipped) = rfx_to_chain(&text, &c.name);
        assert_eq!(skipped, 0);
        assert_eq!(back.slots.len(), 4);
        let eq_free = |p: &ChainPreset| p.slots[1..].to_vec();
        assert_eq!(eq_free(&back), eq_free(&c));
        assert_eq!(back.rack, c.rack);
        // a gain stage without its effect stays a plugin
        let lone = "BYPASS 0 0 0\n<JS MasterChain/Gain \"MasterChain output gain\"\n  3 -\n>\n";
        assert!(matches!(&rfx_to_chain(lone, "x").0.slots[0].effect, Effect::Jsfx { path, .. } if path == GAIN_JSFX_PATH));
    }

    #[test]
    fn jsfx_data_through_an_rfxchain() {
        let mut c = chain();
        let data: Vec<u8> = (0..=255u8).cycle().take(2000).collect();
        assert!(matches!(c.slots[1].effect, Effect::Jsfx { .. }));
        c.slots[1].jsfx_data = Some(data.clone());
        let back = rfx_to_chain(&chain_to_rfx(&c), "x").0;
        assert_eq!(back.slots[1].jsfx_data.as_deref(), Some(data.as_slice()));
        assert_eq!(back.slots[1].effect, c.slots[1].effect);
        assert_eq!(back.slots[2].jsfx_data, None);
    }

    #[test]
    fn more_than_64_sliders_as_reaper_writes_them() {
        let sliders: BTreeMap<u32, f64> = [(0, 1.0), (63, 2.0), (64, 3.0), (255, 4.0)].into();
        let line = js_values(&sliders);
        let fields: Vec<&str> = line.split(' ').collect();
        assert_eq!(fields.len(), 64 + 1 + 192);
        assert_eq!((fields[63], fields[64], fields[65], fields[256]), ("2", "\"\"", "3", "4"));
        // up to 64: the line as before
        assert_eq!(js_values(&[(1, 0.5)].into()).split(' ').count(), 64);
        let mut c = chain();
        c.slots[1].effect = Effect::Jsfx { path: "loser/3BandEQ".into(), sliders: sliders.clone() };
        let back = rfx_to_chain(&chain_to_rfx(&c), "x").0;
        let Effect::Jsfx { sliders: read, .. } = &back.slots[1].effect else { panic!() };
        assert_eq!(read, &sliders);
    }

    #[test]
    fn reads_a_chain_reaper_saved() {
        // REAPER 7 (macOS): a JSFX, the Audio Unit Luftikus, the CLAP Dragonfly Plate
        let (chain, skipped) = rfx_to_chain(include_str!("../testdata/test_masterchain.RfxChain"), "test");
        assert_eq!((chain.slots.len(), skipped), (3, 0));
        let Effect::Jsfx { path, sliders } = &chain.slots[0].effect else { panic!() };
        assert!(path.ends_with("Dis-Treasure (Tukan)"), "{path}");
        assert_eq!((sliders[&3], sliders[&4], sliders[&7]), (8.0, 7.6, 253.0));
        let Effect::AudioUnit { state: Some(state), .. } = &chain.slots[1].effect else { panic!() };
        let preset = crate::reaper_presets::read_states(crate::reaper_presets::StateKind::AudioUnit, include_str!("../testdata/au-lkjb_Luftikus.ini"));
        assert_eq!(state, &preset[0].state);
        let Effect::Clap { state: Some(state), .. } = &chain.slots[2].effect else { panic!() };
        assert!(state.starts_with(b"__dpf_state_begin__"));
    }

    #[test]
    fn chain_file_names() {
        assert_eq!(chain_file_name("Vocal / Live"), "Vocal - Live.RfxChain");
        assert_eq!(chain_file_name("  "), "Chain.RfxChain");
    }

    #[test]
    fn reads_reaper_files() {
        // as REAPER 4 wrote an Audio Unit; a VST (left out); a CLAP with REAPER's extra lines
        let text = "BYPASS 0 0 0\n<AU \"AU: MartinFinke: ds10\" \"MartinFinke: ds10\" \"\"\n  6QMAAAAAAAACAAAAAQAAAAAAAAACAAAAAAAAAAIAAAABAAAAAAAAAAIAAAAAAAAADgAAADw/eG1sPjwvcGxpc3Q+AQAAAAAAAAAAAA==\n>\nFLOAT 120 390 290 292\nFXID {61888DE0-DDE5-844E-96A2-50B07C3668CB}\nWAK 0\nBYPASS 1 0 0\n<VST \"VST: ReaComp (Cockos)\" reacomp.dll 0 \"\" 1919247213<5653547265636D726561636F6D700000> \"\"\n  bWNlcu9e\n>\nBYPASS 0 1 0\n<CLAP \"CLAPi: Surge XT (Surge Synth Team)\" org.surge-synth-team.surge-xt \"\"\n  CFG 4 1597 995 \"\"\n  <OUT_PINS\n  >\n  <STATE\n    c3ViMw==\n  >\n>\n";
        let (chain, skipped) = rfx_to_chain(text, "x");
        assert_eq!(skipped, 1);
        assert_eq!(chain.slots.len(), 2);
        let Effect::AudioUnit { component, state } = &chain.slots[0].effect else { panic!() };
        assert_eq!((component.manufacturer_name.as_str(), component.name.as_str()), ("MartinFinke", "ds10"));
        assert_eq!(state.as_deref(), Some(b"<?xml></plist>".as_slice()));
        let Effect::Clap { id, name, state, .. } = &chain.slots[1].effect else { panic!() };
        assert_eq!((id.as_str(), name.as_str()), ("org.surge-synth-team.surge-xt", "Surge XT (Surge Synth Team)"));
        assert_eq!(state.as_deref(), Some(b"sub3".as_slice()));
    }

    fn mixer() -> Mixer {
<<<<<<< HEAD
        let music = MixSource { id: Uuid::new_v4(), kind: SourceKind::App { bundle_id: "com.apple.Music".into(), name: "Music".into() }, gain_db: -3.0, pan: -0.25, muted: false, solo: false, chain: None, linked_gain: true };
        let mic = MixSource { id: Uuid::new_v4(), kind: SourceKind::Input { channel: 0 }, gain_db: 2.0, pan: 0.0, muted: true, solo: false, chain: None, linked_gain: false };
        let guitar = MixSource { id: Uuid::new_v4(), kind: SourceKind::InputPair { first_channel: 2 }, gain_db: 0.0, pan: 0.0, muted: false, solo: true, chain: None, linked_gain: false };
        let mut mix = InputMix { sources: vec![music, mic.clone(), guitar], volume_db: -6.0, pan: 0.1, ..InputMix::new("Stream") };
        mix.set_playing(0, true);
        mix.set_routes(6, 2);
        let mut mic2 = mic.clone();
        mic2.chain = Some("input:0#B".into());
        let mut rec = InputMix { sources: vec![mic2], ..InputMix::new("Recording") };
        rec.set_playing(1, true);
=======
        let music = MixSource { id: Uuid::new_v4(), kind: SourceKind::App { bundle_id: "com.apple.Music".into(), name: "Music".into() }, gain_db: -3.0, pan: -0.25, muted: false, solo: false, chain: None, linked_gain: true, extra: Default::default() };
        let mic = MixSource { id: Uuid::new_v4(), kind: SourceKind::Input { channel: 0 }, gain_db: 2.0, pan: 0.0, muted: true, solo: false, chain: None, linked_gain: false, extra: Default::default() };
        let guitar = MixSource { id: Uuid::new_v4(), kind: SourceKind::InputPair { first_channel: 2 }, gain_db: 0.0, pan: 0.0, muted: false, solo: true, chain: None, linked_gain: false, extra: Default::default() };
        let mix = InputMix { id: Uuid::new_v4(), name: "Stream".into(), sources: vec![music, mic.clone(), guitar], volume_db: -6.0, muted: false, solo: false, pan: 0.1, output_pairs: vec![0, 2], pair_routes: [("2".into(), 6)].into(), into_mixes: vec![], into_routes: BTreeMap::new(), extra: Default::default() };
        let mut mic2 = mic.clone();
        mic2.chain = Some("input:0#B".into());
        let rec = InputMix { id: Uuid::new_v4(), name: "Recording".into(), sources: vec![mic2], volume_db: 0.0, muted: false, solo: false, pan: 0.0, output_pairs: vec![1], pair_routes: BTreeMap::new(), into_mixes: vec![], into_routes: BTreeMap::new(), extra: Default::default() };
>>>>>>> own_aggregate
        let c = chain();
        Mixer {
            chains: vec![
                SourceChain { key: "input:0".into(), chain: ChainPreset { slots: c.slots[..2].to_vec(), ..c.clone() }, bypassed: false, auto_gain: true },
                SourceChain { key: "input:0#B".into(), chain: ChainPreset { slots: c.slots[1..2].to_vec(), ..c.clone() }, bypassed: true, auto_gain: false },
                SourceChain { key: mix.chain_key(), chain: ChainPreset { slots: c.slots[3..].to_vec(), ..c.clone() }, bypassed: false, auto_gain: false },
            ],
            input_gains: [("input:0".into(), 4.5)].into(),
            mixes: vec![mix, rec],
        }
    }

    #[test]
    fn mixer_through_a_track_template() {
        let original = mixer();
        let text = mixer_to_tracks(&original, false);
        assert!(text.contains("ISBUS 1 1"));
        assert!(text.contains("ISBUS 2 -1"));
        assert!(text.contains("HWOUT 4 0 1 0 0 0 0 -1"));
        assert!(text.contains("REC 0 1026 1 0"));
        let back = tracks_to_mixer(&text, "REAPER");
        assert_eq!(back.skipped_effects, 0);
        assert!(back.skipped_tracks.is_empty());
        let m = back.mixer;
        assert_eq!(m.mixes.len(), 2);
        for (a, b) in m.mixes.iter().zip(&original.mixes) {
            assert_eq!(a.id, b.id);
            assert_eq!(a.name, b.name);
            assert!((a.volume_db - b.volume_db).abs() < 1e-6);
            assert!((a.pan - b.pan).abs() < 1e-9);
            assert_eq!(a.outputs, b.outputs);
            assert_eq!(a.sources.len(), b.sources.len());
            for (s, t) in a.sources.iter().zip(&b.sources) {
                assert_eq!(s.kind, t.kind);
                assert!((s.gain_db - t.gain_db).abs() < 1e-6);
                assert_eq!((s.pan, s.muted, s.solo, &s.chain, s.linked_gain), (t.pan, t.muted, t.solo, &t.chain, t.linked_gain));
            }
        }
        assert_eq!(m.input_gains.get("input:0"), Some(&4.5));
        let shared = m.chains.iter().find(|c| c.key == "input:0").unwrap();
        assert_eq!(shared.chain.slots.len(), 2);
        assert!(shared.auto_gain);
        let own = m.chains.iter().find(|c| c.key == "input:0#B").unwrap();
        assert!(own.bypassed);
        assert_eq!(m.chains.iter().find(|c| c.key == original.mixes[0].chain_key()).unwrap().chain.slots.len(), 1);
        // as a project, too
        let project = mixer_to_tracks(&original, true);
        assert!(project.starts_with("<REAPER_PROJECT 0.1 7.0/MasterChain 0\n"));
        assert_eq!(tracks_to_mixer(&project, "x").mixer.mixes.len(), 2);
    }

    #[test]
    fn reads_a_template_made_in_reaper() {
        // a folder with a VST, an input track, a track without input; then a loose input track
        let text = "<TRACK\n  NAME Band\n  VOLPAN 0.5 0 -1 -1 1\n  ISBUS 1 1\n  HWOUT 2 0 1 0 0 0 0 -1\n  <FXCHAIN\n    BYPASS 0 0 0\n    <VST \"VST: ReaComp (Cockos)\" reacomp.dll 0 \"\" 1<00> \"\"\n      AAAA\n    >\n  >\n>\n<TRACK\n  NAME Vox\n  VOLPAN 1 -0.5 -1 -1 1\n  MUTESOLO 1 0 0\n  REC 0 3 1 0 0 0 0 0\n  ISBUS 0 0\n>\n<TRACK\n  NAME Synth\n  REC 0 6112 1 0 0 0 0 0\n  ISBUS 2 -1\n>\n<TRACK\n  NAME Keys\n  REC 1 1024 1 0 0 0 0 0\n  ISBUS 0 0\n>\n";
        let r = tracks_to_mixer(text, "From REAPER");
        assert_eq!(r.skipped_effects, 1);
        assert_eq!(r.skipped_tracks, vec!["Synth"]);
        assert_eq!(r.mixer.mixes.len(), 2);
        let band = &r.mixer.mixes[0];
        assert_eq!(band.name, "Band");
        assert!((band.volume_db + 6.0206).abs() < 1e-3);
        assert_eq!(band.output_pairs(), vec![1]);
        assert_eq!(band.sources.len(), 1);
        assert_eq!(band.sources[0].kind, SourceKind::Input { channel: 3 });
        assert!(band.sources[0].muted);
        assert_eq!(band.sources[0].pan, -0.5);
        let loose = &r.mixer.mixes[1];
        assert_eq!(loose.name, "From REAPER");
        assert_eq!(loose.sources[0].kind, SourceKind::InputPair { first_channel: 0 });
    }

    #[test]
    fn mixer_json_matches_the_mac_app() {
        let json = r#"{"mixes":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"Music","sources":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A11","kind":{"app":{"bundleID":"com.apple.Music","name":"Music"}},"gainDB":-3,"pan":0,"muted":false,"solo":false,"linkedGain":false},{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A12","kind":{"others":{}},"gainDB":0,"pan":0,"muted":false,"solo":false,"linkedGain":false}],"volumeDB":-6,"muted":false,"solo":false,"pan":0,"outputPairs":[0]}],"chains":[],"inputGains":{"app:com.apple.Music":-1.5}}"#;
        let m: Mixer = crate::json::from_str(json).unwrap();
        assert_eq!(m.mixes[0].sources[1].kind, SourceKind::Others {});
        assert_eq!(m.mixes[0].sources[0].kind.key(), "app:com.apple.Music");
        let again: Mixer = crate::json::from_str(&crate::json::to_string(&m).unwrap()).unwrap();
        assert_eq!(again, m);
    }

    #[test]
    fn eq_jsfx_declares_its_sliders() {
        let text = eq_jsfx();
        assert!(text.starts_with("desc:MasterChain 10-band EQ"));
        let info = crate::jsfx::analyze(&text).unwrap();
        let _ = info;
        assert!(text.contains("slider21:0<-24,12,0.1>Preamp (dB)"));
        assert!(text.contains("slider11:1.41<0.3,8,0.01>31 Hz Q"));
    }
}
