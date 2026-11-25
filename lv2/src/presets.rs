//! LV2 presets: the ones that come with a plugin, and your own – saved as preset bundles in
//! `~/.lv2` (the usual place; Ardour, Carla and other hosts find them there too). Presets
//! hold control values; plugin state beyond them isn't applied.

use crate::{ffi, owned_string, string, World};
use std::ffi::{c_char, c_void, CString};
use std::path::PathBuf;

const PRESET: &str = "http://lv2plug.in/ns/ext/presets#Preset";
const LABEL: &str = "http://www.w3.org/2000/01/rdf-schema#label";

#[derive(Clone, Debug, PartialEq)]
pub struct Preset {
    pub uri: String,
    pub label: String,
    /// Yours (in `~/.lv2`, can be replaced and deleted).
    pub user: bool,
}

/// Your presets' folder.
fn user_folder() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default().join(".lv2")
}

unsafe extern "C" fn collect(symbol: *const c_char, user: *mut c_void, value: *const c_void, size: u32, value_type: u32) {
    let (values, types) = &mut *(user as *mut (Vec<(String, f32)>, [u32; 4]));
    let [float, double, int, long] = *types;
    let v = match (value_type, size) {
        (t, 4) if t == float => *(value as *const f32),
        (t, 8) if t == double => *(value as *const f64) as f32,
        (t, 4) if t == int => *(value as *const i32) as f32,
        (t, 8) if t == long => *(value as *const i64) as f32,
        _ => return,
    };
    values.push((string(symbol), v));
}

/// A name usable in a file name.
fn file_safe(text: &str) -> String {
    text.chars().map(|c| if c.is_alphanumeric() || c == '-' { c } else { '_' }).collect()
}

fn ttl_string(text: &str) -> String {
    text.replace('\\', "\\\\").replace('"', "\\\"").replace('\n', " ")
}

impl World {
    fn uri_node(&self, uri: &str) -> *mut ffi::LilvNode {
        let c = CString::new(uri).unwrap_or_default();
        unsafe { ffi::lilv_new_uri(self.0.world, c.as_ptr()) }
    }

    /// The presets of a plugin, sorted: the ones that came with it, then yours.
    pub fn presets(&self, plugin_uri: &str) -> Vec<Preset> {
        unsafe {
            let Some(plugin) = self.find(plugin_uri) else { return Vec::new() };
            let kind = self.uri_node(PRESET);
            let label = self.uri_node(LABEL);
            let related = ffi::lilv_plugin_get_related(plugin, kind);
            let home = format!("file://{}", user_folder().display());
            let mut presets = Vec::new();
            if !related.is_null() {
                let mut i = ffi::lilv_nodes_begin(related);
                while !ffi::lilv_nodes_is_end(related, i) {
                    let node = ffi::lilv_nodes_get(related, i);
                    ffi::lilv_world_load_resource(self.0.world, node);
                    let uri = string(ffi::lilv_node_as_uri(node));
                    let name = owned_string(ffi::lilv_world_get(self.0.world, node, label, std::ptr::null()));
                    let fallback = uri.rsplit(['/', '#']).next().unwrap_or(&uri).to_string();
                    presets.push(Preset { user: uri.starts_with(&home), label: if name.is_empty() { fallback } else { name }, uri });
                    i = ffi::lilv_nodes_next(related, i);
                }
                ffi::lilv_nodes_free(related);
            }
            ffi::lilv_node_free(kind);
            ffi::lilv_node_free(label);
            presets.sort_by_key(|a| (a.user, a.label.to_lowercase()));
            presets.dedup_by(|a, b| a.uri == b.uri);
            presets
        }
    }

    /// A preset's control values (by port symbol).
    pub fn preset_values(&self, preset_uri: &str) -> Vec<(String, f32)> {
        unsafe {
            let node = self.uri_node(preset_uri);
            ffi::lilv_world_load_resource(self.0.world, node);
            let mut map = ffi::LV2_URID_Map { handle: &*self.0.urids as *const crate::Urids as *mut c_void, map: crate::urid_map };
            let state = ffi::lilv_state_new_from_world(self.0.world, &mut map, node);
            ffi::lilv_node_free(node);
            if state.is_null() {
                return Vec::new();
            }
            let atom = |t: &str| self.0.urids.map(&format!("http://lv2plug.in/ns/ext/atom#{t}"));
            let mut out: (Vec<(String, f32)>, [u32; 4]) = (Vec::new(), [atom("Float"), atom("Double"), atom("Int"), atom("Long")]);
            ffi::lilv_state_emit_port_values(state, collect, &mut out as *mut _ as *mut c_void);
            ffi::lilv_state_free(state);
            out.0
        }
    }

    /// Saves control values as your preset of a plugin (replacing one with the same name);
    /// returns its URI.
    pub fn save_preset(&self, plugin_uri: &str, plugin_name: &str, label: &str, values: &[(String, f32)]) -> Result<String, String> {
        let bundle = user_folder().join(format!("{}_{}.preset.lv2", file_safe(plugin_name), file_safe(label)));
        std::fs::create_dir_all(&bundle).map_err(|e| e.to_string())?;
        let prefixes = "@prefix lv2: <http://lv2plug.in/ns/lv2core#> .\n@prefix pset: <http://lv2plug.in/ns/ext/presets#> .\n@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\n\n";
        let ports: Vec<String> = values.iter().map(|(symbol, value)| format!("\tlv2:port [\n\t\tlv2:symbol \"{}\" ;\n\t\tpset:value {value:?}\n\t]", ttl_string(symbol))).collect();
        let preset = format!(
            "{prefixes}<preset.ttl>\n\ta pset:Preset ;\n\tlv2:appliesTo <{plugin_uri}> ;\n\trdfs:label \"{}\" ;\n{} .\n",
            ttl_string(label),
            ports.join(" ;\n")
        );
        let manifest = format!("{prefixes}<preset.ttl>\n\ta pset:Preset ;\n\tlv2:appliesTo <{plugin_uri}> ;\n\trdfs:seeAlso <preset.ttl> .\n");
        std::fs::write(bundle.join("preset.ttl"), preset).map_err(|e| e.to_string())?;
        std::fs::write(bundle.join("manifest.ttl"), manifest).map_err(|e| e.to_string())?;
        unsafe {
            let path = CString::new(format!("{}/", bundle.display())).unwrap_or_default();
            let node = ffi::lilv_new_file_uri(self.0.world, std::ptr::null(), path.as_ptr());
            ffi::lilv_world_unload_bundle(self.0.world, node);
            ffi::lilv_world_load_bundle(self.0.world, node);
            ffi::lilv_node_free(node);
        }
        Ok(format!("file://{}/preset.ttl", bundle.display()))
    }

    /// Deletes one of your presets (its bundle).
    pub fn delete_preset(&self, preset: &Preset) -> Result<(), String> {
        if !preset.user {
            return Err("Only your own presets can be deleted.".into());
        }
        let path = preset.uri.strip_prefix("file://").ok_or("Not a preset file.")?;
        let bundle = std::path::Path::new(path).parent().ok_or("Not a preset bundle.")?;
        unsafe {
            let node = self.uri_node(&preset.uri);
            ffi::lilv_world_unload_resource(self.0.world, node);
            ffi::lilv_node_free(node);
            let dir = CString::new(format!("{}/", bundle.display())).unwrap_or_default();
            let bundle_node = ffi::lilv_new_file_uri(self.0.world, std::ptr::null(), dir.as_ptr());
            ffi::lilv_world_unload_bundle(self.0.world, bundle_node);
            ffi::lilv_node_free(bundle_node);
        }
        std::fs::remove_dir_all(bundle).map_err(|e| e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn factory_presets_and_your_own() {
        let world = World::load();
        let uri = "http://distrho.sf.net/plugins/3BandEQ";
        if world.effects().iter().all(|d| d.uri != uri) {
            eprintln!("3 Band EQ not installed – skipped");
            return;
        }
        let factory = world.presets(uri);
        assert!(!factory.is_empty() && factory.iter().all(|p| !p.user), "{factory:?}");
        let values = world.preset_values(&factory[0].uri);
        assert!(values.iter().any(|(s, _)| s == "low"), "{values:?}");

        let home = std::env::temp_dir().join(format!("lv2-presets-{}", std::process::id()));
        std::env::set_var("HOME", &home);
        let saved = world.save_preset(uri, "3 Band EQ", "My \"Mix\"", &[("low".into(), -6.5), ("mid".into(), 2.0)]).unwrap();
        let presets = world.presets(uri);
        let mine = presets.iter().find(|p| p.uri == saved).expect("saved preset listed");
        assert!(mine.user);
        assert_eq!(mine.label, "My \"Mix\"");
        let mut back = world.preset_values(&saved);
        back.sort_by(|a, b| a.0.cmp(&b.0));
        assert_eq!(back, vec![("low".to_string(), -6.5), ("mid".to_string(), 2.0)]);
        world.delete_preset(mine).unwrap();
        assert!(world.presets(uri).iter().all(|p| p.uri != saved));
        let _ = std::fs::remove_dir_all(home);
    }
}
