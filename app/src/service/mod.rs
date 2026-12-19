//! The background service (`masterchain daemon`): owns the setup, the engine and the virtual
//! output, saves the setup and answers windows and the command line over the control socket.
//! Runs without any window.

mod commands;
mod gfx;
mod plugins;
pub(crate) mod remote;

pub(crate) use gfx::*;
pub(crate) use plugins::*;
use crate::control::{read_message, socket_path, write_message};
use crate::engine::{Device, Engine};
use crate::model::{parse_pair, write_file, Folders, Model, State};
use masterchain_core::scene::OutputTarget;
use crate::pipewire::VirtualSink;
use crate::theme::Appearance;
use masterchain_core::effects::EffectKind;
use masterchain_core::json;
use masterchain_core::json::Opaque;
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
    /// The latency the plugin declares, in frames.
    #[serde(default)]
    pub latency: u32,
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
    /// Where the mixes' inputs come from (the system's default input).
    #[serde(default)]
    pub capture_device: String,
    /// Its input channels (by name).
    #[serde(default)]
    pub capture_channels: Vec<String>,
    #[serde(default)]
    pub safety: Safety,
    #[serde(default)]
    pub prefs: Prefs,
    /// The engine's sample rate (for latencies in ms).
    #[serde(default)]
    pub sample_rate: f64,
    /// Undo/redo steps there are.
    #[serde(default)]
    pub can_undo: bool,
    #[serde(default)]
    pub can_redo: bool,
    #[serde(default)]
    pub remote: remote::RemoteSettings,
    /// The MIDI controls learned ("control → address").
    #[serde(default)]
    pub midi_controls: Vec<(String, String)>,
    pub state: State,
}

/// How the engine is doing (`engine-status`), for the status line.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineStatus {
    /// JACK's DSP load (percent).
    pub cpu: f32,
    /// Dropouts since the engine started.
    pub xruns: u64,
    pub block: usize,
    pub rate: f64,
    /// The period plus the longest delay compensation (ms).
    pub latency_ms: f64,
    /// Output pairs whose interface is gone.
    pub missing: Vec<usize>,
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
    /// Remote control (OSC).
    #[serde(default)]
    remote: remote::RemoteSettings,
    #[serde(default)]
    safety: Safety,
    #[serde(default)]
    prefs: Prefs,
}

/// The settings window's preferences (as the Mac's Settings: mixer, effects, windows, colors).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Prefs {
    /// Short-term loudness (LUFS) below the faders.
    pub show_loudness: bool,
    /// Sources' meters with RMS and loudness.
    pub source_meter_detail: bool,
    /// How often the windows redraw meters (frames per second).
    pub meter_fps: u32,
    /// Fewer frames for meters and plugin graphics.
    pub reduce_graphics: bool,
    /// The browser lists only JSFX that process audio.
    #[serde(rename = "hideNonAudioJSFX")]
    pub hide_non_audio_jsfx: bool,
    /// Further folders looked in for JSFX and CLAP effects.
    #[serde(rename = "jsfxFolders")]
    pub jsfx_folders: Vec<String>,
    #[serde(rename = "clapFolders")]
    pub clap_folders: Vec<String>,
    /// Mixer: added to the faders' usual height, strip widths by key, idle sources hidden.
    pub fader_extra: f32,
    pub strip_widths: std::collections::BTreeMap<String, f32>,
    pub hide_idle_sources: bool,
    /// Colors by output pair (RGB), and whether strips and rows show them.
    pub color_by_pair: bool,
    pub pair_colors: Vec<[u8; 3]>,
    /// Delay compensation (ms): per interface (device name; "" the system output), and per
    /// output pair on top ("device:channel").
    pub device_delays: std::collections::BTreeMap<String, f64>,
    pub output_delays: std::collections::BTreeMap<String, f64>,
    /// An interface gone: its outputs play on the fallback interface (its channels in turn;
    /// "" the system output's device) until it is back.
    pub fallback: bool,
    pub fallback_device: String,
    /// The desktop's volume keys (they change MasterChain's input) set the outputs that follow
    /// them instead; with a notice showing the level.
    pub volume_keys: bool,
    pub volume_notice: bool,
    /// Outputs' volumes on the interfaces' own level (their PipeWire sink) where they have one,
    /// not in MasterChain.
    pub hardware_volume: bool,
    /// Interfaces as one device of MasterChain's own (inside MasterChain only).
    pub combination: crate::combination::Combination,
    /// Which interface gives the clock: PipeWire decides ("pipewire"), or the first there of
    /// `clock_order` ("priority": its nodes' priority.driver, through a WirePlumber rule).
    pub clock_mode: String,
    pub clock_order: Vec<String>,
    /// Closing the main window: "ask", "keepRunning" (the service plays on) or "quit".
    pub close_behavior: String,
}

impl Default for Prefs {
    fn default() -> Self {
        Self {
            show_loudness: true,
            source_meter_detail: true,
            meter_fps: 25,
            reduce_graphics: false,
            hide_non_audio_jsfx: false,
            jsfx_folders: Vec::new(),
            clap_folders: Vec::new(),
            fader_extra: 0.0,
            strip_widths: Default::default(),
            hide_idle_sources: false,
            color_by_pair: false,
            pair_colors: Vec::new(),
            device_delays: Default::default(),
            output_delays: Default::default(),
            fallback: true,
            fallback_device: String::new(),
            volume_keys: true,
            volume_notice: true,
            hardware_volume: false,
            close_behavior: "ask".into(),
            combination: Default::default(),
            clock_mode: "pipewire".into(),
            clock_order: Vec::new(),
        }
    }
}

impl Prefs {
    /// The frames per second meters are drawn at.
    pub fn frame_rate(&self) -> u32 {
        if self.reduce_graphics {
            self.meter_fps.min(10)
        } else {
            self.meter_fps.clamp(5, 60)
        }
    }
}

/// Safety mute (as on the Mac): an output whose level goes over the limit goes silent at once,
/// until let play again.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Safety {
    pub mute: bool,
    /// dBFS.
    pub limit_db: f64,
}

impl Default for Safety {
    fn default() -> Self {
        Self { mute: true, limit_db: 6.0 }
    }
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
    /// A sink's volume changed (the volume keys).
    sink_changed: Arc<AtomicBool>,
    /// Sinks whose level MasterChain set (hardware volume) and what it set last.
    hardware_levels: HashMap<String, Vec<f64>>,
    rules: Vec<crate::rules::Rule>,
    /// Sinks of MasterChain's own for outputs that rules send applications to, by pair.
    pair_sinks: HashMap<usize, crate::pipewire::PairSink>,
    /// Sinks of MasterChain's own for the applications the mixes take, by application.
    /// Per captured application: its sink and its channels.
    app_sinks: HashMap<String, (crate::pipewire::PairSink, usize)>,
    /// What the mixes take (applications, input channels) as last set up.
    mix_inputs: (Vec<String>, usize, Vec<usize>),
    /// Application launches (app#pid) already sent into mixes (once per launch).
    applied_launches: std::collections::HashSet<String>,
    /// The capture device's channels, and when they were looked up.
    capture_cache: (Option<Instant>, Vec<String>),
    last_rules_check: Instant,
    last_input_check: Instant,
    last_device_check: Instant,
    pub(crate) remote: remote::RemoteSettings,
    pub(crate) safety: Safety,
    pub(crate) prefs: Prefs,
    /// Undo/redo: the setups before (and after) changes, as `set-state` takes them.
    undo: Vec<String>,
    redo: Vec<String>,
    /// The setup as of the last change (what an undo step goes back to), and when it changed.
    last_state: Option<String>,
    last_change: Option<Instant>,
    /// The JSFX folders without the ones added in the settings.
    base_jsfx: Vec<PathBuf>,
    /// Learned MIDI controls, and the address the next one is learned for.
    midi_bindings: Vec<masterchain_core::control::MidiBinding>,
    learning: Option<String>,
}

impl Service {
    fn new() -> Self {
        let folders = Folders::new();
        // The whole state is one file, a scene: its settings under `allSettings`.
        let scene = std::fs::read_to_string(&folders.settings)
            .ok()
            .and_then(|t| masterchain_core::scene::from_file_text(&t, &folders.settings).ok());
        let settings = scene.as_ref().and_then(|s| s.all_settings.as_ref()).and_then(|v| v.decode::<Settings>().ok());
        let make_default = settings.as_ref().is_none_or(|s| s.make_default);
        let system_sink = settings.as_ref().and_then(|s| s.system_output.clone());
        let output_defaults = settings.as_ref().map(|s| s.output_defaults.clone()).unwrap_or_default();
        let rules = settings.as_ref().map(|s| s.rules.clone()).unwrap_or_default();
        let remote = settings.as_ref().map(|s| s.remote.clone()).unwrap_or_default();
        let safety = settings.as_ref().map(|s| s.safety).unwrap_or_default();
        let prefs = settings.as_ref().map(|s| s.prefs.clone()).unwrap_or_default();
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
            sink_changed: Arc::new(AtomicBool::new(false)),
            hardware_levels: HashMap::new(),
            rules,
            pair_sinks: HashMap::new(),
            app_sinks: HashMap::new(),
            mix_inputs: (Vec::new(), 0, Vec::new()),
            applied_launches: Default::default(),
            capture_cache: (None, Vec::new()),
            last_rules_check: Instant::now(),
            last_input_check: Instant::now(),
            last_device_check: Instant::now(),
            remote,
            safety,
            prefs,
            undo: Vec::new(),
            redo: Vec::new(),
            last_state: None,
            last_change: None,
            base_jsfx: Vec::new(),
            midi_bindings: Vec::new(),
            learning: None,
        };
        service.midi_bindings = remote::read_bindings(&service.folders);
        service.base_jsfx = service.folders.jsfx.clone();
        service.apply_folders();
        crate::pipewire::watch_server(service.server_changed.clone(), service.sink_changed.clone());
        let state = service.folders.settings.clone();
        if scene.is_some() {
            match service.model.load_scene_file(&state) {
                Ok(notice) => service.message = notice,
                Err(e) => service.message = Some(format!("The last setup couldn't be read: {e}")),
            }
        } else {
            service.fresh = true;
        }
        service.start();
        service.last_state = json::to_string(&service.model.state()).ok();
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
        // Applications reach outputs only through mixes now (as on the Mac).
        let wanted: std::collections::BTreeSet<usize> = Default::default();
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

    /// As on the Mac: an application a rule leaves out plays straight to the system output;
    /// one in a mix plays to its own sink (the mix takes it); one that starts playing in no
    /// mix goes – once per launch – into the mix its rule names, else into the mixes chosen
    /// for new applications. Taken out of a mix by hand, it plays as "Everything else".
    fn apply_rules(&mut self) {
        self.last_rules_check = Instant::now();
        if self.sink.is_none() {
            return;
        }
        use crate::rules::Target;
        let mixes: Vec<_> = self.model.mixes.iter().map(|m| (m.id, m.output_pairs())).collect();
        crate::rules::migrate(&mut self.rules, &mixes);
        let sinks = crate::pipewire::sink_names();
        let mix_ids: Vec<Uuid> = self.model.mixes.iter().map(|m| m.id).collect();
        let mut added = false;
        for stream in crate::pipewire::streams().into_iter().filter(|s| !s.is_ours()) {
            let current = sinks.get(&stream.sink).cloned().unwrap_or_default();
            let Some(app) = crate::pipewire::app_id(&stream.properties) else { continue };
            // A stream of more channels than its sources knew: they get its channels (each a
            // strip of its own, connected channel by channel).
            let wide = stream.channels.min(masterchain_core::mixer::MixSource::MAX_CHANNELS);
            for source in self.model.mixes.iter_mut().flat_map(|m| m.sources.iter_mut()) {
                if source.bundle_id() == Some(app.as_str()) && wide > source.channels.max(2) {
                    source.channels = wide;
                    added = true;
                }
            }
            let rule = crate::rules::mix_target(&self.rules, &stream.properties, &mix_ids);
            let ours = |sink: &str| sink == crate::pipewire::SINK_NAME || sink.starts_with("masterchain_");
            let wanted = if rule == Some(Target::LeaveOut) {
                // Straight to the system output, not through MasterChain.
                if ours(&current) { self.system_output_sink() } else { None }
            } else if let Some((sink, _)) = self.app_sinks.get(&app) {
                Some(sink.name.clone())
            } else {
                let pid = stream.properties.get("application.process.id").cloned().unwrap_or_default();
                let launch = format!("{app}#{pid}");
                let in_mix = self.model.captured_apps().contains(&app);
                if !in_mix && self.applied_launches.insert(launch) {
                    let name = stream.properties.get("application.name").cloned().unwrap_or_else(|| app.clone());
                    let targets = match rule {
                        Some(Target::Mix(id)) => vec![id],
                        _ => self.model.new_app_mix_ids(),
                    };
                    for target in targets {
                        if let Some(mix) = self.model.mixes.iter_mut().find(|m| m.id == target) {
                            let kind = masterchain_core::mixer::SourceKind::App { bundle_id: app.clone(), name: name.clone() };
                            if mix.sources.len() < 32 && !mix.sources.iter().any(|s| s.kind.key() == kind.key()) {
                                mix.sources.push(masterchain_core::mixer::MixSource::new(kind));
                                added = true;
                            }
                        }
                    }
                }
                // In no mix (yet): "Everything else", the main input.
                (current.starts_with("masterchain_") || !ours(&current)).then(|| crate::pipewire::SINK_NAME.to_string())
            };
            if let Some(wanted) = wanted.filter(|w| *w != current) {
                crate::pipewire::move_stream(stream.id, &wanted);
            }
        }
        if added {
            self.changed();
        }
    }

    /// Per output pair: its delay compensation in ms (its interface's plus its own).
    pub(crate) fn delay_ms(&self) -> Vec<f64> {
        self.model.outputs.iter().map(|o| {
            // Through the combination: its interface's delay.
            let interface = if o.device == crate::combination::NAME { self.interface_of(o).map(|(d, _)| d).unwrap_or_default() } else { o.device.clone() };
            let device = self.prefs.device_delays.get(&interface).copied().unwrap_or(0.0);
            let own = self.prefs.output_delays.get(&format!("{}:{}", o.device, o.channel)).copied().unwrap_or(0.0);
            (device + own).clamp(0.0, 500.0)
        }).collect()
    }

    /// The safety mute's limit for the engine (linear; 0: off).
    fn safety_limit(&self) -> f32 {
        if self.safety.mute { 10f64.powf(self.safety.limit_db / 20.0) as f32 } else { 0.0 }
    }

    /// The output pairs the safety mute silenced (a bit per pair).
    pub(crate) fn safety_muted(&self) -> u64 {
        self.engine.as_ref().map_or(0, |e| e.meters.params().safety_tripped())
    }

    /// The system's own output (where applications left out of MasterChain play).
    fn system_output_sink(&self) -> Option<String> {
        self.system_sink.clone().filter(|s| !s.is_empty()).or_else(|| {
            crate::pipewire::sinks().into_iter().map(|s| s.name).find(|n| n != crate::pipewire::SINK_NAME && !n.starts_with("masterchain_"))
        })
    }

    /// The mixes' inputs: a sink of MasterChain's own per application they take (made or
    /// removed as needed, its monitor connected to the application's input), the capture
    /// device's channels to the input channels.
    fn sync_mix_inputs(&mut self) {
        let apps = self.model.captured_apps();
        let channels = self.model.app_channels();
        // Gone, or of other channels now: made anew.
        self.app_sinks.retain(|app, (_, n)| apps.iter().position(|a| a == app).is_some_and(|i| channels[i] == *n));
        let mut made = false;
        for (i, app) in apps.iter().enumerate() {
            if self.app_sinks.contains_key(app) {
                continue;
            }
            let taken: Vec<&str> = self.app_sinks.values().map(|(s, _)| s.name.as_str()).collect();
            let name = (1..).map(|n| format!("masterchain_app{n}")).find(|n| !taken.contains(&n.as_str())).unwrap_or_default();
            match crate::pipewire::PairSink::create_with(&name, &format!("MasterChain {app}"), channels[i]) {
                Ok(sink) => {
                    self.app_sinks.insert(app.clone(), (sink, channels[i]));
                    made = true;
                }
                Err(e) => self.message = Some(format!("The sink for {app} couldn't be made: {e}")),
            }
        }
        let mut sources = Vec::new();
        for app in &apps {
            let ports = match self.app_sinks.get(app) {
                Some((sink, n)) => {
                    let (_, suffixes) = crate::pipewire::channel_map(*n);
                    let mut ports = Vec::new();
                    for _ in 0..if made { 20 } else { 1 } {
                        ports = Engine::find_port_list(&crate::pipewire::sink_port_prefixes(&sink.name, &sink.description), &suffixes);
                        if ports.iter().all(|p| !p.is_empty()) {
                            break;
                        }
                        std::thread::sleep(Duration::from_millis(50));
                    }
                    ports
                }
                None => Default::default(),
            };
            sources.push(ports);
        }
        // The capture device: the system's default input, else the first one.
        let captures = Engine::capture_devices().into_iter().filter(|d| !d.name.starts_with("MasterChain")).collect::<Vec<_>>();
        let default = crate::pipewire::default_source().and_then(|s| crate::pipewire::sink_description(&s).or(Some(s)));
        let device = captures
            .iter()
            .find(|d| default.as_deref().is_some_and(|n| d.name == n || d.name.contains(n) || n.contains(&d.name)))
            .or(captures.first());
        let device_ports = device.map(|d| d.ports.clone()).unwrap_or_default();
        if let Some(engine) = self.engine.as_mut() {
            engine.connect_mix_inputs(&sources, &device_ports);
        }
        if made {
            self.apply_rules();
        }
    }

    /// The capture device's input channels (port names without the client).
    fn capture_channels(&mut self) -> Vec<String> {
        if self.capture_cache.0.is_some_and(|t| t.elapsed() < Duration::from_secs(5)) {
            return self.capture_cache.1.clone();
        }
        let captures = Engine::capture_devices().into_iter().filter(|d| !d.name.starts_with("MasterChain")).collect::<Vec<_>>();
        let default = crate::pipewire::default_source().and_then(|s| crate::pipewire::sink_description(&s).or(Some(s)));
        let device = captures.iter().find(|d| default.as_deref().is_some_and(|n| d.name == n || d.name.contains(n) || n.contains(&d.name))).or(captures.first());
        let channels: Vec<String> = device.map(|d| d.ports.iter().map(|p| p.rsplit(':').next().unwrap_or(p).to_string()).collect()).unwrap_or_default();
        self.capture_cache = (Some(Instant::now()), channels.clone());
        channels
    }

    /// The capture device's name (where the mixes' inputs come from).
    pub(crate) fn capture_device(&self) -> String {
        let default = crate::pipewire::default_source().and_then(|s| crate::pipewire::sink_description(&s).or(Some(s)));
        default.unwrap_or_default()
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

    /// The port of a device's channel (none: device or channel not there). The combined
    /// device's channel: the one of the interface it is on.
    fn port(&self, device: &str, channel: usize) -> Option<String> {
        if device == crate::combination::NAME {
            let (device, channel) = self.prefs.combination.place(channel)?;
            return self.port(device, channel);
        }
        self.devices.iter().find(|d| d.name == device).and_then(|d| d.ports.get(channel).cloned())
    }

    /// The device a pair plays to (the system output's device for it).
    fn target_device<'a>(&'a self, target: &'a OutputTarget) -> &'a str {
        if target.is_system() { &self.system_device } else { &target.device }
    }

    /// The interface (and channel) a pair's left side plays on: through the combination.
    fn interface_of(&self, target: &OutputTarget) -> Option<(String, usize)> {
        let device = self.target_device(target);
        if device == crate::combination::NAME {
            return self.prefs.combination.place(target.channel).map(|(d, c)| (d.to_string(), c));
        }
        Some((device.to_string(), target.channel))
    }

    /// Whether a pair's own device has its channel.
    fn output_present(&self, target: &OutputTarget) -> bool {
        self.port(self.target_device(target), target.channel).is_some()
    }

    /// The fallback interface's ports, if it is on and there.
    fn fallback_ports(&self) -> Vec<String> {
        if !self.prefs.fallback {
            return Vec::new();
        }
        let name = if self.prefs.fallback_device.is_empty() { &self.system_device } else { &self.prefs.fallback_device };
        self.devices.iter().find(|d| d.name == *name).map(|d| d.ports.clone()).unwrap_or_default()
    }

    /// The port each channel plays to (empty: none – device not there). A channel whose
    /// interface is gone plays on the fallback interface, onto its channels in turn.
    fn destinations(&self) -> Vec<String> {
        let fallback = self.fallback_ports();
        self.model
            .outputs
            .iter()
            .flat_map(|target| {
                let device = self.target_device(target);
                let combined = device == crate::combination::NAME;
                let side = |c: usize| -> String {
                    self.port(device, c).or_else(|| (!fallback.is_empty()).then(|| fallback[c % fallback.len()].clone())).unwrap_or_default()
                };
                let left = side(target.channel);
                // A device with an odd channel left over: that one on both sides.
                let right = if !combined && self.port(device, target.channel).is_some() && self.port(device, target.channel + 1).is_none() { left.clone() } else { side(target.channel + 1) };
                [left, right]
            })
            .collect()
    }

    /// The clock: with a priority list, a WirePlumber rule giving the interfaces in that order
    /// the highest priority.driver (the first there drives the graph); else no rule. Effective
    /// once WirePlumber restarts (`clock restart`).
    pub(crate) fn apply_clock(&self) {
        let Some(dir) = dirs::config_dir().map(|d| d.join("wireplumber/wireplumber.conf.d")) else { return };
        let file = dir.join("90-masterchain-clock.conf");
        if self.prefs.clock_mode != "priority" || self.prefs.clock_order.is_empty() {
            let _ = std::fs::remove_file(&file);
            return;
        }
        let quote = |t: &str| t.replace('\\', "\\\\").replace('"', "\\\"");
        let mut text = String::from("# Made by MasterChain (Settings → Audio → Clock): which interface gives the clock.\nmonitor.alsa.rules = [\n");
        for (i, name) in self.prefs.clock_order.iter().enumerate() {
            let priority = 20_000 - 100 * i as i64;
            let name = quote(name);
            text += &format!("  {{ matches = [ {{ node.description = \"{name}\" }} {{ node.nick = \"{name}\" }} ]\n    actions = {{ update-props = {{ priority.driver = {priority} }} }} }}\n");
        }
        text += "]\n";
        if std::fs::read_to_string(&file).ok().as_deref() != Some(text.as_str()) {
            let _ = std::fs::create_dir_all(&dir);
            let _ = std::fs::write(&file, text);
        }
    }

    /// The combination's members as the interfaces are now (their channels' names).
    fn sync_combination(&mut self) {
        for member in &mut self.prefs.combination.members {
            if let Some(d) = self.devices.iter().find(|d| d.name == member.name) {
                member.output_names = d.ports.iter().map(|p| p.rsplit(':').next().unwrap_or(p).to_string()).collect();
            }
        }
    }

    /// Interfaces came or went: found anew, the outputs connected anew (a gone one's on the
    /// fallback), and said so.
    fn watch_devices(&mut self) {
        let devices = Engine::devices();
        if devices == self.devices {
            return;
        }
        let gone: Vec<String> = self.devices.iter().filter(|d| !devices.iter().any(|n| n.name == d.name)).map(|d| d.name.clone()).collect();
        let back: Vec<String> = devices.iter().filter(|d| !self.devices.iter().any(|o| o.name == d.name)).map(|d| d.name.clone()).collect();
        self.devices = devices;
        self.sync_combination();
        let combined = self.model.outputs.iter().any(|t| t.device == crate::combination::NAME);
        let used = |name: &String| self.model.outputs.iter().any(|t| !t.is_system() && t.device == *name) || (combined && self.prefs.combination.members.iter().any(|m| m.name == *name));
        let gone: Vec<String> = gone.into_iter().filter(used).collect();
        let back: Vec<String> = back.into_iter().filter(used).collect();
        if !gone.is_empty() {
            let fallback = if self.fallback_ports().is_empty() { "" } else { " – its outputs play on the fallback interface until it is back" };
            self.message = Some(format!("Interface gone: {}{fallback}.", gone.join(", ")));
        } else if !back.is_empty() {
            self.message = Some(format!("Interface back: {}.", back.join(", ")));
        }
        let destinations = self.destinations();
        if let Some(engine) = &mut self.engine {
            engine.connect(&destinations);
        }
        self.revision += 1;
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
        self.sync_combination();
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
        let mut config = self.model.engine_config(48_000.0, &crate::engine::Plugins::default());
        config.safety_limit = self.safety_limit();
        match Engine::start(&self.destinations(), &inputs, &self.model.app_channels(), self.model.device_inputs(), config) {
            Ok(engine) => {
                self.engine = Some(engine);
                self.check_input();
                self.sync_plugins(); // at the engine's sample rate and block size
                self.push_config();
                self.sync_pair_sinks();
                self.mix_inputs = (self.model.captured_apps(), self.model.device_inputs(), self.model.app_channels());
                self.sync_mix_inputs();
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
        self.record_undo();
        // A pair more or less: the engine with its ports anew; other changes of the outputs:
        // connected anew, without interruption.
        let app_ports: Vec<usize> = self.model.app_channels();
        let mix_inputs = (app_ports, self.model.device_inputs());
        if self.engine.as_ref().is_some_and(|e| e.channels != self.model.channels() || (e.app_input_names.iter().map(Vec::len).collect::<Vec<_>>(), e.device_input_names.len()) != mix_inputs) {
            self.start();
        } else if self.engine.is_some() {
            let destinations = self.destinations();
            if let Some(engine) = &mut self.engine {
                engine.connect(&destinations);
            }
        }
        self.sync_plugins();
        self.push_config();
        // The mixes take other applications or inputs: their sinks and connections anew.
        let key = (self.model.captured_apps(), self.model.device_inputs(), self.model.app_channels());
        if self.engine.is_some() && self.mix_inputs != key {
            self.mix_inputs = key;
            self.sync_mix_inputs();
        }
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
        let safety_limit = self.safety_limit();
        let delays = self.delay_ms();
        let hardware = self.hardware_volume_sinks();
        if let Some(engine) = &mut self.engine {
            let mut config = self.model.engine_config(engine.sample_rate, &plugins);
            config.safety_limit = safety_limit;
            // Pairs on an interface's own level: full gain here, the post-fader chains at it.
            config.post_gains = vec![1.0; engine.channels];
            for pair in (0..hardware.len()).filter(|&p| hardware[p].is_some()) {
                let gain = config.gains.get(pair).copied().unwrap_or(1.0);
                for c in [2 * pair, 2 * pair + 1] {
                    if let Some(g) = config.post_gains.get_mut(c) {
                        *g = gain;
                    }
                }
                if let Some(g) = config.gains.get_mut(pair) {
                    *g = 1.0;
                }
            }
            let rate = engine.sample_rate;
            config.delays = delays.iter().flat_map(|ms| {
                let frames = (ms * rate / 1000.0).round().max(0.0) as u32;
                [frames, frames]
            }).collect();
            engine.update(config);
        }
        self.apply_hardware_levels(&hardware);
    }

    /// Per pair: the sink of its interface and its channel there, where the pair's volume is
    /// set on the interface (hardware volume on, the interface has a sink).
    fn hardware_volume_sinks(&self) -> Vec<Option<(String, usize)>> {
        self.model.outputs.iter().map(|target| {
            if !self.prefs.hardware_volume || !self.output_present(target) || target.device == crate::combination::NAME {
                return None;
            }
            let device = if target.is_system() { &self.system_device } else { &target.device };
            if target.is_system() {
                if let Some(sink) = &self.system_sink {
                    return Some((sink.clone(), target.channel));
                }
            }
            self.sinks.iter().find(|s| s.description == *device || s.name == *device).map(|s| (s.name.clone(), target.channel))
        }).collect()
    }

    /// Sets the interfaces' own levels to the pairs' volumes; back to 100 % where MasterChain
    /// set them before and doesn't any more.
    fn apply_hardware_levels(&mut self, hardware: &[Option<(String, usize)>]) {
        let mut wanted: HashMap<String, Vec<f64>> = HashMap::new();
        for (pair, place) in hardware.iter().enumerate() {
            let Some((sink, channel)) = place else { continue };
            let channels = self.sinks.iter().find(|s| s.name == *sink).map_or(2, |s| s.channels.max(1));
            let levels = wanted.entry(sink.clone()).or_insert_with(|| vec![1.0; channels]);
            // The sink's volume is cubic (as desktops show it): the pair's gain as such.
            let gain = self.model.volumes.get(pair).map_or(1.0, |v| v.gain() as f64);
            let level = gain.cbrt();
            for c in [*channel, channel + 1] {
                if let Some(l) = levels.get_mut(c) {
                    *l = level;
                }
            }
        }
        for (sink, old) in &self.hardware_levels {
            if !wanted.contains_key(sink) {
                crate::pipewire::set_sink_volumes(sink, &vec![1.0; old.len()]);
            }
        }
        for (sink, levels) in &wanted {
            if self.hardware_levels.get(sink) != Some(levels) {
                crate::pipewire::set_sink_volumes(sink, levels);
            }
        }
        self.hardware_levels = wanted;
    }

    /// The volume keys changed MasterChain's input (the default output): the outputs that
    /// follow them take the step instead, the input goes back to 100 %.
    fn volume_keys(&mut self) {
        if !self.prefs.volume_keys || self.engine.is_none() || self.sink.is_none() {
            return;
        }
        let Some((levels, muted)) = crate::pipewire::sink_volume(crate::pipewire::SINK_NAME) else { return };
        let level = levels.iter().copied().fold(0.0, f64::max);
        let moved = (level - 1.0).abs() > 0.004;
        if !moved && !muted {
            return;
        }
        if !self.model.volumes.iter().any(|v| v.follows_volume_keys) {
            return; // the input keeps its level: the keys do what they always did
        }
        if muted {
            crate::pipewire::set_sink_mute(crate::pipewire::SINK_NAME, false);
        }
        let mut steps = 0.0;
        if moved {
            crate::pipewire::set_sink_volumes(crate::pipewire::SINK_NAME, &vec![1.0; levels.len()]);
            // The desktop's steps (usually 5 %) as MasterChain's (1/16, like the Mac's).
            steps = ((level - 1.0) / 0.05).round();
            if steps == 0.0 {
                steps = (level - 1.0).signum();
            }
        }
        self.volume_step(steps, 1.0 / 16.0, muted);
    }

    /// A volume key on the outputs that follow the volume keys: `steps` of `size` up or down
    /// (unmuting), or mute toggled (all muted, or all unmuted if they were). Shows a notice.
    pub(crate) fn volume_step(&mut self, steps: f64, size: f64, toggle_mute: bool) -> bool {
        let following: Vec<usize> = (0..self.model.volumes.len()).filter(|&p| self.model.volumes[p].follows_volume_keys).collect();
        if following.is_empty() {
            return false;
        }
        if toggle_mute {
            let mute = following.iter().any(|&p| !self.model.volumes[p].muted);
            for &p in &following {
                self.model.volumes[p].muted = mute;
            }
        }
        if steps != 0.0 {
            for &p in &following {
                let v = &mut self.model.volumes[p];
                // Onto the step grid first, so levels set with the fader don't drift.
                v.level = (((v.level / size).round() + steps) * size).clamp(0.0, 1.0);
                v.muted = false;
            }
        }
        if self.prefs.volume_notice {
            let v = &self.model.volumes[following[0]];
            let labels = following.iter().map(|&p| self.model.pair_label(p)).collect::<Vec<_>>().join(" · ");
            crate::pipewire::volume_notice(&format!("MasterChain {labels}"), (v.level * 100.0).round() as u32, v.muted);
        }
        self.changed();
        true
    }


    fn save(&mut self) {
        self.pull_plugin_values();
        self.pull_plugin_states();
        self.save_due = None;
        if let Err(e) = write_file(&self.folders.settings, &self.full_scene()) {
            self.message = Some(format!("The setup couldn't be saved: {e}"));
            self.revision += 1;
        }
    }

    /// The settings as a scene holds them (`allSettings`).
    fn settings(&self) -> Settings {
        Settings {
            make_default: self.make_default,
            appearance: self.appearance,
            system_output: self.system_sink.clone(),
            output_defaults: self.output_defaults.clone(),
            rules: self.rules.clone(),
            remote: self.remote.clone(),
            safety: self.safety,
            prefs: self.prefs.clone(),
        }
    }

    /// Before a change takes effect: the setup as it was becomes an undo step. Changes in quick
    /// succession (a fader dragged) are one step.
    fn record_undo(&mut self) {
        let now = json::to_string(&self.model.state()).unwrap_or_default();
        let Some(before) = self.last_state.replace(now.clone()) else { return };
        if before == now {
            return;
        }
        let continuing = self.last_change.is_some_and(|t| t.elapsed() < Duration::from_millis(600));
        self.last_change = Some(Instant::now());
        self.redo.clear();
        if !continuing {
            self.undo.push(before);
            if self.undo.len() > 100 {
                self.undo.remove(0);
            }
        }
    }

    /// One step back (`undo`) or forward again; false if there is none.
    pub(crate) fn step_history(&mut self, back: bool) -> bool {
        let (from, to) = if back { (&mut self.undo, &mut self.redo) } else { (&mut self.redo, &mut self.undo) };
        let Some(state) = from.pop() else { return false };
        let Ok(decoded) = json::from_str::<State>(&state) else { return false };
        to.push(json::to_string(&self.model.state()).unwrap_or_default());
        self.model.apply_state(decoded);
        // not a new step
        self.last_state = Some(state);
        self.last_change = None;
        let (undo, redo) = (std::mem::take(&mut self.undo), std::mem::take(&mut self.redo));
        self.changed();
        self.undo = undo;
        self.redo = redo;
        self.revision += 1;
        true
    }

    /// The JSFX and CLAP folders added in the settings, looked in from now on.
    pub(crate) fn apply_folders(&mut self) {
        let mut jsfx = self.base_jsfx.clone();
        jsfx.extend(self.prefs.jsfx_folders.iter().map(PathBuf::from).filter(|p| !self.base_jsfx.contains(p)));
        self.folders.jsfx = jsfx;
        masterchain_clap::set_extra_paths(self.prefs.clap_folders.iter().map(PathBuf::from).collect());
        self.browser = None;
    }

    /// The whole state as a scene: the setup and, under `allSettings`, the settings (with the
    /// other system's keys of a scene loaded from it kept).
    pub(crate) fn full_scene(&self) -> Scene {
        let mut scene = self.model.scene();
        let mine = json::from_str::<Opaque>(&json::to_string(&self.settings()).unwrap_or_default()).unwrap_or_default();
        scene.all_settings = Some(match (scene.all_settings.take(), mine) {
            (Some(Opaque::Object(mut theirs)), Opaque::Object(mine)) => {
                for (key, value) in mine {
                    match theirs.iter_mut().find(|(k, _)| *k == key) {
                        Some(entry) => entry.1 = value,
                        None => theirs.push((key, value)),
                    }
                }
                Opaque::Object(theirs)
            }
            (_, mine) => mine,
        });
        scene
    }

    /// A scene's settings taken over (only the keys these settings have).
    pub(crate) fn apply_scene_settings(&mut self, scene: &Opaque) {
        let current = json::from_str::<Opaque>(&json::to_string(&self.settings()).unwrap_or_default()).unwrap_or_default();
        let Ok(settings) = masterchain_core::scene::overlay_settings(&current, scene).decode::<Settings>() else { return };
        self.make_default = settings.make_default;
        self.appearance = settings.appearance;
        self.system_sink = settings.system_output;
        self.output_defaults = settings.output_defaults;
        self.rules = settings.rules;
        self.remote = settings.remote;
        self.safety = settings.safety;
        self.prefs = settings.prefs;
        self.apply_folders();
        let mixes: Vec<_> = self.model.mixes.iter().map(|m| (m.id, m.output_pairs())).collect();
        crate::rules::migrate(&mut self.rules, &mixes);
    }

    /// A remote control problem, shown in the windows.
    fn remote_error(&mut self, message: String) {
        self.message = Some(message);
        self.revision += 1;
    }

    fn save_settings(&mut self) {
        self.save();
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
            capture_device: self.capture_device(),
            capture_channels: self.capture_channels(),
            safety: self.safety,
            prefs: self.prefs.clone(),
            sample_rate: self.engine.as_ref().map_or(48_000.0, |e| e.sample_rate),
            can_undo: !self.undo.is_empty(),
            can_redo: !self.redo.is_empty(),
            remote: self.remote.clone(),
            midi_controls: self.midi_bindings.iter().map(|b| (masterchain_core::control::control_title(b.control), b.address.clone())).collect(),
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
                .chain(self.prefs.combination.enabled.then(|| DeviceInfo {
                    name: crate::combination::NAME.into(),
                    channels: self.prefs.combination.channels.len(),
                    ports: self.prefs.combination.channel_names(),
                }))
                .collect(),
            system_device: self.system_device.clone(),
            outputs_found: self.model.outputs.iter().map(|t| self.output_present(t)).collect(),
            state: self.model.state(),
        }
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
    remote::start(service.clone(), quit.clone());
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
        if s.sink_changed.swap(false, Ordering::Relaxed) {
            s.volume_keys();
        }
        // Interfaces coming and going (JACK tells; a look every 5 s besides).
        let clients = s.engine.as_ref().is_some_and(|e| e.clients_changed.swap(false, Ordering::Relaxed));
        if s.engine.is_some() && (clients || s.last_device_check.elapsed() >= Duration::from_secs(5)) {
            s.last_device_check = Instant::now();
            s.watch_devices();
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
    s.app_sinks.clear();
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
