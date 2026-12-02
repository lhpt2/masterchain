//! Effect chains as MasterChain's files hold them readable – in scenes and in the macOS app's
//! current setup (`current.mcscene`) – and back to the form the chains decode from. One
//! implementation for both directions and both systems.
//!
//! In a file:
//! - a JSFX's sliders are `params: [{ slider: 3, name: "Threshold (dB)", value: -12 }]` (the name
//!   from the plugin's file, for reading; `slider` – or, without it, `name` – says which);
//! - a CLAP effect's values are `params: [{ id: 7, name: "Drive", value: 0.25 }]` (names of
//!   the plugins loaded so far, given by the app);
//! - an Audio Unit's parameters that differ from its defaults are `params: [{ id, name, value }]`
//!   beside its state, which the app keeps in its saved state under `MasterChainParams`;
//! - what plugins keep as opaque data – an Audio Unit's state (an XML property list, as an
//!   `.aupreset`), a CLAP effect's state, a JSFX's `@serialize` data – is a file in
//!   `plugin-states` (`state: "plugin-states/Luftikus-3f9a2c41.aupreset"`), named by its content, so
//!   equal states are one file.
//!
//! The `params` count over the plugin's state when it is applied: change a value in the file, and
//! it is used. Chains in the usual form pass unchanged.

use crate::json::Opaque;
use base64::Engine;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// The folder of the state files, beside the settings.
pub const STATES_FOLDER: &str = "plugin-states";
/// Where an Audio Unit's saved state notes its changed parameters (not the unit's own key).
pub const AU_PARAMS_KEY: &str = "MasterChainParams";

/// What the app knows that makes the files readable: where JSFX are (to name their sliders) and
/// the parameter names of the CLAP effects loaded so far (plugin ID → parameter ID → name).
#[derive(Default)]
pub struct Names {
    pub jsfx_folders: Vec<PathBuf>,
    pub clap: BTreeMap<String, BTreeMap<u32, String>>,
}

impl Names {
    /// From the app's JSON: `{"jsfxFolders": [...], "clap": {"<plugin id>": {"7": "Drive"}}}`.
    pub fn from_json(value: &Opaque) -> Names {
        let mut names = Names::default();
        if let Some(Opaque::Array(folders)) = value.get("jsfxFolders") {
            names.jsfx_folders = folders.iter().filter_map(|f| if let Opaque::Str(s) = f { Some(PathBuf::from(s)) } else { None }).collect();
        }
        if let Some(Opaque::Object(plugins)) = value.get("clap") {
            for (id, params) in plugins {
                let Opaque::Object(params) = params else { continue };
                let map = params.iter().filter_map(|(k, v)| Some((k.parse().ok()?, if let Opaque::Str(s) = v { s.clone() } else { return None }))).collect();
                names.clap.insert(id.clone(), map);
            }
        }
        names
    }

    /// The names of a JSFX's sliders (`slider3:-12<-60,0,1>Threshold (dB)`), from its file.
    fn jsfx_sliders(&self, path: &str) -> BTreeMap<u32, String> {
        let candidates: Vec<PathBuf> = if Path::new(path).is_absolute() {
            vec![PathBuf::from(path)]
        } else {
            self.jsfx_folders.iter().flat_map(|f| [f.join(path), f.join(format!("{path}.jsfx"))]).collect()
        };
        let Some(text) = candidates.iter().find_map(|p| std::fs::read_to_string(p).ok()) else { return BTreeMap::new() };
        text.lines().filter_map(slider_declaration).collect()
    }
}

/// A slider's number and name from its declaration line.
pub fn slider_declaration(line: &str) -> Option<(u32, String)> {
    let line = line.trim();
    let rest = line.strip_prefix("slider")?;
    let (number, rest) = rest.split_once(':')?;
    let slider: u32 = number.parse().ok()?;
    let name = match rest.rfind('>') {
        Some(close) => &rest[close + 1..],
        None => rest.split_once(' ')?.1,
    };
    let name = name.trim_start_matches(['-', ' ']).trim();
    (!name.is_empty()).then(|| (slider, name.to_string()))
}

// MARK: Small helpers on the values

fn get_mut<'a>(entries: &'a mut [(String, Opaque)], key: &str) -> Option<&'a mut Opaque> {
    entries.iter_mut().find(|(k, _)| k == key).map(|(_, v)| v)
}

fn take(entries: &mut Vec<(String, Opaque)>, key: &str) -> Option<Opaque> {
    let index = entries.iter().position(|(k, _)| k == key)?;
    Some(entries.remove(index).1)
}

fn whole(value: &Opaque) -> Option<i64> {
    match value {
        Opaque::Int(i) => Some(*i),
        Opaque::UInt(u) => i64::try_from(*u).ok(),
        Opaque::Float(f) if f.fract() == 0.0 => Some(*f as i64),
        Opaque::Str(s) => s.parse().ok(),
        _ => None,
    }
}

/// `(number, value)` pairs of a map of numbers to values: the object form (`{"3": -12}`, as a
/// Swift `[Int: Double]` encodes) or the flat list form (`[3, -12, 1, 0.5]`).
fn pairs(value: &Opaque) -> Vec<(i64, Opaque)> {
    match value {
        Opaque::Object(entries) => entries.iter().filter_map(|(k, v)| Some((k.parse().ok()?, v.clone()))).collect(),
        Opaque::Array(items) => items.chunks(2).filter_map(|c| if let [k, v] = c { Some((whole(k)?, v.clone())) } else { None }).collect(),
        _ => Vec::new(),
    }
}

fn is_state_file(value: &Opaque) -> bool {
    matches!(value, Opaque::Str(s) if s.starts_with(&format!("{STATES_FOLDER}/")))
}

/// FNV-1a, 32 bits: names a state file by its content.
fn content_hash(data: &[u8]) -> String {
    let hash = data.iter().fold(0x811c_9dc5u32, |h, b| (h ^ u32::from(*b)).wrapping_mul(0x0100_0193));
    format!("{hash:08x}")
}

fn clean_name(name: &str) -> String {
    let cleaned: String = name.chars().map(|c| if "/:\\".contains(c) { '-' } else { c }).collect();
    let cleaned = cleaned.trim();
    if cleaned.is_empty() { "Plugin".into() } else { cleaned.into() }
}

fn b64_decode(text: &str) -> Option<Vec<u8>> {
    base64::engine::general_purpose::STANDARD.decode(text.trim()).ok()
}

fn b64_encode(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

/// Writes a state into `plugin-states`; its path there (None: couldn't be written).
fn write_state(base: &Path, name: &str, ext: &str, data: &[u8]) -> Option<Opaque> {
    let file = format!("{}-{}.{ext}", clean_name(name), content_hash(data));
    let dir = base.join(STATES_FOLDER);
    let path = dir.join(&file);
    if !path.exists() {
        std::fs::create_dir_all(&dir).ok()?;
        std::fs::write(&path, data).ok()?;
    }
    Some(Opaque::Str(format!("{STATES_FOLDER}/{file}")))
}

// MARK: Plist ↔ values (an Audio Unit's state)

fn plist_to_opaque(value: &plist::Value) -> Opaque {
    match value {
        plist::Value::String(s) => Opaque::Str(s.clone()),
        plist::Value::Real(r) => Opaque::Float(*r),
        plist::Value::Integer(i) => i.as_signed().map(Opaque::Int).unwrap_or_else(|| Opaque::UInt(i.as_unsigned().unwrap_or(0))),
        plist::Value::Boolean(b) => Opaque::Bool(*b),
        plist::Value::Array(items) => Opaque::Array(items.iter().map(plist_to_opaque).collect()),
        plist::Value::Dictionary(d) => Opaque::Object(d.iter().map(|(k, v)| (k.clone(), plist_to_opaque(v))).collect()),
        _ => Opaque::Null,
    }
}

fn opaque_to_plist(value: &Opaque) -> plist::Value {
    match value {
        Opaque::Str(s) => plist::Value::String(s.clone()),
        Opaque::Float(f) => plist::Value::Real(*f),
        Opaque::Int(i) => plist::Value::Integer((*i).into()),
        Opaque::UInt(u) => plist::Value::Integer((*u).into()),
        Opaque::Bool(b) => plist::Value::Boolean(*b),
        Opaque::Array(items) => plist::Value::Array(items.iter().map(opaque_to_plist).collect()),
        Opaque::Object(entries) => plist::Value::Dictionary(entries.iter().map(|(k, v)| (k.clone(), opaque_to_plist(v))).collect()),
        Opaque::Null => plist::Value::String(String::new()),
    }
}

fn plist_bytes(value: &plist::Value, xml: bool) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    if xml { plist::to_writer_xml(&mut out, value).ok()?; } else { plist::to_writer_binary(&mut out, value).ok()?; }
    Some(out)
}

// MARK: Into the file

/// `value` (a scene, a chain, anything with chains in it) with its chains readable, the plugins'
/// states written to files in `base/plugin-states`.
pub fn to_file(value: &mut Opaque, base: &Path, names: &Names) {
    match value {
        Opaque::Array(items) => items.iter_mut().for_each(|v| to_file(v, base, names)),
        Opaque::Object(entries) => {
            for (key, nested) in entries.iter_mut() {
                match (key.as_str(), &mut *nested) {
                    ("jsfx", Opaque::Object(jsfx)) if jsfx.iter().any(|(k, _)| k == "path") => jsfx_to_file(jsfx, names),
                    ("clap", Opaque::Object(clap)) if clap.iter().any(|(k, _)| k == "id") => clap_to_file(clap, base, names),
                    ("audioUnit", Opaque::Object(unit)) if unit.iter().any(|(k, _)| k == "_0") => unit_to_file(unit, base),
                    ("jsfxData", Opaque::Str(data)) => {
                        if let Some(file) = b64_decode(data).and_then(|bytes| write_state(base, "JSFX", "jsfxdata", &bytes)) {
                            *nested = file;
                        }
                    }
                    _ => to_file(nested, base, names),
                }
            }
        }
        _ => {}
    }
}

fn jsfx_to_file(jsfx: &mut Vec<(String, Opaque)>, names: &Names) {
    let path = match get_mut(jsfx, "path") {
        Some(Opaque::Str(p)) => p.clone(),
        _ => return,
    };
    let Some(sliders) = take(jsfx, "sliders") else { return };
    let slider_names = names.jsfx_sliders(&path);
    let mut list = pairs(&sliders);
    list.sort_by_key(|(slider, _)| *slider);
    let params = list
        .into_iter()
        .map(|(slider, value)| {
            let mut param = vec![("slider".to_string(), Opaque::Int(slider))];
            if let Some(name) = u32::try_from(slider).ok().and_then(|s| slider_names.get(&s)) {
                param.push(("name".into(), Opaque::Str(name.clone())));
            }
            param.push(("value".into(), value));
            Opaque::Object(param)
        })
        .collect();
    jsfx.push(("params".into(), Opaque::Array(params)));
}

fn clap_to_file(clap: &mut Vec<(String, Opaque)>, base: &Path, names: &Names) {
    let id = match get_mut(clap, "id") {
        Some(Opaque::Str(id)) => id.clone(),
        _ => return,
    };
    let name = match get_mut(clap, "name") {
        Some(Opaque::Str(n)) => n.clone(),
        _ => "CLAP".into(),
    };
    if let Some(values) = take(clap, "params") {
        let known = names.clap.get(&id);
        let mut list = pairs(&values);
        list.sort_by_key(|(param, _)| *param);
        let params = list
            .into_iter()
            .map(|(param, value)| {
                let mut entry = vec![("id".to_string(), Opaque::Int(param))];
                if let Some(label) = u32::try_from(param).ok().and_then(|p| known.and_then(|k| k.get(&p))) {
                    entry.push(("name".into(), Opaque::Str(label.clone())));
                }
                entry.push(("value".into(), value));
                Opaque::Object(entry)
            })
            .collect();
        clap.push(("params".into(), Opaque::Array(params)));
    }
    if let Some(Opaque::Str(state)) = get_mut(clap, "state") {
        if let Some(file) = b64_decode(state).and_then(|bytes| write_state(base, &name, "clapstate", &bytes)) {
            clap.retain(|(k, _)| k != "state");
            clap.push(("state".into(), file));
        }
    }
}

fn unit_to_file(unit: &mut Vec<(String, Opaque)>, base: &Path) {
    let name = unit
        .iter()
        .find(|(k, _)| k == "_0")
        .and_then(|(_, c)| c.get("name"))
        .and_then(|n| if let Opaque::Str(s) = n { Some(s.clone()) } else { None })
        .unwrap_or_else(|| "Audio Unit".into());
    let Some(Opaque::Str(state)) = get_mut(unit, "state").map(|s| &mut *s) else { return };
    let Some(bytes) = b64_decode(state) else { return };
    // The state is a property list; the app's note of the changed parameters comes out of it
    // and stands beside it; the plist is written as XML (an `.aupreset`).
    let (content, params) = match plist::Value::from_reader(std::io::Cursor::new(&bytes)) {
        Ok(plist::Value::Dictionary(mut dict)) => {
            let params = dict.remove(AU_PARAMS_KEY).map(|p| plist_to_opaque(&p));
            (plist_bytes(&plist::Value::Dictionary(dict), true).unwrap_or(bytes), params)
        }
        _ => (bytes, None),
    };
    if let Some(file) = write_state(base, &name, "aupreset", &content) {
        unit.retain(|(k, _)| k != "state");
        unit.push(("state".into(), file));
    }
    if let Some(Opaque::Array(params)) = params {
        if !params.is_empty() {
            unit.push(("params".into(), Opaque::Array(params)));
        }
    }
}

// MARK: Out of the file

/// `value` from a file as the chains decode from it: sliders and values as maps, states as
/// base64 (read from `base/plugin-states`; a missing file: the plugin starts with its defaults).
pub fn from_file(value: &mut Opaque, base: &Path, names: &Names) {
    match value {
        Opaque::Array(items) => items.iter_mut().for_each(|v| from_file(v, base, names)),
        Opaque::Object(entries) => {
            for (key, nested) in entries.iter_mut() {
                match (key.as_str(), &mut *nested) {
                    ("jsfx", Opaque::Object(jsfx)) => {
                        let path = jsfx_path(jsfx);
                        params_to_map(jsfx, "slider", "sliders", &|name| jsfx_slider_by_name(&path, name, names));
                    }
                    ("clap", Opaque::Object(clap)) => {
                        let id = clap.iter().find(|(k, _)| k == "id").and_then(|(_, v)| if let Opaque::Str(s) = v { Some(s.clone()) } else { None }).unwrap_or_default();
                        params_to_map(clap, "id", "params", &|name| clap_param_by_name(&id, name, names));
                        state_from_file(clap, "state", base);
                    }
                    ("audioUnit", Opaque::Object(unit)) => unit_from_file(unit, base),
                    _ => from_file(nested, base, names),
                }
            }
            // a JSFX's own data, beside its kind
            if entries.iter().any(|(k, v)| k == "jsfxData" && is_state_file(v)) {
                state_from_file(entries, "jsfxData", base);
            }
        }
        _ => {}
    }
}

fn jsfx_path(jsfx: &[(String, Opaque)]) -> String {
    jsfx.iter().find(|(k, _)| k == "path").and_then(|(_, v)| if let Opaque::Str(s) = v { Some(s.clone()) } else { None }).unwrap_or_default()
}

fn jsfx_slider_by_name(path: &str, name: &str, names: &Names) -> Option<i64> {
    names.jsfx_sliders(path).into_iter().find(|(_, n)| n == name).map(|(slider, _)| i64::from(slider))
}

fn clap_param_by_name(id: &str, name: &str, names: &Names) -> Option<i64> {
    names.clap.get(id)?.iter().find(|(_, n)| n.as_str() == name).map(|(param, _)| i64::from(*param))
}

/// `{ …, params: [{ <id_key>: n, value: v }] }` → `{ …, <target>: { "n": v } }` (an entry
/// without its number is found by `name`).
fn params_to_map(object: &mut Vec<(String, Opaque)>, id_key: &str, target: &str, by_name: &dyn Fn(&str) -> Option<i64>) {
    if !object.iter().any(|(k, v)| k == "params" && matches!(v, Opaque::Array(_))) {
        return;
    }
    let Some(Opaque::Array(params)) = take(object, "params") else { return };
    let map: Vec<(String, Opaque)> = params
        .into_iter()
        .filter_map(|param| {
            let id = param.get(id_key).and_then(whole).or_else(|| match param.get("name") {
                Some(Opaque::Str(name)) => by_name(name),
                _ => None,
            })?;
            Some((id.to_string(), param.get("value")?.clone()))
        })
        .collect();
    object.retain(|(k, _)| k != target);
    object.push((target.to_string(), Opaque::Object(map)));
}

/// A state given as its file in `plugin-states`: its content as base64 (none if it is gone).
fn state_from_file(object: &mut Vec<(String, Opaque)>, key: &str, base: &Path) {
    let Some(index) = object.iter().position(|(k, v)| k == key && is_state_file(v)) else { return };
    let Opaque::Str(file) = &object[index].1 else { return };
    match std::fs::read(base.join(file)) {
        Ok(bytes) => object[index].1 = Opaque::Str(b64_encode(&bytes)),
        Err(_) => {
            object.remove(index);
        }
    }
}

/// An Audio Unit: its state from its file, the file's `params` put into it (where the app's saved
/// state notes them), as the base64 of a binary property list.
fn unit_from_file(unit: &mut Vec<(String, Opaque)>, base: &Path) {
    let params = take(unit, "params");
    let mut state: Option<Vec<u8>> = match unit.iter().find(|(k, _)| k == "state") {
        Some((_, Opaque::Str(s))) if is_state_file(&Opaque::Str(s.clone())) => std::fs::read(base.join(s)).ok(),
        Some((_, Opaque::Str(s))) => b64_decode(s),
        _ => None,
    };
    if let Some(Opaque::Array(list)) = params {
        if !list.is_empty() {
            let mut dict = match state.as_deref().map(|b| plist::Value::from_reader(std::io::Cursor::new(b))) {
                Some(Ok(plist::Value::Dictionary(d))) => d,
                _ => plist::Dictionary::new(),
            };
            dict.insert(AU_PARAMS_KEY.into(), opaque_to_plist(&Opaque::Array(list)));
            state = plist_bytes(&plist::Value::Dictionary(dict), false);
        }
    } else if let Some(bytes) = &state {
        // a state file is XML; the app reads either
        let _ = bytes;
    }
    unit.retain(|(k, _)| k != "state");
    if let Some(bytes) = state {
        unit.push(("state".into(), Opaque::Str(b64_encode(&bytes))));
    }
}

/// The folder that holds `plugin-states` for a file in `folder` (it, or its parent for a file in
/// `scenes`).
pub fn base_for(folder: &Path) -> &Path {
    if folder.join(STATES_FOLDER).is_dir() {
        return folder;
    }
    folder.parent().filter(|p| p.join(STATES_FOLDER).is_dir()).unwrap_or(folder)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::chain::{ChainPreset, Effect};
    use crate::json;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("mc-readable-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn names_with_jsfx(dir: &Path) -> Names {
        std::fs::write(dir.join("comp.jsfx"), "desc:Comp\nslider1:0<0,1,0.01>Ratio\nslider2:-12<-60,0,1>Threshold (dB)\nslider3:0<0,1,1>-Hidden\n@sample\n").unwrap();
        Names { jsfx_folders: vec![dir.to_path_buf()], clap: BTreeMap::new() }
    }

    #[test]
    fn slider_names_are_read() {
        assert_eq!(slider_declaration("slider2:-12<-60,0,1>Threshold (dB)"), Some((2, "Threshold (dB)".into())));
        assert_eq!(slider_declaration("slider3:0<0,1,1>-Hidden"), Some((3, "Hidden".into())));
        assert_eq!(slider_declaration("slider4:mode=0<0,2,1{A,B}>Mode"), Some((4, "Mode".into())));
        assert_eq!(slider_declaration("@init"), None);
    }

    #[test]
    fn a_chain_goes_to_the_file_and_comes_back() {
        let dir = temp("round");
        let names = names_with_jsfx(&dir);
        let text = r#"{ name: "c", slots: [
            { effect: { jsfx: { path: "comp", sliders: { "2": -9, "1": 0.5 } } }, jsfxData: "AQL/" },
            { effect: { clap: { id: "org.x", name: "X", params: { "7": 0.25 }, state: "AQL/" } } }
        ] }"#;
        let original: Opaque = json::from_str(text).unwrap();
        let mut file = original.clone();
        to_file(&mut file, &dir, &names);
        let shown = json::to_string(&file).unwrap();
        assert!(shown.contains("Threshold (dB)") && shown.contains("\"slider\": 1"), "{shown}");
        assert!(!shown.contains("sliders") && shown.contains("plugin-states/JSFX-") && shown.contains(".clapstate"), "{shown}");
        let mut back = file;
        from_file(&mut back, &dir, &names);
        let chain: ChainPreset = back.decode().unwrap();
        assert!(matches!(&chain.slots[0].effect, Effect::Jsfx { sliders, .. } if sliders[&2] == -9.0 && sliders[&1] == 0.5));
        assert!(matches!(&chain.slots[1].effect, Effect::Clap { params, state, .. } if params[&7] == 0.25 && state.as_deref() == Some(&[1u8, 2, 255][..])));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_value_changed_by_name_counts() {
        let dir = temp("byname");
        let names = names_with_jsfx(&dir);
        let mut file: Opaque = json::from_str(r#"{ effect: { jsfx: { path: "comp", params: [{ name: "Threshold (dB)", value: -30 }] } } }"#).unwrap();
        from_file(&mut file, &dir, &names);
        let slot: crate::chain::Slot = file.decode().unwrap();
        assert!(matches!(&slot.effect, Effect::Jsfx { sliders, .. } if sliders[&2] == -30.0));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_audio_unit_state_is_an_xml_preset_with_its_parameters_beside() {
        let dir = temp("au");
        // a binary property list as the app saves it, with its note of the changed parameters
        let mut dict = plist::Dictionary::new();
        dict.insert("version".into(), plist::Value::Integer(0.into()));
        let mut param = plist::Dictionary::new();
        param.insert("id".into(), plist::Value::String("gain".into()));
        param.insert("name".into(), plist::Value::String("Gain".into()));
        param.insert("value".into(), plist::Value::Real(-3.0));
        dict.insert(AU_PARAMS_KEY.into(), plist::Value::Array(vec![plist::Value::Dictionary(param)]));
        let binary = plist_bytes(&plist::Value::Dictionary(dict), false).unwrap();
        let text = format!(r#"{{ effect: {{ audioUnit: {{ _0: {{ type: 1, subtype: 2, manufacturer: 3, name: "Luft/ikus", manufacturerName: "M" }}, state: "{}" }} }} }}"#, b64_encode(&binary));
        let mut file: Opaque = json::from_str(&text).unwrap();
        to_file(&mut file, &dir, &Names::default());
        let shown = json::to_string(&file).unwrap();
        assert!(shown.contains("plugin-states/Luft-ikus-") && shown.contains(".aupreset") && shown.contains("\"Gain\""), "{shown}");
        let preset = std::fs::read_dir(dir.join(STATES_FOLDER)).unwrap().next().unwrap().unwrap().path();
        let xml = std::fs::read_to_string(&preset).unwrap();
        assert!(xml.starts_with("<?xml") && !xml.contains(AU_PARAMS_KEY), "{xml}");
        // and back: the app's state with its note again
        from_file(&mut file, &dir, &Names::default());
        let slot: crate::chain::Slot = file.decode().unwrap();
        let Effect::AudioUnit { state: Some(state), .. } = &slot.effect else { panic!("state") };
        let plist::Value::Dictionary(back) = plist::Value::from_reader(std::io::Cursor::new(state)).unwrap() else { panic!("dict") };
        assert!(back.contains_key(AU_PARAMS_KEY) && back.contains_key("version"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn usual_chains_pass_unchanged_and_missing_states_go() {
        let dir = temp("usual");
        let text = r#"{ effect: { jsfx: { path: "/a", sliders: { "0": 1 } } }, jsfxData: "plugin-states/gone.jsfxdata" }"#;
        let mut value: Opaque = json::from_str(text).unwrap();
        from_file(&mut value, &dir, &Names::default());
        let shown = json::to_string(&value).unwrap();
        assert!(!shown.contains("jsfxData") && shown.contains("sliders"), "{shown}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
