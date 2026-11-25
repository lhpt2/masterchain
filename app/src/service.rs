//! The background service (`masterchain daemon`): owns the setup, the engine and the virtual
//! output, saves the setup and answers windows and the command line over the control socket.
//! Runs without any window.

use crate::control::{read_message, socket_path, write_message};
use crate::engine::{Device, Engine};
use crate::model::{migrated, parse_pair, write_config, write_file, Folders, Model, State};
use masterchain_core::scene::OutputTarget;
use crate::pipewire::VirtualSink;
use crate::theme::Appearance;
use masterchain_core::chain::FILE_EXTENSION as CHAIN_EXTENSION;
use masterchain_core::effects::EffectKind;
use masterchain_core::json;
use masterchain_ysfx::Jsfx;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use uuid::Uuid;
use masterchain_core::scene::{Scene, FILE_EXTENSION as SCENE_EXTENSION};
use serde::{Deserialize, Serialize};
use std::io::BufReader;
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// The setup is kept in memory and written at most this often (and when quitting).
const AUTOSAVE: Duration = Duration::from_secs(30);

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub name: String,
    pub channels: usize,
    /// Its ports' own names (after "device:"), e.g. playback_FL.
    #[serde(default)]
    pub ports: Vec<String>,
}

/// A plugin control (JSFX slider, LV2 control port), for the windows.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct SliderInfo {
    pub index: u32,
    /// LV2: the port symbol the value is saved under.
    pub symbol: String,
    pub name: String,
    pub default: f64,
    pub min: f64,
    pub max: f64,
    pub step: f64,
    pub choices: Vec<String>,
    /// Values of the choices (LV2); empty: min, min + 1, …
    pub choice_values: Vec<f64>,
    pub toggle: bool,
    pub log: bool,
}

/// A plugin as the browser lists it.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct BrowserEntry {
    /// "jsfx" or "lv2".
    pub kind: String,
    /// JSFX: the file; LV2: the URI.
    pub id: String,
    pub name: String,
    /// JSFX: its folder; LV2: its class (Reverb, EQ, …).
    pub category: String,
    pub author: String,
}

/// A loaded plugin (or why it couldn't be loaded), by slot.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct PluginInfo {
    pub slot: Uuid,
    pub name: String,
    pub author: String,
    pub sliders: Vec<SliderInfo>,
    /// Size the effect's graphics ask for, if it has graphics.
    pub gfx: Option<(u32, u32)>,
    /// JSFX: the preset library that comes with it (next to its file), if there is one.
    #[serde(default)]
    pub factory_presets: Option<String>,
    /// CLAP: the plugin has its own window, and whether it's open (shown by this service).
    #[serde(default)]
    pub has_window: bool,
    #[serde(default)]
    pub window_open: bool,
    pub error: Option<String>,
}

/// What a window shows: the setup plus the service's status.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub revision: u64,
    pub running: bool,
    pub make_default: bool,
    pub message: Option<String>,
    pub devices: Vec<DeviceInfo>,
    /// The device the system output plays to.
    #[serde(default)]
    pub system_device: String,
    /// Per pair: whether its output is there (device connected).
    #[serde(default)]
    pub outputs_found: Vec<bool>,
    pub plugins: Vec<PluginInfo>,
    pub appearance: Appearance,
    #[serde(default)]
    pub output_defaults: OutputDefaults,
    #[serde(default)]
    pub rules: Vec<crate::rules::Rule>,
    /// Per pair: the chain preset loaded or saved last ("" for none), and whether the chain
    /// changed since.
    pub chain_presets: Vec<(String, bool)>,
    pub state: State,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Settings {
    make_default: bool,
    #[serde(default)]
    appearance: Appearance,
    /// The sink that was the default output before MasterChain (the system output).
    #[serde(default)]
    system_output: Option<String>,
    #[serde(default)]
    output_defaults: OutputDefaults,
    /// Which applications go to which output.
    #[serde(default)]
    rules: Vec<crate::rules::Rule>,
}

/// An application playing now, for the rules window.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct StreamInfo {
    pub id: u32,
    pub properties: std::collections::BTreeMap<String, String>,
    /// The output a rule sends it to; none: the main mix (or not through MasterChain).
    pub output: Option<usize>,
}

/// How the outputs are set up by default (on the first start, or on request) – always the
/// same way for the same devices.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct OutputDefaults {
    /// Only the main output (1/2), not every output of the interface.
    pub only_main: bool,
    /// The main output (1/2): a device's channel pair; none: the system output.
    pub main: Option<OutputTarget>,
}

pub struct Service {
    model: Model,
    folders: Folders,
    devices: Vec<Device>,
    engine: Option<Engine>,
    sink: Option<VirtualSink>,
    make_default: bool,
    appearance: Appearance,
    message: Option<String>,
    /// Counts changes, so windows know when to fetch the setup again.
    revision: u64,
    save_due: Option<Instant>,
    /// Loaded JSFX effects by slot, with the file they were loaded from.
    jsfx: HashMap<Uuid, (String, Arc<Jsfx>)>,
    lv2: HashMap<Uuid, (String, Arc<masterchain_lv2::Plugin>)>,
    clap: HashMap<Uuid, (String, Arc<masterchain_clap::Plugin>)>,
    /// The installed CLAP plugins and their libraries.
    clap_host: masterchain_clap::Clap,
    /// The installed LV2 plugins, read when first needed.
    lv2_world: Option<masterchain_lv2::World>,
    /// The browser's list, made when first asked for.
    browser: Option<Vec<BrowserEntry>>,
    plugin_errors: HashMap<Uuid, String>,
    /// Per pair: the chain preset loaded or saved last, with the chain's fingerprint then.
    loaded_chains: HashMap<usize, (String, u64)>,
    /// Effects running in a process of their own, by slot.
    pub(crate) bridges: HashMap<Uuid, Arc<crate::bridge::Bridge>>,
    /// The sink that was the default output before MasterChain, and the device it is.
    system_sink: Option<String>,
    system_device: String,
    output_defaults: OutputDefaults,
    /// PipeWire's sinks (for the outputs of the interface).
    sinks: Vec<crate::pipewire::Sink>,
    /// No setup saved yet: the outputs are set up from the defaults once devices are known.
    fresh: bool,
    last_default_check: Instant,
    /// Raised when PipeWire announces a change (e.g. of the default output).
    server_changed: Arc<AtomicBool>,
    rules: Vec<crate::rules::Rule>,
    /// Sinks of MasterChain's own for outputs that rules send applications to, by pair.
    pair_sinks: HashMap<usize, crate::pipewire::PairSink>,
    last_rules_check: Instant,
    last_input_check: Instant,
}

impl Service {
    fn new() -> Self {
        let folders = Folders::new();
        let settings = std::fs::read_to_string(folders.settings()).ok().and_then(|t| json::from_str::<Settings>(&t).ok());
        let make_default = settings.as_ref().is_none_or(|s| s.make_default);
        let system_sink = settings.as_ref().and_then(|s| s.system_output.clone());
        let output_defaults = settings.as_ref().map(|s| s.output_defaults.clone()).unwrap_or_default();
        let rules = settings.as_ref().map(|s| s.rules.clone()).unwrap_or_default();
        let appearance = settings.map(|s| s.appearance).unwrap_or_default();
        let mut service = Self {
            model: Model::new(),
            folders,
            devices: Engine::devices(),
            engine: None,
            sink: None,
            make_default,
            appearance,
            message: None,
            revision: 1,
            save_due: None,
            jsfx: HashMap::new(),
            lv2: HashMap::new(),
            clap: HashMap::new(),
            clap_host: masterchain_clap::Clap::new(),
            lv2_world: None,
            browser: None,
            plugin_errors: HashMap::new(),
            loaded_chains: HashMap::new(),
            bridges: HashMap::new(),
            system_sink,
            system_device: String::new(),
            output_defaults,
            sinks: Vec::new(),
            fresh: false,
            last_default_check: Instant::now(),
            server_changed: Arc::new(AtomicBool::new(false)),
            rules,
            pair_sinks: HashMap::new(),
            last_rules_check: Instant::now(),
            last_input_check: Instant::now(),
        };
        crate::pipewire::watch_server(service.server_changed.clone());
        let current = service.folders.current.clone();
        if std::fs::metadata(&current).is_ok() {
            match service.model.load_scene_file(&current) {
                Ok(notice) => service.message = notice,
                Err(e) => service.message = Some(format!("The last setup couldn't be read: {e}")),
            }
        } else {
            service.fresh = true;
        }
        service.start();
        service
    }

    /// The system output: the default output before MasterChain took it over (remembered, as
    /// MasterChain is the default while it runs), and the device that is.
    fn find_system_output(&mut self) {
        if let Some(current) = crate::pipewire::default_sink().filter(|s| s != crate::pipewire::SINK_NAME) {
            if self.system_sink.as_ref() != Some(&current) {
                self.system_sink = Some(current);
                self.save_settings();
            }
        }
        let description = self.system_sink.as_deref().and_then(crate::pipewire::sink_description);
        let matches = |d: &Device| {
            description.as_deref().is_some_and(|desc| d.name == desc || d.name.contains(desc) || desc.contains(&d.name)) || self.system_sink.as_deref() == Some(d.name.as_str())
        };
        self.system_device = self.devices.iter().find(|d| matches(d)).or(self.devices.first()).map(|d| d.name.clone()).unwrap_or_default();
        self.sinks = crate::pipewire::sinks();
    }

    /// The outputs rules send applications to: a sink of their own each (made or removed as
    /// needed), its monitor connected to the output's own input.
    fn sync_pair_sinks(&mut self) {
        let wanted: std::collections::BTreeSet<usize> = self.rules.iter().filter(|r| r.enabled && r.output < self.model.pair_count()).map(|r| r.output).collect();
        self.pair_sinks.retain(|pair, _| wanted.contains(pair));
        let mut made = false;
        for &pair in &wanted {
            if self.pair_sinks.contains_key(&pair) {
                continue;
            }
            let name = format!("masterchain_out{}", pair + 1);
            let description = format!("MasterChain {}", self.model.pair_label(pair));
            match crate::pipewire::PairSink::create(&name, &description) {
                Ok(sink) => {
                    self.pair_sinks.insert(pair, sink);
                    made = true;
                }
                Err(e) => self.message = Some(format!("The sink for {} couldn't be made: {e}", self.model.pair_label(pair))),
            }
        }
        let Some(engine) = self.engine.as_mut() else { return };
        for pair in 0..engine.pair_input_names.len() {
            let sources = match self.pair_sinks.get(&pair) {
                Some(sink) => {
                    // A new sink's ports take a moment to show up.
                    let mut ports: [String; 2] = Default::default();
                    for _ in 0..if made { 20 } else { 1 } {
                        ports = Engine::find_ports(&crate::pipewire::sink_port_prefixes(&sink.name, &sink.description), ["monitor_FL", "monitor_FR"]);
                        if ports.iter().all(|p| !p.is_empty()) {
                            break;
                        }
                        std::thread::sleep(Duration::from_millis(50));
                    }
                    ports
                }
                None => Default::default(),
            };
            engine.connect_pair_input(pair, &sources);
        }
    }

    /// Sends each application where the rules say: to an output's own sink, or (no rule
    /// matches) back to the main input if it was on one of those.
    fn apply_rules(&mut self) {
        self.last_rules_check = Instant::now();
        if self.sink.is_none() {
            return;
        }
        let sinks = crate::pipewire::sink_names();
        for stream in crate::pipewire::streams().into_iter().filter(|s| !s.is_ours()) {
            let current = sinks.get(&stream.sink).cloned().unwrap_or_default();
            let wanted = match crate::rules::target(&self.rules, &stream.properties, self.model.pair_count()) {
                Some(pair) => self.pair_sinks.get(&pair).map(|s| s.name.clone()),
                None if current.starts_with("masterchain_out") => Some(crate::pipewire::SINK_NAME.to_string()),
                None => None,
            };
            if let Some(wanted) = wanted.filter(|w| *w != current) {
                crate::pipewire::move_stream(stream.id, &wanted);
            }
        }
    }

    /// The JACK device of a PipeWire sink (pipewire-jack names it after the sink's description).
    fn device_of(&self, sink: &crate::pipewire::Sink) -> Option<String> {
        let desc = sink.description.as_str();
        self.devices.iter().find(|d| d.name == desc || d.name == sink.name || d.name.contains(desc) || desc.contains(&d.name)).map(|d| d.name.clone())
    }

    /// The outputs as set up by default: the main output as 1/2, then – unless only the main
    /// one – every other channel pair of the same interface: the rest of its device in order,
    /// then the interface's other sinks by name.
    fn default_outputs(&self) -> Vec<OutputTarget> {
        let main = self.output_defaults.main.clone().unwrap_or_else(OutputTarget::system);
        let mut targets = vec![main.clone()];
        if self.output_defaults.only_main {
            return targets;
        }
        let main_device = if main.is_system() { self.system_device.clone() } else { main.device.clone() };
        let card = self.sinks.iter().find(|s| self.device_of(s).as_deref() == Some(main_device.as_str())).and_then(|s| s.card.clone());
        let mut others: Vec<String> = self
            .sinks
            .iter()
            .filter(|s| card.is_some() && s.card == card)
            .filter_map(|s| self.device_of(s))
            .filter(|d| *d != main_device)
            .collect();
        others.sort_by_key(|d| d.to_lowercase());
        others.dedup();
        let channels = |device: &str| self.devices.iter().find(|d| d.name == device).map_or(0, |d| d.ports.len());
        // The main device: its other pairs (on the system output, they follow it).
        for c in (0..channels(&main_device)).step_by(2).filter(|&c| c != main.channel) {
            targets.push(OutputTarget { device: if main.is_system() { String::new() } else { main_device.clone() }, channel: c });
        }
        for device in others {
            for c in (0..channels(&device)).step_by(2) {
                targets.push(OutputTarget { device: device.clone(), channel: c });
            }
        }
        targets
    }

    /// Someone chose another default output (e.g. a sound card in the desktop's settings):
    /// that becomes the system output, and MasterChain the default again – applications keep
    /// playing through it.
    fn watch_default_output(&mut self, announced: bool) {
        // When PipeWire announces a change; now and then as well, in case the watch failed.
        if !self.make_default || self.sink.is_none() || !(announced || self.last_default_check.elapsed() >= Duration::from_secs(10)) {
            return;
        }
        self.last_default_check = Instant::now();
        let Some(current) = crate::pipewire::default_sink().filter(|s| s != crate::pipewire::SINK_NAME) else { return };
        self.system_sink = Some(current);
        self.find_system_output();
        let destinations = self.destinations();
        if let Some(engine) = &mut self.engine {
            engine.connect(&destinations);
        }
        if let Some(sink) = &mut self.sink {
            let _ = sink.make_default();
        }
        self.message = Some(format!("System output is now {} – applications still play through MasterChain.", self.system_device));
        self.save_settings();
    }

    /// The port each channel plays to (empty: none – device not there).
    fn destinations(&self) -> Vec<String> {
        self.model
            .outputs
            .iter()
            .flat_map(|target| {
                let name = if target.is_system() { &self.system_device } else { &target.device };
                let ports = self.devices.iter().find(|d| d.name == *name).map(|d| d.ports.clone()).unwrap_or_default();
                let left = ports.get(target.channel).cloned().unwrap_or_default();
                // A device with an odd channel left over: that one on both sides.
                let right = ports.get(target.channel + 1).cloned().unwrap_or_else(|| left.clone());
                [left, right]
            })
            .collect()
    }

    /// For a new pair: the next channel pair no pair uses yet (system output first, then the
    /// other devices).
    fn next_free_output(&self) -> OutputTarget {
        let used = |device: &str, channel: usize| {
            self.model.outputs.iter().any(|t| (if t.is_system() { self.system_device.as_str() } else { t.device.as_str() }) == device && t.channel == channel)
        };
        let order = std::iter::once(&self.system_device).chain(self.devices.iter().map(|d| &d.name).filter(|n| **n != self.system_device));
        for name in order {
            let channels = self.devices.iter().find(|d| d.name == *name).map_or(0, |d| d.ports.len());
            if let Some(channel) = (0..channels).step_by(2).find(|&c| !used(name, c)) {
                return OutputTarget { device: name.clone(), channel };
            }
        }
        OutputTarget { device: self.system_device.clone(), channel: 0 }
    }

    fn start(&mut self) {
        self.stop();
        self.devices = Engine::devices();
        self.find_system_output();
        if std::mem::take(&mut self.fresh) {
            let defaults = self.default_outputs();
            self.model.set_outputs(defaults);
        }
        // Made the default only once the outputs play to the system output (below): before,
        // the system output would already be MasterChain itself.
        match VirtualSink::create(false) {
            Ok(sink) => self.sink = Some(sink),
            Err(e) => self.message = Some(format!("The virtual output couldn't be created: {e}")),
        }
        // The sink's ports take a moment to show up in the graph.
        let mut inputs: [String; 2] = Default::default();
        for _ in 0..20 {
            inputs = Engine::find_ports(&VirtualSink::port_prefixes(), ["monitor_FL", "monitor_FR"]);
            if inputs.iter().all(|p| !p.is_empty()) {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let config = self.model.engine_config(48_000.0, &crate::engine::Plugins::default());
        match Engine::start(&self.destinations(), &inputs, config) {
            Ok(engine) => {
                self.engine = Some(engine);
                self.check_input();
                self.sync_plugins(); // at the engine's sample rate and block size
                self.push_config();
                self.sync_pair_sinks();
                if self.make_default {
                    if let Some(sink) = &mut self.sink {
                        if let Err(e) = sink.make_default() {
                            self.message = Some(format!("MasterChain couldn't become the default output: {e}"));
                        }
                    }
                }
                self.apply_rules();
            }
            Err(e) => {
                self.message = Some(e);
                self.sink = None;
            }
        }
        self.revision += 1;
    }

    /// Makes sure the virtual output's monitor feeds the engine – found by name in JACK, or
    /// else linked through PipeWire by the sink's node name. Says so if neither works.
    fn check_input(&mut self) {
        self.last_input_check = Instant::now();
        let Some(engine) = self.engine.as_mut() else { return };
        if self.sink.is_none() || engine.input_connected() {
            return;
        }
        let ports = Engine::find_ports(&VirtualSink::port_prefixes(), ["monitor_FL", "monitor_FR"]);
        if ports.iter().all(|p| !p.is_empty()) {
            engine.connect_input(&[String::new(), String::new()]);
            engine.connect_input(&ports);
        }
        if !engine.input_connected() {
            crate::pipewire::link_monitor(crate::pipewire::SINK_NAME, &engine.input_names.clone());
        }
        if !engine.input_connected() {
            self.message = Some("MasterChain's input couldn't be connected to the virtual output (MasterChain Input), so applications aren't heard.".into());
            self.revision += 1;
        }
    }

    fn stop(&mut self) {
        if let Some(engine) = self.engine.take() {
            engine.stop();
        }
        self.sink = None; // gives the default output back
        self.revision += 1;
    }

    /// After every change to the setup: to the engine, saved soon, windows notified.
    fn changed(&mut self) {
        // A pair more or less: the engine with its ports anew; other changes of the outputs:
        // connected anew, without interruption.
        if self.engine.as_ref().is_some_and(|e| e.channels != self.model.channels()) {
            self.start();
        } else if self.engine.is_some() {
            let destinations = self.destinations();
            if let Some(engine) = &mut self.engine {
                engine.connect(&destinations);
            }
        }
        self.sync_plugins();
        self.push_config();
        self.revision += 1;
        self.save_due.get_or_insert_with(|| Instant::now() + AUTOSAVE);
    }

    fn push_config(&mut self) {
        let plugins = crate::engine::Plugins {
            jsfx: self.jsfx.iter().map(|(id, (_, fx))| (*id, fx.clone())).collect(),
            lv2: self.lv2.iter().map(|(id, (_, p))| (*id, p.clone())).collect(),
            clap: self.clap.iter().map(|(id, (_, p))| (*id, p.clone())).collect(),
            bridged: self.bridges.iter().map(|(id, b)| (*id, b.audio.clone())).collect(),
        };
        if let Some(engine) = &mut self.engine {
            let config = self.model.engine_config(engine.sample_rate, &plugins);
            engine.update(config);
        }
    }

    /// Loads the JSFX effects the setup has and doesn't have yet (and drops removed ones);
    /// passes slider changes to the loaded ones.
    fn sync_plugins(&mut self) {
        let (sample_rate, block_size) = self.engine.as_ref().map_or((48_000.0, 1024), |e| (e.sample_rate, e.block_size));
        let mut present = Vec::new();
        for chain in &self.model.chains {
            for slot in chain {
                let pluggable = matches!(slot.kind, EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. });
                if slot.separate_process && pluggable {
                    present.push(slot.id);
                    // In a process of its own: loaded there; here only the values go to it.
                    self.jsfx.remove(&slot.id);
                    self.lv2.remove(&slot.id);
                    self.clap.remove(&slot.id);
                    let (kind, root) = match &slot.kind {
                        EffectKind::Jsfx { path, sliders } => {
                            let path = resolve_jsfx(path, &self.folders.jsfx);
                            let root = self.folders.jsfx.iter().find(|f| Path::new(&path).starts_with(f)).map(|f| f.to_string_lossy().into_owned());
                            (EffectKind::Jsfx { path, sliders: sliders.clone() }, root)
                        }
                        other => (other.clone(), None),
                    };
                    let key = crate::bridge::key_of(&kind, sample_rate);
                    let current = self.bridges.get(&slot.id).filter(|b| b.key == key).cloned();
                    match current {
                        Some(bridge) => {
                            if bridge.alive() {
                                let values = json::to_string(&kind).unwrap_or_default().replace('\n', " ");
                                let mut last = bridge.last_values.lock().unwrap();
                                if *last != values {
                                    let _ = bridge.request(&format!("set {values}"));
                                    *last = values;
                                }
                            }
                        }
                        // A crashed one stays (its audio passes through) until restarted.
                        None if self.plugin_errors.contains_key(&slot.id) && self.bridges.contains_key(&slot.id) => {}
                        None => match crate::bridge::Bridge::start(slot.id, &kind, root.as_deref(), sample_rate, block_size) {
                            Ok(bridge) => {
                                self.plugin_errors.remove(&slot.id);
                                self.bridges.insert(slot.id, Arc::new(bridge));
                            }
                            Err(e) => {
                                self.bridges.remove(&slot.id);
                                self.plugin_errors.insert(slot.id, e);
                            }
                        },
                    }
                    continue;
                }
                self.bridges.remove(&slot.id);
                if let EffectKind::Clap { id, params, state, .. } = &slot.kind {
                    present.push(slot.id);
                    match self.clap.get(&slot.id) {
                        Some((loaded, plugin)) if loaded == id && plugin.sample_rate == sample_rate => {
                            for (&param, &value) in params {
                                if plugin.value(param).is_some_and(|v| v != value) {
                                    plugin.set(param, value);
                                }
                            }
                        }
                        _ => {
                            let values: Vec<(u32, f64)> = params.iter().map(|(k, v)| (*k, *v)).collect();
                            match self.clap_host.instantiate(id, sample_rate, block_size, &values, state.as_deref()) {
                                Ok(plugin) => {
                                    self.plugin_errors.remove(&slot.id);
                                    self.clap.insert(slot.id, (id.clone(), Arc::new(plugin)));
                                }
                                Err(e) => {
                                    self.clap.remove(&slot.id);
                                    self.plugin_errors.insert(slot.id, e);
                                }
                            }
                        }
                    }
                    continue;
                }
                if let EffectKind::Lv2 { uri, controls, .. } = &slot.kind {
                    present.push(slot.id);
                    match self.lv2.get(&slot.id) {
                        Some((loaded, plugin)) if loaded == uri && plugin.sample_rate == sample_rate => {
                            for (symbol, &value) in controls {
                                if plugin.value(symbol).is_some_and(|v| v != value) {
                                    plugin.set(symbol, value);
                                }
                            }
                        }
                        _ => {
                            let world = self.lv2_world.get_or_insert_with(masterchain_lv2::World::load);
                            let values: Vec<(String, f32)> = controls.iter().map(|(s, v)| (s.clone(), *v)).collect();
                            match world.instantiate(uri, sample_rate, block_size, &values) {
                                Ok(plugin) => {
                                    self.plugin_errors.remove(&slot.id);
                                    self.lv2.insert(slot.id, (uri.clone(), Arc::new(plugin)));
                                }
                                Err(e) => {
                                    self.lv2.remove(&slot.id);
                                    self.plugin_errors.insert(slot.id, e);
                                }
                            }
                        }
                    }
                    continue;
                }
                let EffectKind::Jsfx { path, sliders } = &slot.kind else { continue };
                present.push(slot.id);
                let path = resolve_jsfx(path, &self.folders.jsfx);
                match self.jsfx.get(&slot.id) {
                    Some((loaded, fx)) if *loaded == path && fx.sample_rate == sample_rate => {
                        for (&index, &value) in sliders {
                            if fx.slider(index) != value {
                                fx.set_slider(index, value);
                            }
                        }
                    }
                    _ => {
                        let values: Vec<(u32, f64)> = sliders.iter().map(|(&i, &v)| (i, v)).collect();
                        let root = self.folders.jsfx.iter().find(|f| Path::new(&path).starts_with(f)).map(|f| f.to_string_lossy().into_owned());
                        match Jsfx::load_with_root(&path, root.as_deref(), sample_rate, block_size, &values) {
                            Ok(fx) => {
                                self.plugin_errors.remove(&slot.id);
                                self.jsfx.insert(slot.id, (path, Arc::new(fx)));
                            }
                            Err(e) => {
                                self.jsfx.remove(&slot.id);
                                self.plugin_errors.insert(slot.id, e);
                            }
                        }
                    }
                }
            }
        }
        // Removed effects: the engine may still hold them until the next configuration is in.
        self.jsfx.retain(|id, _| present.contains(id));
        self.lv2.retain(|id, _| present.contains(id));
        self.clap.retain(|id, _| present.contains(id));
        self.bridges.retain(|id, _| present.contains(id));
        self.plugin_errors.retain(|id, _| present.contains(id));
    }

    /// Takes over slider values the effects changed themselves.
    fn pull_plugin_values(&mut self) {
        for chain in &mut self.model.chains {
            for slot in chain {
                if let (EffectKind::Jsfx { sliders, .. }, Some((_, fx))) = (&mut slot.kind, self.jsfx.get(&slot.id)) {
                    sliders.extend(fx.slider_values());
                }
                if let (EffectKind::Lv2 { controls, .. }, Some((_, plugin))) = (&mut slot.kind, self.lv2.get(&slot.id)) {
                    controls.extend(plugin.values());
                }
                if let (EffectKind::Clap { params, .. }, Some((_, plugin))) = (&mut slot.kind, self.clap.get(&slot.id)) {
                    params.extend(plugin.values());
                }
                // In a process of its own: asked there.
                if let Some(bridge) = self.bridges.get(&slot.id).filter(|b| b.alive()) {
                    let Ok(answer) = bridge.request("values") else { continue };
                    let pairs = answer.split_whitespace().filter_map(|kv| kv.split_once('='));
                    match &mut slot.kind {
                        EffectKind::Jsfx { sliders, .. } => sliders.extend(pairs.filter_map(|(k, v)| Some((k.parse::<u32>().ok()?, v.parse::<f64>().ok()?)))),
                        EffectKind::Lv2 { controls, .. } => controls.extend(pairs.filter_map(|(k, v)| Some((k.to_string(), v.parse::<f32>().ok()?)))),
                        EffectKind::Clap { params, .. } => params.extend(pairs.filter_map(|(k, v)| Some((k.parse::<u32>().ok()?, v.parse::<f64>().ok()?)))),
                        _ => {}
                    }
                    // What the effect changed itself isn't a change to send back.
                    *bridge.last_values.lock().unwrap() = json::to_string(&slot.kind).unwrap_or_default().replace('\n', " ");
                }
            }
        }
    }

    /// Effects whose process has crashed: shown as such (their audio passes through).
    fn check_bridges(&mut self) {
        let crashed: Vec<Uuid> = self.bridges.iter().filter(|(id, b)| !b.alive() && !self.plugin_errors.contains_key(id)).map(|(id, _)| *id).collect();
        for id in crashed {
            self.plugin_errors.insert(id, "The plugin's process has crashed – its audio passes through. Restart it, or run it inside MasterChain again.".into());
            self.message = Some("A plugin in its own process has crashed; the rest keeps running.".into());
            self.revision += 1;
        }
    }

    fn plugin_infos(&self) -> Vec<PluginInfo> {
        let jsfx = self.jsfx.iter().map(|(id, (path, fx))| info_jsfx(*id, path, fx));
        let lv2 = self.lv2.iter().map(|(id, (_, plugin))| info_lv2(*id, plugin));
        let clap = self.clap.iter().map(|(id, (_, plugin))| info_clap(*id, plugin));
        // Effects in their own process: what they reported (CLAP: window state asked now).
        let bridged = self.bridges.iter().filter(|(id, _)| !self.plugin_errors.contains_key(id)).map(|(id, bridge)| {
            let mut info = bridge.info.clone();
            info.slot = *id;
            if info.has_window {
                if let Ok(open) = bridge.request("gui-open") {
                    info.window_open = open == "1";
                }
            }
            info
        });
        let failed = self.plugin_errors.iter().map(|(id, e)| PluginInfo { slot: *id, error: Some(e.clone()), ..Default::default() });
        jsfx.chain(lv2).chain(clap).chain(bridged).chain(failed).collect()
    }

    /// Takes over the whole state of the CLAP plugins (for saving to a file).
    fn pull_plugin_states(&mut self) {
        for chain in &mut self.model.chains {
            for slot in chain {
                if let (EffectKind::Clap { state, .. }, Some((_, plugin))) = (&mut slot.kind, self.clap.get(&slot.id)) {
                    if let Some(saved) = plugin.save_state() {
                        *state = Some(saved);
                    }
                }
                if let (EffectKind::Clap { state, .. }, Some(bridge)) = (&mut slot.kind, self.bridges.get(&slot.id).filter(|b| b.alive())) {
                    use base64::Engine;
                    let saved = bridge.request("state").ok().and_then(|t| base64::engine::general_purpose::STANDARD.decode(t.trim()).ok());
                    if let Some(saved) = saved.filter(|s| !s.is_empty()) {
                        *state = Some(saved);
                    }
                }
            }
        }
    }


    /// Everything the browser offers: JSFX from the folders, installed LV2 effects.
    fn browser_entries(&mut self) -> &[BrowserEntry] {
        if self.browser.is_none() {
            let mut entries: Vec<BrowserEntry> = jsfx_files(&self.folders.jsfx)
                .into_iter()
                .map(|(name, path)| {
                    let (folder, file) = name.rsplit_once('/').unwrap_or(("", &name));
                    let (title, author) = jsfx_header(Path::new(&path));
                    let file = file.strip_suffix(".jsfx").unwrap_or(file);
                    BrowserEntry {
                        kind: "jsfx".into(),
                        id: path.clone(),
                        name: title.unwrap_or_else(|| file.to_string()),
                        category: folder.to_string(),
                        author: author.unwrap_or_default(),
                    }
                })
                .collect();
            entries.extend(self.clap_host.effects().into_iter().map(|d| BrowserEntry {
                kind: "clap".into(),
                category: d
                    .features
                    .iter()
                    .find(|f| !matches!(f.as_str(), "audio-effect" | "stereo" | "mono" | "surround" | "ambisonic"))
                    .map(|f| {
                        let mut c = f.replace('-', " ");
                        if let Some(first) = c.get_mut(0..1) {
                            first.make_ascii_uppercase();
                        }
                        c
                    })
                    .unwrap_or_else(|| "Other".into()),
                id: d.id,
                name: d.name,
                author: d.vendor,
            }));
            let world = self.lv2_world.get_or_insert_with(masterchain_lv2::World::load);
            entries.extend(world.effects().into_iter().map(|d| BrowserEntry {
                kind: "lv2".into(),
                id: d.uri,
                name: d.name,
                category: match d.class.trim_end_matches(" Plugin") {
                    "" | "Plugin" => "Other".to_string(),
                    class => class.to_string(),
                },
                author: d.author,
            }));
            self.browser = Some(entries);
        }
        self.browser.as_deref().unwrap_or_default()
    }

    fn save(&mut self) {
        self.pull_plugin_values();
        self.pull_plugin_states();
        self.save_due = None;
        if let Err(e) = write_config(&self.folders.current, &self.model.scene()) {
            self.message = Some(format!("The setup couldn't be saved: {e}"));
            self.revision += 1;
        }
    }

    fn save_settings(&mut self) {
        let settings = Settings {
            make_default: self.make_default,
            appearance: self.appearance,
            system_output: self.system_sink.clone(),
            output_defaults: self.output_defaults.clone(),
            rules: self.rules.clone(),
        };
        let _ = write_config(&self.folders.settings(), &settings);
        self.revision += 1;
    }

    /// What a chain preset of the pair would contain, as a number (to see changes).
    fn chain_fingerprint(&self, pair: usize) -> u64 {
        use std::hash::{Hash, Hasher};
        let chain = masterchain_core::chain::ChainPreset::capture("", &self.model.chains[pair], &self.model.profiles);
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        json::to_string(&chain).unwrap_or_default().hash(&mut hasher);
        hasher.finish()
    }

    /// Remembers the pair's chain as the preset `name` (after loading or saving it).
    fn remember_chain(&mut self, pair: usize, name: &str) {
        self.pull_plugin_values();
        let fingerprint = self.chain_fingerprint(pair);
        self.loaded_chains.insert(pair, (name.to_string(), fingerprint));
        self.revision += 1;
    }

    fn snapshot(&mut self) -> Snapshot {
        self.pull_plugin_values();
        Snapshot {
            plugins: self.plugin_infos(),
            appearance: self.appearance,
            output_defaults: self.output_defaults.clone(),
            rules: self.rules.clone(),
            chain_presets: (0..self.model.chains.len())
                .map(|pair| match self.loaded_chains.get(&pair) {
                    Some((name, fingerprint)) => (name.clone(), *fingerprint != self.chain_fingerprint(pair)),
                    None => (String::new(), false),
                })
                .collect(),
            revision: self.revision,
            running: self.engine.is_some(),
            make_default: self.make_default,
            message: self.message.clone(),
            devices: self
                .devices
                .iter()
                .map(|d| DeviceInfo {
                    name: d.name.clone(),
                    channels: d.ports.len(),
                    ports: d.ports.iter().map(|p| p.split_once(':').map_or(p.as_str(), |(_, n)| n).to_string()).collect(),
                })
                .collect(),
            system_device: self.system_device.clone(),
            outputs_found: self.destinations().chunks(2).map(|c| c.iter().any(|p| !p.is_empty())).collect(),
            state: self.model.state(),
        }
    }

    fn pair(&self, text: &str) -> Result<usize, String> {
        parse_pair(text, self.model.pair_count(), self.model.channels()).ok_or_else(|| format!("There is no output “{text}”."))
    }

    /// Runs one command; the answer for "ok …" or the error message.
    fn handle(&mut self, line: &str) -> Result<String, String> {
        let (command, rest) = line.split_once(' ').unwrap_or((line, ""));
        let rest = rest.trim();
        match command {
            // For windows.
            "poll" => {
                let meters = self.engine.as_ref().map(|e| e.meters.take()).unwrap_or_default();
                let levels: Vec<String> = meters.iter().map(|m| format!("{m:.4}")).collect();
                Ok(format!("{} {}", self.revision, levels.join(" ")))
            }
            "snapshot" => json::to_string(&self.snapshot()).map_err(|e| e.to_string()),
            "set-state" => {
                let state: State = json::from_str(rest).map_err(|e| e.to_string())?;
                self.model.apply_state(state);
                self.changed();
                Ok(self.revision.to_string())
            }
            "clear-message" => {
                self.message = None;
                self.revision += 1;
                Ok(String::new())
            }
            // Also for the command line.
            "start" => {
                self.start();
                self.message.clone().filter(|_| self.engine.is_none()).map_or(Ok(String::new()), Err)
            }
            "stop" => {
                self.stop();
                Ok(String::new())
            }
            "status" => Ok(format!(
                "{} · {} output(s) · {}",
                if self.engine.is_some() { "running" } else { "stopped" },
                self.model.pair_count(),
                if self.model.scene_name.is_empty() { "no scene" } else { &self.model.scene_name },
            )),
            "rescan" => {
                self.devices = Engine::devices();
                self.find_system_output();
                let destinations = self.destinations();
                if let Some(engine) = &mut self.engine {
                    engine.connect(&destinations);
                }
                self.browser = None;
                self.lv2_world = None; // read again (new plugins); loaded ones keep theirs
                self.clap_host.rescan();
                self.revision += 1;
                Ok(String::new())
            }
            "add-output" => {
                // add-output [<channel> <device>]: a new pair; without: the next free channels.
                let target = match rest.split_once(' ') {
                    Some((channel, device)) => OutputTarget { device: device.trim().to_string(), channel: channel.parse().map_err(|_| "add-output [<channel> <device>]")? },
                    None => self.next_free_output(),
                };
                let pair = self.model.add_output(target);
                self.changed();
                Ok(self.model.pair_label(pair))
            }
            "rules" => json::to_string(&self.rules).map_err(|e| e.to_string()),
            "set-rules" => {
                self.rules = json::from_str(rest).map_err(|e| e.to_string())?;
                self.save_settings();
                self.sync_pair_sinks();
                self.apply_rules();
                Ok(String::new())
            }
            "streams" => {
                let outputs = self.model.pair_count();
                let streams: Vec<StreamInfo> = crate::pipewire::streams()
                    .into_iter()
                    .filter(|s| !s.is_ours())
                    .map(|s| StreamInfo { id: s.id, output: crate::rules::target(&self.rules, &s.properties, outputs), properties: s.properties })
                    .collect();
                json::to_string(&streams).map_err(|e| e.to_string())
            }
            "default-outputs" => {
                // The outputs set up anew from the defaults.
                let targets = self.default_outputs();
                self.model.set_outputs(targets);
                self.changed();
                Ok(String::new())
            }
            "output-defaults" => {
                // output-defaults all | main-only | main system | main <channel> <device>
                match rest.split_once(' ').unwrap_or((rest, "")) {
                    ("all", _) => self.output_defaults.only_main = false,
                    ("main-only", _) => self.output_defaults.only_main = true,
                    ("main", "system") => self.output_defaults.main = None,
                    ("main", target) => {
                        let (channel, device) = target.split_once(' ').ok_or("output-defaults main system | <channel> <device>")?;
                        let channel = channel.parse().map_err(|_| "output-defaults main <channel> <device>")?;
                        self.output_defaults.main = Some(OutputTarget { device: device.trim().to_string(), channel });
                    }
                    _ => return Err("output-defaults all | main-only | main system | main <channel> <device>".into()),
                }
                self.save_settings();
                Ok(String::new())
            }
            "remove-output" => {
                let pair = self.pair(rest)?;
                if !self.model.remove_output(pair) {
                    return Err("The first output stays.".into());
                }
                crate::rules::output_removed(&mut self.rules, pair);
                self.save_settings();
                self.pair_sinks.clear(); // numbered by pair: made anew
                self.changed();
                self.sync_pair_sinks();
                self.apply_rules();
                Ok(String::new())
            }
            "output" => {
                // output <pair> system | <channel> <device>
                let (pair, target) = rest.split_once(' ').ok_or("output <pair> system | <channel> <device>")?;
                let pair = self.pair(pair)?;
                let target = match target.trim().split_once(' ') {
                    _ if target.trim() == "system" => OutputTarget::system(),
                    Some((channel, device)) => OutputTarget { device: device.trim().to_string(), channel: channel.parse().map_err(|_| "output <pair> system | <channel> <device>")? },
                    None => return Err("output <pair> system | <channel> <device>".into()),
                };
                self.model.outputs[pair] = target;
                self.changed();
                Ok(String::new())
            }
            "default" => {
                self.make_default = rest != "off";
                if let Some(sink) = &mut self.sink {
                    if self.make_default {
                        sink.make_default()?;
                    } else {
                        sink.restore_default();
                    }
                }
                self.save_settings();
                Ok(String::new())
            }
            "appearance" => {
                let mut words = rest.split_whitespace();
                match (words.next(), words.next()) {
                    (Some("glass"), _) => self.appearance.glass = true,
                    (Some("classic"), _) => self.appearance.glass = false,
                    (Some("transparent"), value) => self.appearance.transparent = value != Some("off"),
                    (Some("opacity"), Some(value)) => {
                        self.appearance.opacity = value.parse::<f32>().map_err(|_| "opacity 0.15 … 1")?.clamp(0.15, 1.0)
                    }
                    _ => return Err("appearance glass | classic | transparent on|off | opacity <0.15…1>".into()),
                }
                self.save_settings();
                Ok(String::new())
            }
            "list" => match rest {
                "scenes" => Ok(Folders::list(&self.folders.scenes, SCENE_EXTENSION).join("\n")),
                "chains" => Ok(Folders::list(&self.folders.chains, CHAIN_EXTENSION).join("\n")),
                "devices" => Ok(self.devices.iter().map(|d| format!("{} ({} ch)", d.name, d.ports.len())).collect::<Vec<_>>().join("\n")),
                "plugins" => {
                    let entries = self.browser_entries().to_vec();
                    json::to_string(&entries).map_err(|e| e.to_string())
                }
                "jsfx" => Ok(jsfx_files(&self.folders.jsfx).iter().map(|(name, path)| format!("{name}\t{path}")).collect::<Vec<_>>().join("\n")),
                "outputs" => Ok((0..self.model.pair_count())
                    .map(|p| {
                        let t = &self.model.outputs[p];
                        let target = if t.is_system() { format!("system output ({})", self.system_device) } else { t.device.clone() };
                        format!("{}\t{target} {}/{}", self.model.pair_label(p), t.channel + 1, t.channel + 2)
                    })
                    .collect::<Vec<_>>()
                    .join("\n")),
                _ => Err("list scenes | chains | devices | outputs | jsfx".into()),
            },
            "scene" => {
                let path = self.folders.scenes.join(format!("{rest}.{SCENE_EXTENSION}"));
                let notice = self.model.load_scene_file(&path).map_err(|e| format!("“{rest}” couldn't be loaded: {e}"))?;
                self.message = notice.clone();
                self.loaded_chains.clear();
                self.changed();
                Ok(notice.unwrap_or_default())
            }
            "save-scene" => {
                if rest.is_empty() {
                    return Err("The scene needs a name.".into());
                }
                self.model.scene_name = rest.to_string();
                self.pull_plugin_values();
                self.pull_plugin_states();
                write_file(&self.folders.scenes.join(Scene::file_name(rest)), &self.model.scene())?;
                self.changed();
                Ok(String::new())
            }
            "chain" | "save-chain" => {
                let (pair, name) = rest.split_once(' ').ok_or("chain <output> <name>")?;
                let pair = self.pair(pair)?;
                let name = name.trim();
                if command == "save-chain" {
                    if name.is_empty() {
                        return Err("The chain needs a name.".into());
                    }
                    self.pull_plugin_values();
                    self.pull_plugin_states();
                    self.model.save_chain_file(pair, name, &self.folders.chains)?;
                    self.remember_chain(pair, name);
                    return Ok(String::new());
                }
                let path = self.folders.chains.join(format!("{name}.{CHAIN_EXTENSION}"));
                let notice = self.model.load_chain_file(pair, &path).map_err(|e| format!("“{name}” couldn't be loaded: {e}"))?;
                self.message = notice.clone();
                self.changed();
                self.remember_chain(pair, name);
                Ok(notice.unwrap_or_default())
            }
            "delete-chain" => {
                let path = self.folders.chains.join(format!("{rest}.{CHAIN_EXTENSION}"));
                std::fs::remove_file(&path).map_err(|e| format!("“{rest}” couldn't be deleted: {e}"))?;
                self.loaded_chains.retain(|_, (name, _)| name != rest);
                self.revision += 1;
                Ok(String::new())
            }
            "rename-chain" => {
                // Old and new name separated by a tab (names may contain spaces).
                let (old, new) = rest.split_once('\t').ok_or("rename-chain <old><TAB><new>")?;
                let new = new.trim();
                if new.is_empty() || new.contains('/') {
                    return Err("Choose another name.".into());
                }
                let from = self.folders.chains.join(format!("{old}.{CHAIN_EXTENSION}"));
                let to = self.folders.chains.join(format!("{new}.{CHAIN_EXTENSION}"));
                if to.exists() {
                    return Err(format!("There already is a chain “{new}”."));
                }
                let text = std::fs::read_to_string(&from).map_err(|e| format!("“{old}”: {e}"))?;
                let mut chain: masterchain_core::chain::ChainPreset = json::from_str(&text).map_err(|e| e.to_string())?;
                chain.name = new.to_string();
                std::fs::write(&to, json::update(&text, &chain).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
                let _ = std::fs::remove_file(&from);
                for (name, _) in self.loaded_chains.values_mut() {
                    if name == old {
                        *name = new.to_string();
                    }
                }
                self.revision += 1;
                Ok(String::new())
            }
            "bypass" => {
                let pair = self.pair(rest.split_whitespace().next().unwrap_or(""))?;
                let value = match rest.split_whitespace().nth(1) {
                    Some("on") => true,
                    Some("off") => false,
                    _ => !self.model.chain_bypassed[pair],
                };
                self.model.chain_bypassed[pair] = value;
                self.changed();
                Ok(String::new())
            }
            "add" => {
                let (pair, what) = rest.split_once(' ').ok_or("add <output> eq | <JSFX name or path>")?;
                let pair = self.pair(pair)?;
                let what = what.trim();
                let added = if what.eq_ignore_ascii_case("eq") {
                    self.model.add_eq(pair)
                } else if let Some(id) = what.strip_prefix("clap:") {
                    let name = self.browser_entries().iter().find(|e| e.kind == "clap" && e.id == id).map(|e| e.name.clone());
                    let name = name.ok_or_else(|| format!("The CLAP plugin {id} isn't installed."))?;
                    self.model.add_clap(pair, id, &name)
                } else if let Some(uri) = what.strip_prefix("lv2:") {
                    let name = self.browser_entries().iter().find(|e| e.kind == "lv2" && e.id == uri).map(|e| e.name.clone());
                    let name = name.ok_or_else(|| format!("The LV2 plugin {uri} isn't installed."))?;
                    self.model.add_lv2(pair, uri, &name)
                } else {
                    let files = jsfx_files(&self.folders.jsfx);
                    let path = files
                        .iter()
                        .find(|(name, path)| name == what || path == what)
                        .or_else(|| files.iter().find(|(name, _)| name.rsplit('/').next() == Some(what)))
                        .map(|(_, path)| path.clone())
                        .or_else(|| Path::new(what).is_file().then(|| what.to_string()))
                        .ok_or_else(|| format!("There is no JSFX effect “{what}”."))?;
                    self.model.add_jsfx(pair, &path)
                };
                added.ok_or("The chain is full.")?;
                self.changed();
                let id = self.model.chains[pair].last().map(|s| s.id);
                match id.and_then(|id| self.plugin_errors.get(&id).cloned()) {
                    Some(error) => {
                        let last = self.model.chains[pair].len() - 1;
                        self.model.remove_slot(pair, last);
                        self.changed();
                        Err(error)
                    }
                    None => Ok(String::new()),
                }
            }
            "remove" => {
                let (pair, n) = rest.split_once(' ').ok_or("remove <output> <n>")?;
                let pair = self.pair(pair)?;
                let index = n.trim().parse::<usize>().ok().filter(|&i| i >= 1 && i <= self.model.chains[pair].len()).ok_or("No such effect.")?;
                self.model.remove_slot(pair, index - 1);
                self.changed();
                Ok(String::new())
            }
            "clap-gui" => {
                // clap-gui <slot> open|close [<DISPLAY of the asking window>]
                let mut words = rest.split_whitespace();
                let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("clap-gui <slot> open|close")?;
                let action = words.next().unwrap_or("open");
                if let Some(display) = words.next() {
                    if std::env::var_os("DISPLAY").is_none() {
                        std::env::set_var("DISPLAY", display); // started without one (e.g. systemd)
                    }
                }
                if let Some(bridge) = self.bridges.get(&slot).cloned() {
                    let pair = self.model.chains.iter().position(|c| c.iter().any(|s| s.id == slot)).unwrap_or(0);
                    let title = format!("{} – {}", bridge.info.name, self.model.pair_label(pair));
                    bridge.request(&format!("clap-gui {action} {title}"))?;
                    self.revision += 1;
                    return Ok(String::new());
                }
                let (_, plugin) = self.clap.get(&slot).ok_or("No such CLAP effect.")?;
                if action == "close" {
                    plugin.close_gui();
                } else {
                    let pair = self.model.chains.iter().position(|c| c.iter().any(|s| s.id == slot)).unwrap_or(0);
                    plugin.open_gui(&format!("{} – {}", plugin.name, self.model.pair_label(pair)))?;
                }
                self.revision += 1;
                Ok(String::new())
            }
            "lv2-values" | "lv2-outputs" if self.bridges.contains_key(&rest.parse().unwrap_or_default()) => {
                self.bridges[&rest.parse::<Uuid>().unwrap_or_default()].request(command)
            }
            "lv2-values" => {
                // Control values (symbol=value) and output values (#port=value).
                let slot: Uuid = rest.parse().map_err(|_| "lv2-values <slot>")?;
                let plugin = &self.lv2.get(&slot).ok_or("No such LV2 effect.")?.1;
                let controls = plugin.values().into_iter().map(|(s, v)| format!("{s}={v}"));
                let outputs = plugin.output_values().into_iter().map(|(p, v)| format!("#{p}={v}"));
                Ok(controls.chain(outputs).collect::<Vec<_>>().join(" "))
            }
            "lv2-set" => {
                // From a plugin window: set directly (no new configuration, it comes often).
                let mut words = rest.split_whitespace();
                let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("lv2-set <slot> <symbol> <value>")?;
                let symbol = words.next().ok_or("lv2-set <slot> <symbol> <value>")?;
                let value: f32 = words.next().and_then(|w| w.parse().ok()).ok_or("lv2-set <slot> <symbol> <value>")?;
                match self.bridges.get(&slot) {
                    Some(bridge) => {
                        bridge.request(&format!("lv2-set {symbol} {value}"))?;
                    }
                    None => self.lv2.get(&slot).ok_or("No such LV2 effect.")?.1.set(symbol, value),
                }
                for slot_ in self.model.chains.iter_mut().flatten().filter(|s| s.id == slot) {
                    if let EffectKind::Lv2 { controls, .. } = &mut slot_.kind {
                        controls.insert(symbol.to_string(), value);
                    }
                }
                self.revision += 1;
                self.save_due.get_or_insert_with(|| Instant::now() + AUTOSAVE);
                Ok(String::new())
            }
            "lv2-outputs" => {
                let slot: Uuid = rest.parse().map_err(|_| "lv2-outputs <slot>")?;
                let plugin = self.lv2.get(&slot).ok_or("No such LV2 effect.")?;
                Ok(plugin.1.output_values().iter().map(|(p, v)| format!("{p}={v}")).collect::<Vec<_>>().join(" "))
            }
            "separate" => {
                // separate <output> <n> on|off: the n-th effect in a process of its own.
                let mut words = rest.split_whitespace();
                let pair = self.pair(words.next().unwrap_or(""))?;
                let index = words.next().and_then(|n| n.parse::<usize>().ok()).filter(|&i| i >= 1 && i <= self.model.chains[pair].len()).ok_or("separate <output> <n> on|off")?;
                self.model.chains[pair][index - 1].separate_process = words.next() != Some("off");
                self.changed();
                Ok(String::new())
            }
            "restart" => {
                // An effect whose process crashed: a new one.
                let slot: Uuid = rest.parse().map_err(|_| "restart <slot>")?;
                self.bridges.remove(&slot);
                self.plugin_errors.remove(&slot);
                self.changed();
                Ok(String::new())
            }
            "check-pair" => self.pair(rest).map(|p| p.to_string()),
            _ => Err(format!("Unknown command “{command}”.")),
        }
    }
}

/// JSFX effects in the folders (recursive), as (name relative to its folder, path).
pub fn jsfx_files(folders: &[PathBuf]) -> Vec<(String, String)> {
    fn walk(dir: &Path, root: &Path, depth: usize, out: &mut Vec<(String, String)>) {
        let Ok(entries) = std::fs::read_dir(dir) else { return };
        let mut entries: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
        entries.sort();
        for path in entries {
            let hidden = path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.'));
            if hidden {
                continue;
            }
            if path.is_dir() {
                if depth < 4 {
                    walk(&path, root, depth + 1, out);
                }
            } else if masterchain_ysfx::is_jsfx_file(&path) {
                let name = path.strip_prefix(root).unwrap_or(&path).to_string_lossy().into_owned();
                out.push((name, path.to_string_lossy().into_owned()));
            }
        }
    }
    let mut files = Vec::new();
    for folder in folders {
        walk(folder, folder, 0, &mut files);
    }
    files
}

/// What a window shows of a loaded JSFX.
pub(crate) fn info_jsfx(slot: Uuid, path: &str, fx: &Jsfx) -> PluginInfo {
    PluginInfo {
        factory_presets: Some(format!("{path}.rpl")).filter(|p| Path::new(p).is_file()),
        slot,
        name: fx.info.name.clone(),
        author: fx.info.author.clone(),
        sliders: fx
            .info
            .sliders
            .iter()
            .filter(|s| s.visible)
            .map(|s| SliderInfo {
                index: s.index,
                name: s.name.clone(),
                default: s.default,
                min: s.min,
                max: s.max,
                step: s.step,
                choices: s.choices.clone(),
                ..Default::default()
            })
            .collect(),
        gfx: fx.info.gfx,
        ..Default::default()
    }
}

/// What a window shows of a loaded LV2 plugin.
pub(crate) fn info_lv2(slot: Uuid, plugin: &masterchain_lv2::Plugin) -> PluginInfo {
    PluginInfo {
        slot,
        name: plugin.name.clone(),
        sliders: plugin
            .controls
            .iter()
            .enumerate()
            .map(|(i, c)| SliderInfo {
                index: i as u32,
                symbol: c.symbol.clone(),
                name: c.name.clone(),
                default: c.default as f64,
                min: c.min as f64,
                max: c.max as f64,
                step: if c.integer { 1.0 } else { 0.0 },
                choices: c.choices.iter().map(|(_, l)| l.clone()).collect(),
                choice_values: c.choices.iter().map(|(v, _)| *v as f64).collect(),
                toggle: c.toggled,
                log: c.logarithmic,
            })
            .collect(),
        ..Default::default()
    }
}

/// What a window shows of a loaded CLAP plugin.
pub(crate) fn info_clap(slot: Uuid, plugin: &masterchain_clap::Plugin) -> PluginInfo {
    PluginInfo {
        slot,
        name: plugin.name.clone(),
        sliders: plugin
            .params
            .iter()
            .map(|p| SliderInfo {
                index: p.id,
                // A real group ("Filter/Envelope"), not an internal name some plugins put there.
                name: if p.module.contains(['/', ' ']) { format!("{} · {}", p.module, p.name) } else { p.name.clone() },
                default: p.default,
                min: p.min,
                max: p.max,
                step: if p.stepped { 1.0 } else { 0.0 },
                choices: p.choices.clone(),
                ..Default::default()
            })
            .collect(),
        has_window: plugin.has_gui(),
        window_open: plugin.gui_open(),
        ..Default::default()
    }
}

/// A JSFX's name (`desc:`) and author (`author:`) from the top of its file.
fn jsfx_header(path: &Path) -> (Option<String>, Option<String>) {
    let Ok(mut file) = std::fs::File::open(path) else { return (None, None) };
    let mut head = vec![0u8; 4096];
    let n = std::io::Read::read(&mut file, &mut head).unwrap_or(0);
    let text = String::from_utf8_lossy(&head[..n]);
    let field = |key: &str| {
        text.lines()
            .find_map(|l| l.trim_start().strip_prefix(key))
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
    };
    (field("desc:"), field("author:"))
}

/// The effect's file on this machine: as saved, or – for a file saved on another machine (e.g.
/// a Mac) – the same file in one of the JSFX folders.
pub fn resolve_jsfx(path: &str, folders: &[PathBuf]) -> String {
    if Path::new(path).exists() {
        return path.to_string();
    }
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    // The longest tail that exists in a folder ("Effects/Category/Name" → "Category/Name" …).
    for start in 0..parts.len() {
        let tail = parts[start..].join("/");
        for folder in folders {
            let candidate = folder.join(&tail);
            if candidate.is_file() {
                return candidate.to_string_lossy().into_owned();
            }
        }
    }
    path.to_string()
}

impl Folders {
    pub fn settings(&self) -> std::path::PathBuf {
        migrated(self.current.with_file_name("settings.cson"), &self.current.with_file_name("settings.json"))
    }
}

// --- JSFX graphics ------------------------------------------------------------------------
//
// ysfx wants all graphics calls on one dedicated thread, in the process that runs the effect.
// Windows ask for a frame with their size and input; the thread runs @gfx and writes the
// pixels (BGRA) to a file in the runtime directory (memory), which the window shows.

struct GfxJob {
    slot: Uuid,
    fx: Arc<Jsfx>,
    input: masterchain_ysfx::GfxInput,
    reply: std::sync::mpsc::Sender<Result<String, String>>,
}

static GFX: std::sync::OnceLock<Mutex<std::sync::mpsc::Sender<GfxJob>>> = std::sync::OnceLock::new();

/// Effects with a menu open (gfx_showmenu), waiting for the window's choice.
static GFX_MENUS: std::sync::OnceLock<Mutex<HashMap<Uuid, std::sync::mpsc::Sender<i32>>>> = std::sync::OnceLock::new();

/// `gfx-menu <slot> <choice>`: the item chosen in an effect's menu (0: none).
pub(crate) fn gfx_menu_choice(args: &str) -> Result<String, String> {
    let mut words = args.split_whitespace();
    let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("gfx-menu <slot> <choice>")?;
    let choice: i32 = words.next().and_then(|w| w.parse().ok()).unwrap_or(0);
    let waiting = GFX_MENUS.get_or_init(Default::default).lock().unwrap().remove(&slot);
    match waiting {
        Some(tx) => {
            let _ = tx.send(choice);
            Ok(String::new())
        }
        None => Err("No menu is open for this effect.".into()),
    }
}

pub fn gfx_file(slot: Uuid) -> PathBuf {
    crate::control::socket_path().with_file_name(format!("masterchain-gfx-{slot}.bgra"))
}

fn gfx_thread(jobs: std::sync::mpsc::Receiver<GfxJob>) {
    struct Canvas {
        canvas: masterchain_ysfx::GfxCanvas,
        fx: std::sync::Weak<Jsfx>,
        used: Instant,
    }
    let mut canvases: HashMap<Uuid, Canvas> = HashMap::new();
    while let Ok(job) = jobs.recv() {
        let entry = canvases.entry(job.slot).or_insert_with(|| Canvas { canvas: Default::default(), fx: Arc::downgrade(&job.fx), used: Instant::now() });
        if !std::ptr::eq(entry.fx.as_ptr(), Arc::as_ptr(&job.fx)) {
            // The effect was loaded again: a new canvas has to be set up.
            *entry = Canvas { canvas: Default::default(), fx: Arc::downgrade(&job.fx), used: Instant::now() };
        }
        entry.used = Instant::now();
        // A menu the effect opens is sent to the window as the answer to this request; the
        // frame then waits for the choice (gfx-menu), and the next request gets the picture.
        let mut reply = Some(job.reply.clone());
        let slot = job.slot;
        let changed = job.fx.gfx_frame_with_menu(&mut entry.canvas, &job.input, &mut |spec, x, y| {
            let Some(reply) = reply.take() else { return 0 };
            let (tx, rx) = std::sync::mpsc::channel();
            GFX_MENUS.get_or_init(Default::default).lock().unwrap().insert(slot, tx);
            let _ = reply.send(Ok(format!("menu {x} {y} {spec}")));
            let choice = rx.recv_timeout(Duration::from_secs(120)).unwrap_or(0);
            GFX_MENUS.get_or_init(Default::default).lock().unwrap().remove(&slot);
            choice
        });
        if reply.is_none() {
            continue; // answered with the menu
        }
        let path = gfx_file(job.slot);
        let result = if changed || !path.exists() {
            std::fs::write(&path, &entry.canvas.pixels).map_err(|e| e.to_string())
        } else {
            Ok(())
        };
        let (w, h) = (entry.canvas.width, entry.canvas.height);
        let fps = job.fx.gfx_framerate();
        drop(job.fx);
        let _ = job.reply.send(result.map(|_| format!("{w} {h} {} {fps} {}", changed as u8, path.display())));
        // Canvases of windows that went away.
        canvases.retain(|slot, c| {
            let keep = c.used.elapsed() < Duration::from_secs(30) && c.fx.strong_count() > 0;
            if !keep {
                let _ = std::fs::remove_file(gfx_file(*slot));
            }
            keep
        });
    }
}

/// `gfx <slot> <width> <height> <scale> <x> <y> <buttons> <mods> <wheel> <hwheel> <focused>
/// <over> [<mods>:<key>:<0|1> …]` → `<width> <height> <changed> <fps> <file>`
pub(crate) fn gfx_request(args: &str, find: &dyn Fn(Uuid) -> Option<Arc<Jsfx>>) -> Result<String, String> {
    let words: Vec<&str> = args.split_whitespace().collect();
    if words.len() < 12 {
        return Err("gfx: not enough arguments".into());
    }
    let slot: Uuid = words[0].parse().map_err(|_| "gfx: bad slot")?;
    let num = |i: usize| words[i].parse::<f64>().unwrap_or(0.0);
    let keys = words[12..]
        .iter()
        .filter_map(|k| {
            let mut parts = k.split(':');
            Some((parts.next()?.parse().ok()?, parts.next()?.parse().ok()?, parts.next()? == "1"))
        })
        .collect();
    let input = masterchain_ysfx::GfxInput {
        width: num(1) as u32,
        height: num(2) as u32,
        scale: num(3),
        mouse_x: num(4) as i32,
        mouse_y: num(5) as i32,
        buttons: num(6) as u32,
        mods: num(7) as u32,
        wheel: num(8),
        hwheel: num(9),
        focused: words[10] == "1",
        mouse_over: words[11] == "1",
        keys,
    };
    let fx = find(slot).ok_or("gfx: no such effect")?;
    let (reply, answer) = std::sync::mpsc::channel();
    GFX.get().ok_or("gfx: not running")?.lock().unwrap().send(GfxJob { slot, fx, input, reply }).map_err(|e| e.to_string())?;
    answer.recv().map_err(|e| e.to_string())?
}

/// The process an effect runs in, if it has its own (by the slot at the start of `args`).
fn bridge_of(service: &Mutex<Service>, args: &str) -> Option<Arc<crate::bridge::Bridge>> {
    let slot: Uuid = args.split_whitespace().next()?.parse().ok()?;
    service.lock().unwrap().bridges.get(&slot).cloned()
}

/// Starts the JSFX graphics thread (once).
pub(crate) fn start_gfx_thread() {
    if GFX.get().is_some() {
        return;
    }
    let (gfx_jobs, gfx_receiver) = std::sync::mpsc::channel();
    if GFX.set(Mutex::new(gfx_jobs)).is_ok() {
        let _ = std::thread::Builder::new().name("jsfx-gfx".into()).spawn(move || gfx_thread(gfx_receiver));
    }
}

fn serve(stream: UnixStream, service: Arc<Mutex<Service>>, quit: Arc<AtomicBool>) {
    let Ok(mut writer) = stream.try_clone() else { return };
    let mut reader = BufReader::new(stream);
    while let Ok(Some(line)) = read_message(&mut reader) {
        let answer = if line.trim() == "quit" {
            quit.store(true, Ordering::SeqCst);
            Ok(String::new())
        } else if let Some(args) = line.strip_prefix("gfx-menu ") {
            // To the effect's own process, if it runs in one.
            match bridge_of(&service, args) {
                Some(bridge) => bridge.request(&line),
                None => gfx_menu_choice(args),
            }
        } else if let Some(args) = line.strip_prefix("gfx ") {
            // Without holding the service during the frame.
            match bridge_of(&service, args) {
                Some(bridge) => bridge.request(&line),
                None => gfx_request(args, &|slot| service.lock().unwrap().jsfx.get(&slot).map(|(_, fx)| fx.clone())),
            }
        } else {
            service.lock().unwrap().handle(line.trim())
        };
        let text = match answer {
            Ok(text) => format!("ok {text}"),
            Err(text) => format!("error {text}"),
        };
        if write_message(&mut writer, &text).is_err() {
            break;
        }
    }
}

/// Runs the service until "quit" or a termination signal.
pub fn run() -> Result<(), String> {
    let path = socket_path();
    if UnixStream::connect(&path).is_ok() {
        return Err("MasterChain is already running in the background.".into());
    }
    let _ = std::fs::remove_file(&path); // left over from a crash
    let listener = UnixListener::bind(&path).map_err(|e| format!("{}: {e}", path.display()))?;

    let quit = Arc::new(AtomicBool::new(false));
    {
        let quit = quit.clone();
        ctrlc::set_handler(move || quit.store(true, Ordering::SeqCst)).map_err(|e| e.to_string())?;
    }
    start_gfx_thread();
    let service = Arc::new(Mutex::new(Service::new()));
    {
        let (service, quit) = (service.clone(), quit.clone());
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let (service, quit) = (service.clone(), quit.clone());
                std::thread::spawn(move || serve(stream, service, quit));
            }
        });
    }
    while !quit.load(Ordering::SeqCst) {
        std::thread::sleep(Duration::from_millis(200));
        let mut s = service.lock().unwrap();
        s.check_bridges();
        let announced = s.server_changed.swap(false, Ordering::Relaxed);
        s.watch_default_output(announced);
        if announced || s.last_input_check.elapsed() >= Duration::from_secs(3) {
            s.check_input();
        }
        // New applications (PipeWire announces them) go where the rules say.
        if announced || s.last_rules_check.elapsed() >= Duration::from_secs(10) {
            s.apply_rules();
        }
        if s.save_due.is_some_and(|t| Instant::now() >= t) {
            s.save();
        }
    }
    let mut s = service.lock().unwrap();
    s.save();
    // Applications routed by rules back to the main input first, then all to the card.
    s.pair_sinks.clear();
    s.stop();
    let _ = std::fs::remove_file(&path);
    let prefix = "masterchain-gfx-";
    for entry in std::fs::read_dir(path.parent().unwrap_or(Path::new("."))).into_iter().flatten().flatten() {
        if entry.file_name().to_string_lossy().starts_with(prefix) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
    Ok(())
}
