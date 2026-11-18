//! The background service (`masterchain daemon`): owns the setup, the engine and the virtual
//! output, saves the setup and answers windows and the command line over the control socket.
//! Runs without any window.

use crate::control::{read_message, socket_path, write_message};
use crate::engine::{Device, Engine};
use crate::model::{parse_pair, write_file, Folders, Model, State};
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

const DEFAULT_CHANNELS: usize = 8;
/// The setup is kept in memory and written at most this often (and when quitting).
const AUTOSAVE: Duration = Duration::from_secs(30);

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub name: String,
    pub channels: usize,
}

/// A JSFX slider, for the windows.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct SliderInfo {
    pub index: u32,
    pub name: String,
    pub default: f64,
    pub min: f64,
    pub max: f64,
    pub step: f64,
    pub choices: Vec<String>,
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
    pub plugins: Vec<PluginInfo>,
    pub appearance: Appearance,
    pub state: State,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Settings {
    make_default: bool,
    #[serde(default)]
    appearance: Appearance,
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
    plugin_errors: HashMap<Uuid, String>,
}

impl Service {
    fn new() -> Self {
        let folders = Folders::new();
        let settings = std::fs::read_to_string(folders.settings()).ok().and_then(|t| json::from_str::<Settings>(&t).ok());
        let make_default = settings.as_ref().is_none_or(|s| s.make_default);
        let appearance = settings.map(|s| s.appearance).unwrap_or_default();
        let mut service = Self {
            model: Model::new(DEFAULT_CHANNELS),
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
            plugin_errors: HashMap::new(),
        };
        let current = service.folders.current.clone();
        if let Ok(text) = std::fs::read_to_string(&current) {
            if let Ok(scene) = json::from_str::<Scene>(&text) {
                service.model.device_name = scene.device_name;
            }
            if let Some(device) = service.device() {
                service.model.fit(device.ports.len());
            }
            match service.model.load_scene_file(&current) {
                Ok(notice) => service.message = notice,
                Err(e) => service.message = Some(format!("The last setup couldn't be read: {e}")),
            }
        }
        if service.device().is_some() {
            service.start();
        }
        service
    }

    fn device(&self) -> Option<Device> {
        self.devices.iter().find(|d| d.name == self.model.device_name).cloned()
    }

    fn start(&mut self) {
        self.stop();
        let Some(device) = self.device() else {
            self.message = Some("Choose an output device.".into());
            return;
        };
        self.model.fit(device.ports.len());
        match VirtualSink::create(self.make_default) {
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
        let config = self.model.engine_config(48_000.0, &HashMap::new());
        match Engine::start(&device, &inputs, config) {
            Ok(engine) => {
                self.engine = Some(engine);
                self.sync_plugins(); // at the engine's sample rate and block size
                self.push_config();
            }
            Err(e) => {
                self.message = Some(e);
                self.sink = None;
            }
        }
        self.revision += 1;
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
        self.sync_plugins();
        self.push_config();
        self.revision += 1;
        self.save_due.get_or_insert_with(|| Instant::now() + AUTOSAVE);
    }

    fn push_config(&mut self) {
        let jsfx: HashMap<Uuid, Arc<Jsfx>> = self.jsfx.iter().map(|(id, (_, fx))| (*id, fx.clone())).collect();
        if let Some(engine) = &mut self.engine {
            let config = self.model.engine_config(engine.sample_rate, &jsfx);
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
                        match Jsfx::load(&path, sample_rate, block_size, &values) {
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
        self.plugin_errors.retain(|id, _| present.contains(id));
    }

    /// Takes over slider values the effects changed themselves.
    fn pull_plugin_values(&mut self) {
        for chain in &mut self.model.chains {
            for slot in chain {
                if let (EffectKind::Jsfx { sliders, .. }, Some((_, fx))) = (&mut slot.kind, self.jsfx.get(&slot.id)) {
                    sliders.extend(fx.slider_values());
                }
            }
        }
    }

    fn plugin_infos(&self) -> Vec<PluginInfo> {
        let loaded = self.jsfx.iter().map(|(id, (_, fx))| PluginInfo {
            slot: *id,
            name: fx.info.name.clone(),
            author: fx.info.author.clone(),
            sliders: fx
                .info
                .sliders
                .iter()
                .filter(|s| s.visible)
                .map(|s| SliderInfo { index: s.index, name: s.name.clone(), default: s.default, min: s.min, max: s.max, step: s.step, choices: s.choices.clone() })
                .collect(),
            gfx: fx.info.gfx,
            error: None,
        });
        let failed = self.plugin_errors.iter().map(|(id, e)| PluginInfo { slot: *id, error: Some(e.clone()), ..Default::default() });
        loaded.chain(failed).collect()
    }

    fn save(&mut self) {
        self.pull_plugin_values();
        self.save_due = None;
        if let Err(e) = write_file(&self.folders.current, &self.model.scene()) {
            self.message = Some(format!("The setup couldn't be saved: {e}"));
            self.revision += 1;
        }
    }

    fn save_settings(&mut self) {
        let _ = write_file(&self.folders.settings(), &Settings { make_default: self.make_default, appearance: self.appearance });
        self.revision += 1;
    }

    fn snapshot(&mut self) -> Snapshot {
        self.pull_plugin_values();
        Snapshot {
            plugins: self.plugin_infos(),
            appearance: self.appearance,
            revision: self.revision,
            running: self.engine.is_some(),
            make_default: self.make_default,
            message: self.message.clone(),
            devices: self.devices.iter().map(|d| DeviceInfo { name: d.name.clone(), channels: d.ports.len() }).collect(),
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
                "{} · {} · {}",
                if self.engine.is_some() { "running" } else { "stopped" },
                if self.model.device_name.is_empty() { "no device" } else { &self.model.device_name },
                if self.model.scene_name.is_empty() { "no scene" } else { &self.model.scene_name },
            )),
            "rescan" => {
                self.devices = Engine::devices();
                self.revision += 1;
                Ok(String::new())
            }
            "device" => {
                if !self.devices.iter().any(|d| d.name == rest) {
                    self.devices = Engine::devices();
                }
                if !self.devices.iter().any(|d| d.name == rest) {
                    return Err(format!("There is no device “{rest}”."));
                }
                self.model.device_name = rest.to_string();
                self.start();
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
                "jsfx" => Ok(jsfx_files(&self.folders.jsfx).iter().map(|(name, path)| format!("{name}\t{path}")).collect::<Vec<_>>().join("\n")),
                "outputs" => Ok(self.model.active_pairs().iter().map(|&p| self.model.pair_label(p)).collect::<Vec<_>>().join("\n")),
                _ => Err("list scenes | chains | devices | outputs | jsfx".into()),
            },
            "scene" => {
                let path = self.folders.scenes.join(format!("{rest}.{SCENE_EXTENSION}"));
                let notice = self.model.load_scene_file(&path).map_err(|e| format!("“{rest}” couldn't be loaded: {e}"))?;
                self.message = notice.clone();
                self.changed();
                Ok(notice.unwrap_or_default())
            }
            "save-scene" => {
                if rest.is_empty() {
                    return Err("The scene needs a name.".into());
                }
                self.model.scene_name = rest.to_string();
                self.pull_plugin_values();
                write_file(&self.folders.scenes.join(Scene::file_name(rest)), &self.model.scene())?;
                self.changed();
                Ok(String::new())
            }
            "chain" | "save-chain" => {
                let (pair, name) = rest.split_once(' ').ok_or("chain <output> <name>")?;
                let pair = self.pair(pair)?;
                let name = name.trim();
                if command == "save-chain" {
                    self.pull_plugin_values();
                    return self.model.save_chain_file(pair, name, &self.folders.chains).map(|_| String::new());
                }
                let path = self.folders.chains.join(format!("{name}.{CHAIN_EXTENSION}"));
                let notice = self.model.load_chain_file(pair, &path).map_err(|e| format!("“{name}” couldn't be loaded: {e}"))?;
                self.message = notice.clone();
                self.changed();
                Ok(notice.unwrap_or_default())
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
        self.current.with_file_name("settings.json")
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
        let changed = job.fx.gfx_frame(&mut entry.canvas, &job.input);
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
fn gfx_request(args: &str, service: &Mutex<Service>) -> Result<String, String> {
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
    let fx = service.lock().unwrap().jsfx.get(&slot).map(|(_, fx)| fx.clone()).ok_or("gfx: no such effect")?;
    let (reply, answer) = std::sync::mpsc::channel();
    GFX.get().ok_or("gfx: not running")?.lock().unwrap().send(GfxJob { slot, fx, input, reply }).map_err(|e| e.to_string())?;
    answer.recv().map_err(|e| e.to_string())?
}

fn serve(stream: UnixStream, service: Arc<Mutex<Service>>, quit: Arc<AtomicBool>) {
    let Ok(mut writer) = stream.try_clone() else { return };
    let mut reader = BufReader::new(stream);
    while let Ok(Some(line)) = read_message(&mut reader) {
        let answer = if line.trim() == "quit" {
            quit.store(true, Ordering::SeqCst);
            Ok(String::new())
        } else if let Some(args) = line.strip_prefix("gfx ") {
            gfx_request(args, &service) // without holding the service during the frame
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
    let (gfx_jobs, gfx_receiver) = std::sync::mpsc::channel();
    let _ = GFX.set(Mutex::new(gfx_jobs));
    std::thread::Builder::new().name("jsfx-gfx".into()).spawn(move || gfx_thread(gfx_receiver)).map_err(|e| e.to_string())?;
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
        if s.save_due.is_some_and(|t| Instant::now() >= t) {
            s.save();
        }
    }
    let mut s = service.lock().unwrap();
    s.save();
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
