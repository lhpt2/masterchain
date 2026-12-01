//! Effect chains as the macOS app writes them readable (`ReadableChains` there) – in scenes and
//! its current state – turned back into the form the chains decode from, so this side reads
//! them too:
//!
//! - a JSFX's `params: [{ slider: 3, name: "…", value: -12 }]` → `sliders: { "3": -12 }`;
//! - a CLAP effect's `params: [{ id: 7, name: "…", value: 0.25 }]` → `params: { "7": 0.25 }`;
//! - a plugin's state or JSFX data in a file of `plugin-states` (`state:
//!   "plugin-states/X-3f9a2c41.clapstate"`) → its content (base64), read from `base`, the folder
//!   that holds `plugin-states`; a file that isn't there → no state (the plugin's defaults);
//! - an Audio Unit's `params` (its changed parameters) are left out: the state has them.
//!
//! Chains in the usual form pass unchanged.

use crate::json::Opaque;
use base64::Engine;
use std::path::Path;

/// The folder of the state files, beside the settings.
pub const STATES_FOLDER: &str = "plugin-states";

/// `value` (a scene, a file's settings – anything with chains in it) with its readable chains
/// in the usual form.
pub fn from_file(value: &mut Opaque, base: &Path) {
    match value {
        Opaque::Array(items) => items.iter_mut().for_each(|v| from_file(v, base)),
        Opaque::Object(entries) => {
            for (key, nested) in entries.iter_mut() {
                match key.as_str() {
                    "jsfx" => params_to_map(nested, "slider", "sliders"),
                    "clap" => {
                        params_to_map(nested, "id", "params");
                        state_from_file(nested, "state", base);
                    }
                    "audioUnit" => {
                        if let Opaque::Object(unit) = nested {
                            unit.retain(|(k, _)| k != "params");
                        }
                        state_from_file(nested, "state", base);
                    }
                    _ => from_file(nested, base),
                }
            }
            // a JSFX's own data, beside its kind
            if entries.iter().any(|(k, v)| k == "jsfxData" && is_state_file(v)) {
                let mut object = Opaque::Object(std::mem::take(entries));
                state_from_file(&mut object, "jsfxData", base);
                if let Opaque::Object(back) = object {
                    *entries = back;
                }
            }
        }
        _ => {}
    }
}

fn is_state_file(value: &Opaque) -> bool {
    matches!(value, Opaque::Str(s) if s.starts_with(&format!("{STATES_FOLDER}/")))
}

/// `{ …, params: [{ <id_key>: n, value: v }] }` → `{ …, <target>: { "n": v } }`.
fn params_to_map(value: &mut Opaque, id_key: &str, target: &str) {
    let Opaque::Object(entries) = value else { return };
    let Some(index) = entries.iter().position(|(k, v)| k == "params" && matches!(v, Opaque::Array(_))) else { return };
    let (_, Opaque::Array(params)) = entries.remove(index) else { return };
    let map: Vec<(String, Opaque)> = params
        .into_iter()
        .filter_map(|param| {
            let id = match param.get(id_key)? {
                Opaque::Int(i) => i.to_string(),
                Opaque::UInt(u) => u.to_string(),
                Opaque::Float(f) => (*f as i64).to_string(),
                _ => return None,
            };
            Some((id, param.get("value")?.clone()))
        })
        .collect();
    entries.retain(|(k, _)| k != target);
    entries.push((target.to_string(), Opaque::Object(map)));
}

/// A state given as its file in `plugin-states`: its content as base64 (none if it is gone).
fn state_from_file(value: &mut Opaque, key: &str, base: &Path) {
    let Opaque::Object(entries) = value else { return };
    let Some(index) = entries.iter().position(|(k, v)| k == key && is_state_file(v)) else { return };
    let Opaque::Str(file) = &entries[index].1 else { return };
    match std::fs::read(base.join(file)) {
        Ok(bytes) => entries[index].1 = Opaque::Str(base64::engine::general_purpose::STANDARD.encode(bytes)),
        Err(_) => {
            entries.remove(index);
        }
    }
}

/// The folder that holds `plugin-states` for a file in `folder` (it, or its parent for a file
/// in `scenes`).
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

    #[test]
    fn readable_chains_decode() {
        let dir = std::env::temp_dir().join(format!("mc-readable-{}", std::process::id()));
        std::fs::create_dir_all(dir.join(STATES_FOLDER)).unwrap();
        std::fs::write(dir.join("plugin-states/X-1.clapstate"), [1u8, 2, 255]).unwrap();
        let text = r#"{ name: "c", slots: [
            { effect: { jsfx: { path: "/fx/comp", params: [{ slider: 2, name: "Threshold", value: -12 }] } }, jsfxData: "plugin-states/gone.jsfxdata" },
            { effect: { clap: { id: "org.x", name: "X", params: [{ id: 7, name: "Drive", value: 0.25 }], state: "plugin-states/X-1.clapstate" } } },
            { effect: { audioUnit: { _0: { type: 1, subtype: 2, manufacturer: 3, name: "U", manufacturerName: "M" }, params: [{ id: "g", value: 1 }] } } }
        ] }"#;
        let mut value: Opaque = json::from_str(text).unwrap();
        from_file(&mut value, &dir);
        let chain: ChainPreset = value.decode().unwrap();
        assert!(matches!(&chain.slots[0].effect, Effect::Jsfx { sliders, .. } if sliders[&2] == -12.0));
        assert!(matches!(&chain.slots[1].effect, Effect::Clap { params, state, .. }
            if params[&7] == 0.25 && state.as_deref() == Some(&[1u8, 2, 255][..])));
        assert!(matches!(&chain.slots[2].effect, Effect::AudioUnit { state: None, .. }));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn usual_chains_unchanged() {
        let text = r#"{ effect: { jsfx: { path: "/a", sliders: { "0": 1 } } } }"#;
        let mut value: Opaque = json::from_str(text).unwrap();
        let before = json::to_string(&value).unwrap();
        from_file(&mut value, Path::new("/nonexistent"));
        assert_eq!(json::to_string(&value).unwrap(), before);
    }
}
