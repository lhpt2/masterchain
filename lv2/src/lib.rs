//! LV2 effects through lilv: finding the installed plugins and running them as stereo effects.
//!
//! A [`World`] knows the installed plugins (loading it reads all their descriptions, so it is
//! made once). A [`Plugin`] is loaded on the main thread and then shared with the audio thread:
//! control values go through atomics and reach the plugin at the start of the next block.
//! Mono plugins run as two instances (left, right). Plugin windows (LV2 UIs) aren't shown; the
//! controls are offered as sliders.

use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

mod presets;
mod toolkit;
mod ui;
pub use toolkit::ToolkitUi;
pub use presets::Preset;
pub use ui::{PluginUi, UiInfo, UiKind};

#[allow(non_camel_case_types, dead_code)]
mod ffi {
    use std::ffi::{c_char, c_void};

    pub enum LilvWorld {}
    pub enum LilvPlugin {}
    pub enum LilvPort {}
    pub enum LilvNode {}
    pub enum LilvPluginClass {}
    pub enum LilvScalePoint {}
    pub type LilvIter = c_void;
    pub type LilvPlugins = c_void;
    pub type LilvNodes = c_void;
    pub type LilvScalePoints = c_void;
    pub type LilvUIs = c_void;
    pub enum LilvUI {}

    #[repr(C)]
    pub struct LV2_Descriptor {
        pub uri: *const c_char,
        pub instantiate: *const c_void,
        pub connect_port: Option<unsafe extern "C" fn(*mut c_void, u32, *mut c_void)>,
        pub activate: Option<unsafe extern "C" fn(*mut c_void)>,
        pub run: Option<unsafe extern "C" fn(*mut c_void, u32)>,
        pub deactivate: Option<unsafe extern "C" fn(*mut c_void)>,
        pub cleanup: *const c_void,
        pub extension_data: *const c_void,
    }

    #[repr(C)]
    pub struct LilvInstance {
        pub descriptor: *const LV2_Descriptor,
        pub handle: *mut c_void,
        pub pimpl: *mut c_void,
    }

    #[repr(C)]
    pub struct LV2_Feature {
        pub uri: *const c_char,
        pub data: *mut c_void,
    }

    #[repr(C)]
    pub struct LV2_URID_Map {
        pub handle: *mut c_void,
        pub map: unsafe extern "C" fn(*mut c_void, *const c_char) -> u32,
    }

    #[repr(C)]
    pub struct LV2_URID_Unmap {
        pub handle: *mut c_void,
        pub unmap: unsafe extern "C" fn(*mut c_void, u32) -> *const c_char,
    }

    #[repr(C)]
    pub struct LV2_Options_Option {
        pub context: u32,
        pub subject: u32,
        pub key: u32,
        pub size: u32,
        pub value_type: u32,
        pub value: *const c_void,
    }

    #[link(name = "lilv-0")]
    extern "C" {
        pub fn lilv_world_new() -> *mut LilvWorld;
        pub fn lilv_world_free(world: *mut LilvWorld);
        pub fn lilv_world_load_all(world: *mut LilvWorld);
        pub fn lilv_world_get_all_plugins(world: *const LilvWorld) -> *const LilvPlugins;
        pub fn lilv_plugins_begin(c: *const LilvPlugins) -> *mut LilvIter;
        pub fn lilv_plugins_get(c: *const LilvPlugins, i: *mut LilvIter) -> *const LilvPlugin;
        pub fn lilv_plugins_next(c: *const LilvPlugins, i: *mut LilvIter) -> *mut LilvIter;
        pub fn lilv_plugins_is_end(c: *const LilvPlugins, i: *mut LilvIter) -> bool;
        pub fn lilv_plugins_get_by_uri(c: *const LilvPlugins, uri: *const LilvNode) -> *const LilvPlugin;
        pub fn lilv_new_uri(world: *mut LilvWorld, uri: *const c_char) -> *mut LilvNode;
        pub fn lilv_node_free(node: *mut LilvNode);
        pub fn lilv_node_as_uri(node: *const LilvNode) -> *const c_char;
        pub fn lilv_node_as_string(node: *const LilvNode) -> *const c_char;
        pub fn lilv_node_as_float(node: *const LilvNode) -> f32;
        pub fn lilv_plugin_get_uri(p: *const LilvPlugin) -> *const LilvNode;
        pub fn lilv_plugin_get_name(p: *const LilvPlugin) -> *mut LilvNode;
        pub fn lilv_plugin_get_class(p: *const LilvPlugin) -> *const LilvPluginClass;
        pub fn lilv_plugin_class_get_label(c: *const LilvPluginClass) -> *const LilvNode;
        pub fn lilv_plugin_get_author_name(p: *const LilvPlugin) -> *mut LilvNode;
        pub fn lilv_plugin_get_num_ports(p: *const LilvPlugin) -> u32;
        pub fn lilv_plugin_get_port_by_index(p: *const LilvPlugin, index: u32) -> *const LilvPort;
        pub fn lilv_plugin_get_port_ranges_float(p: *const LilvPlugin, min: *mut f32, max: *mut f32, def: *mut f32);
        pub fn lilv_plugin_get_required_features(p: *const LilvPlugin) -> *mut LilvNodes;
        pub fn lilv_nodes_begin(c: *const LilvNodes) -> *mut LilvIter;
        pub fn lilv_nodes_get(c: *const LilvNodes, i: *mut LilvIter) -> *const LilvNode;
        pub fn lilv_nodes_next(c: *const LilvNodes, i: *mut LilvIter) -> *mut LilvIter;
        pub fn lilv_nodes_is_end(c: *const LilvNodes, i: *mut LilvIter) -> bool;
        pub fn lilv_nodes_free(c: *mut LilvNodes);
        pub fn lilv_port_is_a(p: *const LilvPlugin, port: *const LilvPort, class: *const LilvNode) -> bool;
        pub fn lilv_port_has_property(p: *const LilvPlugin, port: *const LilvPort, property: *const LilvNode) -> bool;
        pub fn lilv_port_get_symbol(p: *const LilvPlugin, port: *const LilvPort) -> *const LilvNode;
        pub fn lilv_port_get_name(p: *const LilvPlugin, port: *const LilvPort) -> *mut LilvNode;
        pub fn lilv_port_get_scale_points(p: *const LilvPlugin, port: *const LilvPort) -> *mut LilvScalePoints;
        pub fn lilv_scale_points_begin(c: *const LilvScalePoints) -> *mut LilvIter;
        pub fn lilv_scale_points_get(c: *const LilvScalePoints, i: *mut LilvIter) -> *const LilvScalePoint;
        pub fn lilv_scale_points_next(c: *const LilvScalePoints, i: *mut LilvIter) -> *mut LilvIter;
        pub fn lilv_scale_points_is_end(c: *const LilvScalePoints, i: *mut LilvIter) -> bool;
        pub fn lilv_scale_points_free(c: *mut LilvScalePoints);
        pub fn lilv_scale_point_get_label(p: *const LilvScalePoint) -> *const LilvNode;
        pub fn lilv_scale_point_get_value(p: *const LilvScalePoint) -> *const LilvNode;
        pub fn lilv_plugin_instantiate(p: *const LilvPlugin, rate: f64, features: *const *const LV2_Feature) -> *mut LilvInstance;
        pub fn lilv_instance_free(instance: *mut LilvInstance);
        pub fn lilv_free(ptr: *mut c_void);
        pub fn lilv_world_find_nodes(world: *mut LilvWorld, s: *const LilvNode, p: *const LilvNode, o: *const LilvNode) -> *mut LilvNodes;
        pub fn lilv_plugin_get_related(p: *const LilvPlugin, kind: *const LilvNode) -> *mut LilvNodes;
        pub fn lilv_world_load_resource(world: *mut LilvWorld, resource: *const LilvNode) -> i32;
        pub fn lilv_world_unload_resource(world: *mut LilvWorld, resource: *const LilvNode) -> i32;
        pub fn lilv_world_load_bundle(world: *mut LilvWorld, bundle: *const LilvNode);
        pub fn lilv_world_unload_bundle(world: *mut LilvWorld, bundle: *const LilvNode) -> i32;
        pub fn lilv_world_get(world: *mut LilvWorld, s: *const LilvNode, p: *const LilvNode, o: *const LilvNode) -> *mut LilvNode;
        pub fn lilv_new_file_uri(world: *mut LilvWorld, host: *const c_char, path: *const c_char) -> *mut LilvNode;
        pub fn lilv_state_new_from_world(world: *mut LilvWorld, map: *mut LV2_URID_Map, node: *const LilvNode) -> *mut c_void;
        pub fn lilv_state_emit_port_values(
            state: *const c_void,
            set: unsafe extern "C" fn(*const c_char, *mut c_void, *const c_void, u32, u32),
            user: *mut c_void,
        );
        pub fn lilv_state_free(state: *mut c_void);
        pub fn lilv_file_uri_parse(uri: *const c_char, hostname: *mut *mut c_char) -> *mut c_char;
        pub fn lilv_plugin_get_uis(p: *const LilvPlugin) -> *mut LilvUIs;
        pub fn lilv_uis_free(c: *mut LilvUIs);
        pub fn lilv_uis_begin(c: *const LilvUIs) -> *mut LilvIter;
        pub fn lilv_uis_get(c: *const LilvUIs, i: *mut LilvIter) -> *const LilvUI;
        pub fn lilv_uis_next(c: *const LilvUIs, i: *mut LilvIter) -> *mut LilvIter;
        pub fn lilv_uis_is_end(c: *const LilvUIs, i: *mut LilvIter) -> bool;
        pub fn lilv_ui_get_uri(ui: *const LilvUI) -> *const LilvNode;
        pub fn lilv_ui_is_a(ui: *const LilvUI, class: *const LilvNode) -> bool;
        pub fn lilv_ui_get_bundle_uri(ui: *const LilvUI) -> *const LilvNode;
        pub fn lilv_ui_get_binary_uri(ui: *const LilvUI) -> *const LilvNode;
    }
}

const URID_MAP: &str = "http://lv2plug.in/ns/ext/urid#map";
const URID_UNMAP: &str = "http://lv2plug.in/ns/ext/urid#unmap";
const OPTIONS: &str = "http://lv2plug.in/ns/ext/options#options";
const BOUNDED_BLOCK: &str = "http://lv2plug.in/ns/ext/buf-size#boundedBlockLength";
const FIXED_BLOCK: &str = "http://lv2plug.in/ns/ext/buf-size#fixedBlockLength";
const POWER_OF_2_BLOCK: &str = "http://lv2plug.in/ns/ext/buf-size#powerOf2BlockLength";
const IS_LIVE: &str = "http://lv2plug.in/ns/lv2core#isLive";
const HARD_RT: &str = "http://lv2plug.in/ns/lv2core#hardRTCapable";
const IN_PLACE_BROKEN: &str = "http://lv2plug.in/ns/lv2core#inPlaceBroken";
/// Features plugins may require that we provide (or that need nothing from the host).
const SUPPORTED: &[&str] = &[URID_MAP, URID_UNMAP, OPTIONS, BOUNDED_BLOCK, FIXED_BLOCK, POWER_OF_2_BLOCK, IS_LIVE, HARD_RT, IN_PLACE_BROKEN];

fn string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
    }
}

/// Takes and frees a node lilv handed over.
unsafe fn owned_string(node: *mut ffi::LilvNode) -> String {
    if node.is_null() {
        return String::new();
    }
    let text = string(ffi::lilv_node_as_string(node));
    ffi::lilv_node_free(node);
    text
}

/// URIDs: URI ↔ number, shared by all plugins of a world (any thread).
#[derive(Default)]
struct Urids {
    map: Mutex<(HashMap<String, u32>, Vec<CString>)>,
}

impl Urids {
    fn map(&self, uri: &str) -> u32 {
        let mut guard = self.map.lock().unwrap();
        let (ids, names) = &mut *guard;
        if let Some(&id) = ids.get(uri) {
            return id;
        }
        names.push(CString::new(uri).unwrap_or_default());
        let id = names.len() as u32;
        ids.insert(uri.to_string(), id);
        id
    }
}

unsafe extern "C" fn urid_map(handle: *mut c_void, uri: *const c_char) -> u32 {
    if handle.is_null() || uri.is_null() {
        return 0;
    }
    (*(handle as *const Urids)).map(&string(uri))
}

unsafe extern "C" fn urid_unmap(handle: *mut c_void, urid: u32) -> *const c_char {
    let urids = &*(handle as *const Urids);
    let guard = urids.map.lock().unwrap();
    guard.1.get(urid.wrapping_sub(1) as usize).map_or(std::ptr::null(), |s| s.as_ptr())
}

struct WorldInner {
    world: *mut ffi::LilvWorld,
    urids: Box<Urids>,
    nodes: HashMap<&'static str, *mut ffi::LilvNode>,
}

unsafe impl Send for WorldInner {}
unsafe impl Sync for WorldInner {}

impl Drop for WorldInner {
    fn drop(&mut self) {
        unsafe {
            for node in self.nodes.values() {
                ffi::lilv_node_free(*node);
            }
            ffi::lilv_world_free(self.world);
        }
    }
}

/// The installed LV2 plugins. Not for use from several threads at once (keep it in a mutex).
#[derive(Clone)]
pub struct World(Arc<WorldInner>);

/// A plugin as listed in the browser.
#[derive(Clone, Debug, PartialEq)]
pub struct Description {
    pub uri: String,
    pub name: String,
    pub class: String,
    pub author: String,
    pub audio_inputs: usize,
    pub audio_outputs: usize,
}

/// A control (input control port).
#[derive(Clone, Debug, PartialEq)]
pub struct Control {
    pub port: u32,
    pub symbol: String,
    pub name: String,
    pub min: f32,
    pub max: f32,
    pub default: f32,
    pub toggled: bool,
    pub integer: bool,
    pub logarithmic: bool,
    /// Named values (enumerations, scale points).
    pub choices: Vec<(f32, String)>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum PortKind {
    AudioIn,
    AudioOut,
    ControlIn,
    ControlOut,
    AtomIn,
    AtomOut,
    Other,
}

const CLASSES: &[(&str, &str)] = &[
    ("audio", "http://lv2plug.in/ns/lv2core#AudioPort"),
    ("control", "http://lv2plug.in/ns/lv2core#ControlPort"),
    ("input", "http://lv2plug.in/ns/lv2core#InputPort"),
    ("output", "http://lv2plug.in/ns/lv2core#OutputPort"),
    ("atom", "http://lv2plug.in/ns/ext/atom#AtomPort"),
    ("toggled", "http://lv2plug.in/ns/lv2core#toggled"),
    ("integer", "http://lv2plug.in/ns/lv2core#integer"),
    ("enumeration", "http://lv2plug.in/ns/lv2core#enumeration"),
    ("logarithmic", "http://lv2plug.in/ns/ext/port-props#logarithmic"),
    ("connectionOptional", "http://lv2plug.in/ns/lv2core#connectionOptional"),
];

impl World {
    /// Reads the descriptions of all installed plugins (LV2_PATH or the usual folders).
    pub fn load() -> Self {
        unsafe {
            let world = ffi::lilv_world_new();
            ffi::lilv_world_load_all(world);
            let nodes = CLASSES
                .iter()
                .map(|(name, uri)| {
                    let c = CString::new(*uri).unwrap();
                    (*name, ffi::lilv_new_uri(world, c.as_ptr()))
                })
                .collect();
            World(Arc::new(WorldInner { world, urids: Box::default(), nodes }))
        }
    }

    fn node(&self, name: &str) -> *const ffi::LilvNode {
        self.0.nodes[name]
    }

    unsafe fn port_kind(&self, plugin: *const ffi::LilvPlugin, port: *const ffi::LilvPort) -> PortKind {
        let is = |name| ffi::lilv_port_is_a(plugin, port, self.node(name));
        let input = is("input");
        match (is("audio"), is("control"), is("atom")) {
            (true, _, _) => if input { PortKind::AudioIn } else { PortKind::AudioOut },
            (_, true, _) => if input { PortKind::ControlIn } else { PortKind::ControlOut },
            (_, _, true) => if input { PortKind::AtomIn } else { PortKind::AtomOut },
            _ => PortKind::Other,
        }
    }

    unsafe fn plugins(&self) -> Vec<*const ffi::LilvPlugin> {
        let all = ffi::lilv_world_get_all_plugins(self.0.world);
        let mut result = Vec::new();
        let mut i = ffi::lilv_plugins_begin(all);
        while !ffi::lilv_plugins_is_end(all, i) {
            result.push(ffi::lilv_plugins_get(all, i));
            i = ffi::lilv_plugins_next(all, i);
        }
        result
    }

    unsafe fn find(&self, uri: &str) -> Option<*const ffi::LilvPlugin> {
        let c = CString::new(uri).ok()?;
        let node = ffi::lilv_new_uri(self.0.world, c.as_ptr());
        let plugin = ffi::lilv_plugins_get_by_uri(ffi::lilv_world_get_all_plugins(self.0.world), node);
        ffi::lilv_node_free(node);
        (!plugin.is_null()).then_some(plugin)
    }

    /// Effects: plugins with audio in and out.
    pub fn effects(&self) -> Vec<Description> {
        unsafe {
            let mut list: Vec<Description> = self
                .plugins()
                .into_iter()
                .filter_map(|p| {
                    let kinds: Vec<PortKind> = (0..ffi::lilv_plugin_get_num_ports(p)).map(|i| self.port_kind(p, ffi::lilv_plugin_get_port_by_index(p, i))).collect();
                    let inputs = kinds.iter().filter(|k| **k == PortKind::AudioIn).count();
                    let outputs = kinds.iter().filter(|k| **k == PortKind::AudioOut).count();
                    if inputs == 0 || outputs == 0 {
                        return None;
                    }
                    let class = ffi::lilv_plugin_get_class(p);
                    Some(Description {
                        uri: string(ffi::lilv_node_as_uri(ffi::lilv_plugin_get_uri(p))),
                        name: owned_string(ffi::lilv_plugin_get_name(p)),
                        class: if class.is_null() { String::new() } else { string(ffi::lilv_node_as_string(ffi::lilv_plugin_class_get_label(class))) },
                        author: owned_string(ffi::lilv_plugin_get_author_name(p)),
                        audio_inputs: inputs,
                        audio_outputs: outputs,
                    })
                })
                .collect();
            list.sort_by_key(|d| d.name.to_lowercase());
            list
        }
    }

    /// Loads a plugin and sets the given control values (by symbol).
    pub fn instantiate(&self, uri: &str, sample_rate: f64, block_size: usize, values: &[(String, f32)]) -> Result<Plugin, String> {
        unsafe { self.instantiate_inner(uri, sample_rate, block_size.max(16), values) }
    }

    unsafe fn instantiate_inner(&self, uri: &str, sample_rate: f64, block_size: usize, values: &[(String, f32)]) -> Result<Plugin, String> {
        let plugin = self.find(uri).ok_or_else(|| format!("The LV2 plugin {uri} isn't installed."))?;
        let name = owned_string(ffi::lilv_plugin_get_name(plugin));

        // Required features we can't provide.
        let required = ffi::lilv_plugin_get_required_features(plugin);
        let mut missing = Vec::new();
        if !required.is_null() {
            let mut i = ffi::lilv_nodes_begin(required);
            while !ffi::lilv_nodes_is_end(required, i) {
                let feature = string(ffi::lilv_node_as_uri(ffi::lilv_nodes_get(required, i)));
                if !SUPPORTED.contains(&feature.as_str()) {
                    missing.push(feature);
                }
                i = ffi::lilv_nodes_next(required, i);
            }
            ffi::lilv_nodes_free(required);
        }
        if !missing.is_empty() {
            return Err(format!("{name} needs host features MasterChain doesn't offer: {}", missing.join(", ")));
        }

        let count = ffi::lilv_plugin_get_num_ports(plugin) as usize;
        let mut mins = vec![f32::NAN; count];
        let mut maxs = vec![f32::NAN; count];
        let mut defs = vec![f32::NAN; count];
        ffi::lilv_plugin_get_port_ranges_float(plugin, mins.as_mut_ptr(), maxs.as_mut_ptr(), defs.as_mut_ptr());
        let mut kinds = Vec::with_capacity(count);
        let mut controls = Vec::new();
        for index in 0..count {
            let port = ffi::lilv_plugin_get_port_by_index(plugin, index as u32);
            let kind = self.port_kind(plugin, port);
            kinds.push(kind);
            if kind != PortKind::ControlIn {
                continue;
            }
            let has = |name| ffi::lilv_port_has_property(plugin, port, self.node(name));
            let (min, max) = (if mins[index].is_nan() { 0.0 } else { mins[index] }, if maxs[index].is_nan() { 1.0 } else { maxs[index] });
            let default = if defs[index].is_nan() { min } else { defs[index] };
            let mut choices = Vec::new();
            let points = ffi::lilv_port_get_scale_points(plugin, port);
            if !points.is_null() {
                let mut i = ffi::lilv_scale_points_begin(points);
                while !ffi::lilv_scale_points_is_end(points, i) {
                    let point = ffi::lilv_scale_points_get(points, i);
                    choices.push((ffi::lilv_node_as_float(ffi::lilv_scale_point_get_value(point)), string(ffi::lilv_node_as_string(ffi::lilv_scale_point_get_label(point)))));
                    i = ffi::lilv_scale_points_next(points, i);
                }
                ffi::lilv_scale_points_free(points);
            }
            if !has("enumeration") && !has("integer") {
                choices.clear(); // marks on a continuous range: keep it a slider
            }
            choices.sort_by(|a, b| a.0.total_cmp(&b.0));
            controls.push(Control {
                port: index as u32,
                symbol: string(ffi::lilv_node_as_string(ffi::lilv_port_get_symbol(plugin, port))),
                name: owned_string(ffi::lilv_port_get_name(plugin, port)),
                min,
                max,
                default,
                toggled: has("toggled"),
                integer: has("integer"),
                logarithmic: has("logarithmic") && min > 0.0,
                choices,
            });
        }
        let audio_in: Vec<u32> = (0..count as u32).filter(|&i| kinds[i as usize] == PortKind::AudioIn).collect();
        let audio_out: Vec<u32> = (0..count as u32).filter(|&i| kinds[i as usize] == PortKind::AudioOut).collect();
        if audio_in.is_empty() || audio_out.is_empty() {
            return Err(format!("{name} isn't an effect (no audio in and out)."));
        }
        // One stereo instance, or one per channel for a mono plugin.
        let instances_needed = if audio_in.len() == 1 && audio_out.len() == 1 { 2 } else { 1 };

        let values: Vec<AtomicU32> = controls
            .iter()
            .map(|c| {
                let v = values.iter().find(|(s, _)| *s == c.symbol).map_or(c.default, |(_, v)| *v);
                AtomicU32::new(v.clamp(c.min.min(c.max), c.max.max(c.min)).to_bits())
            })
            .collect();

        let host = Box::new(Host::new(&self.0.urids, sample_rate, block_size));
        let mut instances = Vec::new();
        for _ in 0..instances_needed {
            let features = host.features();
            let raw = ffi::lilv_plugin_instantiate(plugin, sample_rate, features.as_ptr());
            if raw.is_null() {
                for instance in instances {
                    drop::<Instance>(instance);
                }
                return Err(format!("{name} couldn't be started."));
            }
            let mut instance = Instance { raw, ports: vec![0.0; count], atoms: Vec::new(), others: Vec::new(), active: false, _features: features };
            for (index, kind) in kinds.iter().enumerate() {
                match kind {
                    PortKind::ControlIn | PortKind::ControlOut => {
                        if let Some(c) = controls.iter().position(|c| c.port as usize == index) {
                            instance.ports[index] = f32::from_bits(values[c].load(Ordering::Relaxed));
                        }
                        let ptr = instance.ports.as_mut_ptr().add(index);
                        instance.connect(index as u32, ptr as *mut c_void);
                    }
                    PortKind::AtomIn | PortKind::AtomOut => {
                        let buffer = vec![0u64; ATOM_CAPACITY / 8].into_boxed_slice();
                        instance.atoms.push((index as u32, *kind == PortKind::AtomIn, buffer));
                    }
                    PortKind::Other => {
                        // CV and unknown ports: a buffer of their own, so nothing writes to null.
                        let mut buffer = vec![0.0f32; block_size].into_boxed_slice();
                        instance.connect(index as u32, buffer.as_mut_ptr() as *mut c_void);
                        instance.others.push(buffer);
                    }
                    _ => {}
                }
            }
            for (port, _, buffer) in instance.atoms.iter_mut() {
                let ptr = buffer.as_mut_ptr() as *mut c_void;
                ((*(*instance.raw).descriptor).connect_port.unwrap())((*instance.raw).handle, *port, ptr);
            }
            if let Some(activate) = (*(*raw).descriptor).activate {
                activate((*raw).handle);
            }
            instance.active = true;
            instances.push(instance);
        }
        let sequence = self.0.urids.map("http://lv2plug.in/ns/ext/atom#Sequence");
        let chunk = self.0.urids.map("http://lv2plug.in/ns/ext/atom#Chunk");
        Ok(Plugin {
            _world: self.clone(),
            _host: host,
            uri: uri.to_string(),
            name,
            sample_rate,
            block_size,
            controls,
            values,
            outputs: (0..count as u32).filter(|&i| kinds[i as usize] == PortKind::ControlOut).map(|i| (i, AtomicU32::new(0))).collect(),
            audio_in,
            audio_out,
            instances: std::cell::UnsafeCell::new(instances),
            scratch: std::cell::UnsafeCell::new([vec![0.0; block_size], vec![0.0; block_size], vec![0.0; block_size], vec![0.0; block_size]]),
            atom_types: (sequence, chunk),
        })
    }
}

/// Room for atom messages (some plugins, e.g. x42 scopes, need more than 8 KiB).
const ATOM_CAPACITY: usize = 65536;

/// Features handed to plugins: URID map/unmap and the options (block size, sample rate).
struct Host {
    map: Box<ffi::LV2_URID_Map>,
    unmap: Box<ffi::LV2_URID_Unmap>,
    values: Box<(i32, i32, f32)>,
    options: Vec<ffi::LV2_Options_Option>,
    uris: Vec<CString>,
}

unsafe impl Send for Host {}
unsafe impl Sync for Host {}

impl Host {
    fn new(urids: &Urids, sample_rate: f64, block_size: usize) -> Self {
        let handle = urids as *const Urids as *mut c_void;
        let values = Box::new((block_size as i32, 1i32, sample_rate as f32));
        let int = urids.map("http://lv2plug.in/ns/ext/atom#Int");
        let float = urids.map("http://lv2plug.in/ns/ext/atom#Float");
        let option = |key: &str, value_type: u32, size: u32, value: *const c_void| ffi::LV2_Options_Option {
            context: 0,
            subject: 0,
            key: urids.map(key),
            size,
            value_type,
            value,
        };
        let options = vec![
            option("http://lv2plug.in/ns/ext/buf-size#maxBlockLength", int, 4, &values.0 as *const i32 as *const c_void),
            option("http://lv2plug.in/ns/ext/buf-size#minBlockLength", int, 4, &values.1 as *const i32 as *const c_void),
            option("http://lv2plug.in/ns/ext/buf-size#nominalBlockLength", int, 4, &values.0 as *const i32 as *const c_void),
            option("http://lv2plug.in/ns/ext/parameters#sampleRate", float, 4, &values.2 as *const f32 as *const c_void),
            ffi::LV2_Options_Option { context: 0, subject: 0, key: 0, size: 0, value_type: 0, value: std::ptr::null() },
        ];
        Host {
            map: Box::new(ffi::LV2_URID_Map { handle, map: urid_map }),
            unmap: Box::new(ffi::LV2_URID_Unmap { handle, unmap: urid_unmap }),
            values,
            options,
            uris: [URID_MAP, URID_UNMAP, OPTIONS, BOUNDED_BLOCK, IS_LIVE].iter().map(|u| CString::new(*u).unwrap()).collect(),
        }
    }

    /// The feature list (null-terminated); valid as long as the host lives.
    fn features(&self) -> Features {
        let data: [*mut c_void; 5] = [
            &*self.map as *const _ as *mut c_void,
            &*self.unmap as *const _ as *mut c_void,
            self.options.as_ptr() as *mut c_void,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        ];
        let features: Vec<ffi::LV2_Feature> = self.uris.iter().zip(data).map(|(uri, data)| ffi::LV2_Feature { uri: uri.as_ptr(), data }).collect();
        let mut pointers: Vec<*const ffi::LV2_Feature> = features.iter().map(|f| f as *const _).collect();
        pointers.push(std::ptr::null());
        let _ = &self.values;
        Features { _features: features, pointers }
    }
}

struct Features {
    /// Never grown after the pointers were taken, so they stay valid.
    _features: Vec<ffi::LV2_Feature>,
    pointers: Vec<*const ffi::LV2_Feature>,
}

impl Features {
    fn as_ptr(&self) -> *const *const ffi::LV2_Feature {
        self.pointers.as_ptr()
    }
}

struct Instance {
    raw: *mut ffi::LilvInstance,
    /// Control port values (and unused slots for the other ports).
    ports: Vec<f32>,
    /// Atom ports: (index, input, buffer).
    atoms: Vec<(u32, bool, Box<[u64]>)>,
    others: Vec<Box<[f32]>>,
    active: bool,
    /// The feature list it was made with (plugins may keep pointers into it).
    _features: Features,
}

impl Instance {
    unsafe fn connect(&self, port: u32, data: *mut c_void) {
        if let Some(connect) = (*(*self.raw).descriptor).connect_port {
            connect((*self.raw).handle, port, data);
        }
    }
}

impl Drop for Instance {
    fn drop(&mut self) {
        unsafe {
            if self.active {
                if let Some(deactivate) = (*(*self.raw).descriptor).deactivate {
                    deactivate((*self.raw).handle);
                }
            }
            ffi::lilv_instance_free(self.raw);
        }
    }
}

/// A loaded LV2 effect, stereo in and out.
pub struct Plugin {
    _world: World,
    _host: Box<Host>,
    pub uri: String,
    pub name: String,
    pub sample_rate: f64,
    block_size: usize,
    pub controls: Vec<Control>,
    values: Vec<AtomicU32>,
    /// Output control ports (meters and the like): (port, last value).
    outputs: Vec<(u32, AtomicU32)>,
    audio_in: Vec<u32>,
    audio_out: Vec<u32>,
    instances: std::cell::UnsafeCell<Vec<Instance>>,
    /// Input copies (left, right), a silent and a discard buffer.
    scratch: std::cell::UnsafeCell<[Vec<f32>; 4]>,
    atom_types: (u32, u32),
}

// Used by one thread at a time for processing (the audio thread); everything else is atomics.
unsafe impl Send for Plugin {}
unsafe impl Sync for Plugin {}

impl Plugin {
    /// Any thread: sets a control; takes effect at the next block.
    pub fn set(&self, symbol: &str, value: f32) {
        if let Some(i) = self.controls.iter().position(|c| c.symbol == symbol) {
            self.values[i].store(value.to_bits(), Ordering::Relaxed);
        }
    }

    pub fn value(&self, symbol: &str) -> Option<f32> {
        let i = self.controls.iter().position(|c| c.symbol == symbol)?;
        Some(f32::from_bits(self.values[i].load(Ordering::Relaxed)))
    }

    /// Output controls (meters, gain reduction, …) as last computed: (port index, value).
    pub fn output_values(&self) -> Vec<(u32, f32)> {
        self.outputs.iter().map(|(p, v)| (*p, f32::from_bits(v.load(Ordering::Relaxed)))).collect()
    }

    /// All controls with their current values.
    pub fn values(&self) -> Vec<(String, f32)> {
        self.controls.iter().zip(&self.values).map(|(c, v)| (c.symbol.clone(), f32::from_bits(v.load(Ordering::Relaxed)))).collect()
    }

    /// Audio thread only: processes a stereo block in place.
    pub fn process(&self, left: &mut [f32], right: &mut [f32]) {
        let frames = left.len().min(right.len());
        for start in (0..frames).step_by(self.block_size) {
            let end = (start + self.block_size).min(frames);
            unsafe { self.process_block(&mut left[start..end], &mut right[start..end]) };
        }
    }

    unsafe fn process_block(&self, left: &mut [f32], right: &mut [f32]) {
        let n = left.len();
        let instances = &mut *self.instances.get();
        let scratch = &mut *self.scratch.get();
        let [in_l, in_r, silence, discard] = scratch;
        in_l[..n].copy_from_slice(left);
        in_r[..n].copy_from_slice(right);
        silence[..n].fill(0.0);
        let stereo = instances.len() == 1;
        for (i, instance) in instances.iter_mut().enumerate() {
            for (c, control) in self.controls.iter().enumerate() {
                instance.ports[control.port as usize] = f32::from_bits(self.values[c].load(Ordering::Relaxed));
            }
            for (port, input, buffer) in instance.atoms.iter_mut() {
                let words = buffer.as_mut_ptr() as *mut u32;
                if *input {
                    // An empty sequence: atom header (size 8, Sequence), body (unit, pad).
                    *words = 8;
                    *words.add(1) = self.atom_types.0;
                    *words.add(2) = 0;
                    *words.add(3) = 0;
                } else {
                    *words = (ATOM_CAPACITY - 8) as u32;
                    *words.add(1) = self.atom_types.1;
                }
                let _ = port;
            }
            let outputs: [*mut f32; 2] = if stereo { [left.as_mut_ptr(), right.as_mut_ptr()] } else if i == 0 { [left.as_mut_ptr(), discard.as_mut_ptr()] } else { [right.as_mut_ptr(), discard.as_mut_ptr()] };
            let inputs: [*mut f32; 2] = if stereo { [in_l.as_mut_ptr(), in_r.as_mut_ptr()] } else if i == 0 { [in_l.as_mut_ptr(), silence.as_mut_ptr()] } else { [in_r.as_mut_ptr(), silence.as_mut_ptr()] };
            for (k, port) in self.audio_in.iter().enumerate() {
                instance.connect(*port, inputs.get(k).copied().unwrap_or(silence.as_mut_ptr()) as *mut c_void);
            }
            for (k, port) in self.audio_out.iter().enumerate() {
                instance.connect(*port, outputs.get(k).copied().unwrap_or(discard.as_mut_ptr()) as *mut c_void);
            }
            if let Some(run) = (*(*instance.raw).descriptor).run {
                run((*instance.raw).handle, n as u32);
            }
            if i == 0 {
                for (port, value) in &self.outputs {
                    value.store(instance.ports[*port as usize].to_bits(), Ordering::Relaxed);
                }
            }
        }
        // A plugin with one output for two inputs: the same signal on both sides.
        if stereo && self.audio_out.len() == 1 {
            right.copy_from_slice(left);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lists_and_runs_installed_plugins() {
        let world = World::load();
        let effects = world.effects();
        if effects.is_empty() {
            eprintln!("no LV2 plugins installed – skipped");
            return;
        }
        // The LV2 example amplifier (mono): gain in dB.
        if let Some(amp) = effects.iter().find(|d| d.uri == "http://lv2plug.in/plugins/eg-amp") {
            let plugin = world.instantiate(&amp.uri, 48_000.0, 256, &[("gain".into(), -6.0206)]).unwrap();
            assert_eq!(plugin.controls[0].symbol, "gain");
            let (mut l, mut r) = (vec![1.0f32; 300], vec![0.5f32; 300]);
            plugin.process(&mut l, &mut r);
            assert!((l[299] - 0.5).abs() < 1e-2 && (r[299] - 0.25).abs() < 1e-2, "{} {}", l[299], r[299]);
            plugin.set("gain", 0.0);
            plugin.process(&mut l, &mut r);
        }
        // Every installed effect can be loaded and run (no crash), or reports why not.
        // Calf Vinyl crashes inside fluidsynth (a known incompatibility with newer fluidsynth
        // versions), not in the host.
        for d in effects.iter().filter(|d| d.uri != "http://calf.sourceforge.net/plugins/Vinyl") {
            match world.instantiate(&d.uri, 48_000.0, 512, &[]) {
                Ok(p) => {
                    let (mut l, mut r) = (vec![0.1f32; 1024], vec![0.1f32; 1024]);
                    p.process(&mut l, &mut r);
                }
                Err(e) => eprintln!("{}: {e}", d.name),
            }
        }
    }
}
