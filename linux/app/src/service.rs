//! The background service (`masterchain daemon`): owns the setup, the engine and the virtual
//! output, saves the setup and answers windows and the command line over the control socket.
//! Runs without any window.

use crate::control::{read_message, socket_path, write_message};
use crate::engine::{Device, Engine};
use crate::model::{parse_pair, write_file, Folders, Model, State};
use crate::pipewire::VirtualSink;
use masterchain_core::chain::FILE_EXTENSION as CHAIN_EXTENSION;
use masterchain_core::json;
use masterchain_core::scene::{Scene, FILE_EXTENSION as SCENE_EXTENSION};
use serde::{Deserialize, Serialize};
use std::io::BufReader;
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const DEFAULT_CHANNELS: usize = 8;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub name: String,
    pub channels: usize,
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
    pub state: State,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Settings {
    make_default: bool,
}

pub struct Service {
    model: Model,
    folders: Folders,
    devices: Vec<Device>,
    engine: Option<Engine>,
    sink: Option<VirtualSink>,
    make_default: bool,
    message: Option<String>,
    /// Counts changes, so windows know when to fetch the setup again.
    revision: u64,
    save_due: Option<Instant>,
}

impl Service {
    fn new() -> Self {
        let folders = Folders::new();
        let make_default = std::fs::read_to_string(folders.settings())
            .ok()
            .and_then(|t| json::from_str::<Settings>(&t).ok())
            .map_or(true, |s| s.make_default);
        let mut service = Self {
            model: Model::new(DEFAULT_CHANNELS),
            folders,
            devices: Engine::devices(),
            engine: None,
            sink: None,
            make_default,
            message: None,
            revision: 1,
            save_due: None,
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
        let config = self.model.engine_config(48_000.0);
        match Engine::start(&device, &inputs, config) {
            Ok(mut engine) => {
                engine.update(self.model.engine_config(engine.sample_rate));
                self.engine = Some(engine);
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
        if let Some(engine) = &mut self.engine {
            let config = self.model.engine_config(engine.sample_rate);
            engine.update(config);
        }
        self.revision += 1;
        self.save_due = Some(Instant::now() + Duration::from_secs(1));
    }

    fn save(&mut self) {
        self.save_due = None;
        if let Err(e) = write_file(&self.folders.current, &self.model.scene()) {
            self.message = Some(format!("The setup couldn't be saved: {e}"));
            self.revision += 1;
        }
    }

    fn snapshot(&self) -> Snapshot {
        Snapshot {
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
                let _ = write_file(&self.folders.settings(), &Settings { make_default: self.make_default });
                self.revision += 1;
                Ok(String::new())
            }
            "list" => match rest {
                "scenes" => Ok(Folders::list(&self.folders.scenes, SCENE_EXTENSION).join("\n")),
                "chains" => Ok(Folders::list(&self.folders.chains, CHAIN_EXTENSION).join("\n")),
                "devices" => Ok(self.devices.iter().map(|d| format!("{} ({} ch)", d.name, d.ports.len())).collect::<Vec<_>>().join("\n")),
                "outputs" => Ok(self.model.active_pairs().iter().map(|&p| self.model.pair_label(p)).collect::<Vec<_>>().join("\n")),
                _ => Err("list scenes | chains | devices | outputs".into()),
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
                write_file(&self.folders.scenes.join(Scene::file_name(rest)), &self.model.scene())?;
                self.changed();
                Ok(String::new())
            }
            "chain" | "save-chain" => {
                let (pair, name) = rest.split_once(' ').ok_or("chain <output> <name>")?;
                let pair = self.pair(pair)?;
                let name = name.trim();
                if command == "save-chain" {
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
            "check-pair" => self.pair(rest).map(|p| p.to_string()),
            _ => Err(format!("Unknown command “{command}”.")),
        }
    }
}

impl Folders {
    pub fn settings(&self) -> std::path::PathBuf {
        self.current.with_file_name("settings.json")
    }
}

fn serve(stream: UnixStream, service: Arc<Mutex<Service>>, quit: Arc<AtomicBool>) {
    let Ok(mut writer) = stream.try_clone() else { return };
    let mut reader = BufReader::new(stream);
    while let Ok(Some(line)) = read_message(&mut reader) {
        let answer = if line.trim() == "quit" {
            quit.store(true, Ordering::SeqCst);
            Ok(String::new())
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
    Ok(())
}
