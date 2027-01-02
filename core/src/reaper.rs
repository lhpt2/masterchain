//! REAPER interoperability: effect chains as `.RfxChain`, both ways.
//!
//! - **Chains**: JSFX by their path under REAPER's `Effects` folder and their slider values;
//!   Audio Units by manufacturer and name with their state (a property list, as REAPER keeps
//!   it); CLAP by ID with their state; LV2 by URI (without values); the built-in EQ as
//!   `MasterChain/10-band EQ`, a JSFX with the same filters ([`EQ_JSFX`], installed into
//!   REAPER's `Effects` folder by the app). Bypass goes along; gain staging and dry/wet don't
//!   exist per effect in REAPER and are left out.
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
