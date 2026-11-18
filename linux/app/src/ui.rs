//! The window: device and start/stop, scenes, and one row per output pair with routing,
//! volume, meters and its effect chain; EQ editors in their own windows.

use crate::engine::{Device, Engine};
use crate::model::{write_file, Folders, Model};
use crate::pipewire::VirtualSink;
use eframe::egui;
use masterchain_core::chain::FILE_EXTENSION as CHAIN_EXTENSION;
use masterchain_core::effects::EffectKind;
use masterchain_core::eq::{self, CURVES, FREQUENCIES};
use masterchain_core::routing::{ChannelSource, RoutingPreset};
use masterchain_core::scene::{Scene, FILE_EXTENSION as SCENE_EXTENSION};
use std::time::{Duration, Instant};
use uuid::Uuid;

const DEFAULT_CHANNELS: usize = 8;

pub struct App {
    model: Model,
    folders: Folders,
    devices: Vec<Device>,
    engine: Option<Engine>,
    sink: Option<VirtualSink>,
    make_default: bool,
    message: Option<String>,
    /// Open EQ editors: (pair, slot ID).
    eq_windows: Vec<(usize, Uuid)>,
    scene_name: String,
    chain_names: Vec<String>,
    meters: Vec<f32>,
    /// The setup changed: hand it to the engine, save it soon.
    changed: bool,
    save_due: Option<Instant>,
}

impl App {
    pub fn new() -> Self {
        let folders = Folders::new();
        let mut model = Model::new(DEFAULT_CHANNELS);
        let mut message = None;
        if folders.current.exists() {
            match model.load_scene_file(&folders.current) {
                Ok(notice) => message = notice,
                Err(e) => message = Some(format!("The last setup couldn't be read: {e}")),
            }
            if let Ok(text) = std::fs::read_to_string(&folders.current) {
                if let Ok(scene) = masterchain_core::json::from_str::<Scene>(&text) {
                    model.device_name = scene.device_name;
                }
            }
        }
        let mut app = Self {
            scene_name: model.scene_name.clone(),
            model,
            folders,
            devices: Engine::devices(),
            engine: None,
            sink: None,
            make_default: true,
            message,
            eq_windows: Vec::new(),
            chain_names: Vec::new(),
            meters: Vec::new(),
            changed: false,
            save_due: None,
        };
        if let Some(device) = app.selected_device() {
            app.model.fit(device.ports.len());
            app.start();
        }
        app
    }

    fn selected_device(&self) -> Option<Device> {
        self.devices.iter().find(|d| d.name == self.model.device_name).cloned()
    }

    fn start(&mut self) {
        self.stop();
        let Some(device) = self.selected_device() else {
            self.message = Some("Choose an output device.".into());
            return;
        };
        self.model.fit(device.ports.len());
        match VirtualSink::create(self.make_default) {
            Ok(sink) => self.sink = Some(sink),
            Err(e) => self.message = Some(format!("The virtual output couldn't be created: {e}")),
        }
        // The sink's ports take a moment to show up in the graph.
        let mut inputs = Default::default();
        for _ in 0..20 {
            inputs = Engine::find_ports(&VirtualSink::port_prefixes(), ["monitor_FL", "monitor_FR"]);
            if inputs.iter().all(|p: &String| !p.is_empty()) {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        let config = self.model.engine_config(48_000.0);
        match Engine::start(&device, &inputs, config) {
            Ok(engine) => {
                self.engine = Some(engine);
                self.changed = true; // rebuild at the real sample rate
            }
            Err(e) => {
                self.message = Some(e);
                self.sink = None;
            }
        }
    }

    fn stop(&mut self) {
        if let Some(engine) = self.engine.take() {
            engine.stop();
        }
        self.sink = None; // gives the default output back
    }

    fn save_current(&mut self) {
        if let Err(e) = write_file(&self.folders.current, &self.model.scene()) {
            self.message = Some(format!("The setup couldn't be saved: {e}"));
        }
    }

    fn commit(&mut self) {
        if !self.changed {
            return;
        }
        self.changed = false;
        if let Some(engine) = &mut self.engine {
            let config = self.model.engine_config(engine.sample_rate);
            engine.update(config);
        }
        self.save_due = Some(Instant::now() + Duration::from_secs(1));
    }

    // --- Parts ------------------------------------------------------------------------------

    fn header(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let running = self.engine.is_some();
            if ui.button(if running { "⏹ Stop" } else { "▶ Start" }).clicked() {
                if running {
                    self.stop()
                } else {
                    self.start()
                }
            }
            ui.label("Output:");
            let mut chosen = None;
            egui::ComboBox::from_id_salt("device")
                .selected_text(if self.model.device_name.is_empty() { "–" } else { &self.model.device_name })
                .show_ui(ui, |ui| {
                    for device in &self.devices {
                        let label = format!("{} ({} ch)", device.name, device.ports.len());
                        if ui.selectable_label(device.name == self.model.device_name, label).clicked() {
                            chosen = Some(device.name.clone());
                        }
                    }
                });
            if ui.button("⟳").on_hover_text("Look for devices again").clicked() {
                self.devices = Engine::devices();
            }
            if let Some(name) = chosen {
                self.model.device_name = name;
                self.start();
            }
            if ui
                .checkbox(&mut self.make_default, "Default system output")
                .on_hover_text("Make “MasterChain Input” the default output, so every application plays through MasterChain")
                .changed()
            {
                if let Some(sink) = &mut self.sink {
                    if self.make_default {
                        let _ = sink.make_default();
                    } else {
                        sink.restore_default();
                    }
                }
            }
        });
        ui.horizontal(|ui| {
            ui.label("Scene:");
            let scenes = Folders::list(&self.folders.scenes, SCENE_EXTENSION);
            egui::ComboBox::from_id_salt("scenes").selected_text("Load…").show_ui(ui, |ui| {
                for name in &scenes {
                    if ui.selectable_label(false, name).clicked() {
                        let path = self.folders.scenes.join(format!("{name}.{SCENE_EXTENSION}"));
                        match self.model.load_scene_file(&path) {
                            Ok(notice) => self.message = notice,
                            Err(e) => self.message = Some(format!("“{name}” couldn't be loaded: {e}")),
                        }
                        self.scene_name = self.model.scene_name.clone();
                        self.eq_windows.clear();
                        self.changed = true;
                    }
                }
            });
            ui.add(egui::TextEdit::singleline(&mut self.scene_name).hint_text("Name").desired_width(140.0));
            if ui.add_enabled(!self.scene_name.trim().is_empty(), egui::Button::new("Save scene")).clicked() {
                self.model.scene_name = self.scene_name.trim().to_string();
                let path = self.folders.scenes.join(Scene::file_name(&self.model.scene_name));
                if let Err(e) = write_file(&path, &self.model.scene()) {
                    self.message = Some(format!("The scene couldn't be saved: {e}"));
                }
            }
            ui.menu_button("Routing", |ui| {
                for (preset, label) in [
                    (RoutingPreset::StereoAllPairs, "Stereo on all pairs"),
                    (RoutingPreset::FirstPairOnly, "First pair only"),
                    (RoutingPreset::MonoAll, "Mono everywhere"),
                ] {
                    if ui.button(label).clicked() {
                        self.model.routes = preset.routes(self.model.channels());
                        self.changed = true;
                        ui.close();
                    }
                }
            });
        });
    }

    fn pair_row(&mut self, ui: &mut egui::Ui, pair: usize) {
        let label = self.model.pair_label(pair);
        ui.horizontal(|ui| {
            ui.strong(format!("{label:>5}"));
            for channel in [2 * pair, 2 * pair + 1] {
                if channel >= self.model.channels() {
                    continue;
                }
                let current = self.model.routes[channel];
                egui::ComboBox::from_id_salt(("route", channel)).width(60.0).selected_text(current.label()).show_ui(ui, |ui| {
                    for source in ChannelSource::ALL {
                        if ui.selectable_label(source == current, source.label()).clicked() {
                            self.model.routes[channel] = source;
                            self.changed = true;
                        }
                    }
                });
            }
            let volume = &mut self.model.volumes[pair];
            if ui.add(egui::Slider::new(&mut volume.level, 0.0..=1.0).show_value(false)).changed() {
                self.changed = true;
            }
            if ui.toggle_value(&mut volume.muted, "🔇").on_hover_text("Mute").changed() {
                self.changed = true;
            }
            for channel in [2 * pair, 2 * pair + 1] {
                if let Some(&level) = self.meters.get(channel) {
                    let db = 20.0 * level.max(1e-6).log10();
                    let fill = ((db + 60.0) / 60.0).clamp(0.0, 1.0);
                    ui.add(egui::ProgressBar::new(fill).desired_width(50.0).desired_height(8.0));
                }
            }
            // Aux output: plays another pair's chain.
            let leader = self.model.leader(pair);
            let candidates: Vec<usize> = (0..self.model.pair_count()).filter(|&p| p != pair && self.model.leader(p).is_none()).collect();
            egui::ComboBox::from_id_salt(("follows", pair))
                .selected_text(leader.map_or("Own chain".to_string(), |l| format!("Follows {}", self.model.pair_label(l))))
                .show_ui(ui, |ui| {
                    if ui.selectable_label(leader.is_none(), "Own chain").clicked() {
                        self.model.set_leader(pair, None);
                        self.changed = true;
                    }
                    for p in candidates {
                        if ui.selectable_label(leader == Some(p), format!("Follows {}", self.model.pair_label(p))).clicked() {
                            self.model.set_leader(pair, Some(p));
                            self.changed = true;
                        }
                    }
                });
        });
        if self.model.leader(pair).is_none() {
            self.chain_row(ui, pair);
        }
    }

    fn chain_row(&mut self, ui: &mut egui::Ui, pair: usize) {
        ui.horizontal_wrapped(|ui| {
            ui.add_space(48.0);
            if ui.toggle_value(&mut self.model.chain_bypassed[pair], "Bypass").on_hover_text("Bypass the whole chain").changed() {
                self.changed = true;
            }
            let mut remove = None;
            let mut swap = None;
            let count = self.model.chains[pair].len();
            for index in 0..count {
                let slot = &mut self.model.chains[pair][index];
                let (title, available) = match &slot.kind {
                    EffectKind::Eq { .. } => ("EQ".to_string(), true),
                    EffectKind::Lv2 { name, .. } => (name.clone(), false),
                    EffectKind::Jsfx { path, .. } => (format!("JSFX {}", file_stem(path)), false),
                    EffectKind::AudioUnit { component, .. } => (format!("AU {}", component.name), false),
                };
                ui.group(|ui| {
                    let button = egui::Button::new(&title).selected(!slot.bypassed);
                    let response = ui.add_enabled(available, button).on_hover_text("Click: open · right-click: bypass");
                    let response = if available { response } else { response.on_disabled_hover_text("Not available on Linux – kept in the setup, audio passes through") };
                    if response.clicked() {
                        if let EffectKind::Eq { .. } = slot.kind {
                            if !self.eq_windows.contains(&(pair, slot.id)) {
                                self.eq_windows.push((pair, slot.id));
                            }
                        }
                    }
                    if response.secondary_clicked() || ui.small_button(if slot.bypassed { "○" } else { "●" }).on_hover_text("Bypass").clicked() {
                        slot.bypassed = !slot.bypassed;
                        self.changed = true;
                    }
                    if index > 0 && ui.small_button("◀").clicked() {
                        swap = Some(index);
                    }
                    if ui.small_button("✕").clicked() {
                        remove = Some(index);
                    }
                });
            }
            if let Some(i) = swap {
                self.model.chains[pair].swap(i - 1, i);
                self.changed = true;
            }
            if let Some(i) = remove {
                let id = self.model.chains[pair][i].id;
                self.eq_windows.retain(|w| w.1 != id);
                self.model.remove_slot(pair, i);
                self.changed = true;
            }
            if ui.button("+ EQ").clicked() {
                if let Some(id) = self.model.add_eq(pair) {
                    self.eq_windows.push((pair, id));
                    self.changed = true;
                }
            }
            self.chain_files(ui, pair);
        });
    }

    fn chain_files(&mut self, ui: &mut egui::Ui, pair: usize) {
        if self.chain_names.len() <= pair {
            self.chain_names.resize(pair + 1, String::new());
        }
        ui.menu_button("Chain…", |ui| {
            let chains = Folders::list(&self.folders.chains, CHAIN_EXTENSION);
            if chains.is_empty() {
                ui.label("No saved chains");
            }
            for name in chains {
                if ui.button(&name).clicked() {
                    let path = self.folders.chains.join(format!("{name}.{CHAIN_EXTENSION}"));
                    match self.model.load_chain_file(pair, &path) {
                        Ok(notice) => self.message = notice,
                        Err(e) => self.message = Some(format!("“{name}” couldn't be loaded: {e}")),
                    }
                    self.eq_windows.retain(|w| w.0 != pair);
                    self.changed = true;
                    ui.close();
                }
            }
            ui.separator();
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.chain_names[pair]).hint_text("Name").desired_width(120.0));
                let name = self.chain_names[pair].trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save")).clicked() {
                    if let Err(e) = self.model.save_chain_file(pair, &name, &self.folders.chains) {
                        self.message = Some(format!("The chain couldn't be saved: {e}"));
                    }
                    ui.close();
                }
            });
        });
    }

    fn eq_editor(&mut self, ctx: &egui::Context, pair: usize, id: Uuid) -> bool {
        let title = format!("EQ – {}", self.model.pair_label(pair));
        let Some(profile_id) = self.model.chains[pair].iter().find(|s| s.id == id).and_then(|s| s.eq_profile_id()) else {
            return false;
        };
        let mut open = true;
        let mut changed = false;
        if let Some(profile) = self.model.profiles.get_mut(&profile_id) {
            egui::Window::new(title).id(egui::Id::unique(("eq", id))).open(&mut open).resizable(false).show(ctx, |ui| {
                ui.horizontal(|ui| {
                    for band in 0..FREQUENCIES.len() {
                        ui.vertical(|ui| {
                            let gain = &mut profile.gains[band];
                            changed |= ui
                                .add(egui::Slider::new(gain, eq::GAIN_RANGE.0..=eq::GAIN_RANGE.1).vertical().step_by(0.1).show_value(false))
                                .changed();
                            ui.label(format!("{:+.1}", gain));
                            let f = FREQUENCIES[band];
                            ui.small(if f >= 1000.0 { format!("{}k", f / 1000.0) } else { format!("{f}") });
                            let mut q = profile.q(band);
                            if ui.add(egui::DragValue::new(&mut q).range(eq::Q_RANGE.0..=eq::Q_RANGE.1).speed(0.02).max_decimals(2)).changed() {
                                if profile.qs.len() < FREQUENCIES.len() {
                                    profile.qs.resize(FREQUENCIES.len(), eq::DEFAULT_Q);
                                }
                                profile.qs[band] = eq::clamp_q(q);
                                changed = true;
                            }
                        });
                    }
                    ui.separator();
                    ui.vertical(|ui| {
                        changed |= ui.add(egui::Slider::new(&mut profile.preamp, -24.0..=12.0).vertical().step_by(0.1).show_value(false)).changed();
                        ui.label(format!("{:+.1}", profile.preamp));
                        ui.small("Preamp");
                    });
                });
                ui.horizontal(|ui| {
                    for (name, gains) in CURVES {
                        if ui.small_button(name).clicked() {
                            profile.gains = gains.to_vec();
                            changed = true;
                        }
                    }
                });
            });
        }
        if changed {
            self.changed = true;
        }
        open
    }
}

fn file_stem(path: &str) -> String {
    std::path::Path::new(path).file_stem().map_or(path.to_string(), |s| s.to_string_lossy().into_owned())
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = &ui.ctx().clone();
        if let Some(engine) = &self.engine {
            let peaks = engine.meters.take();
            self.meters.resize(peaks.len(), 0.0);
            for (m, p) in self.meters.iter_mut().zip(peaks) {
                *m = p.max(*m * 0.85); // falls back smoothly
            }
            ctx.request_repaint_after(Duration::from_millis(33));
        }
        egui::Panel::top("header").show(ui, |ui| {
            self.header(ui);
            if let Some(message) = self.message.clone() {
                ui.horizontal(|ui| {
                    ui.colored_label(ui.visuals().warn_fg_color, message);
                    if ui.small_button("✕").clicked() {
                        self.message = None;
                    }
                });
            }
        });
        egui::CentralPanel::default().show(ui, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| {
                let active = self.model.active_pairs();
                for pair in 0..self.model.pair_count() {
                    if !active.contains(&pair) {
                        ui.weak(format!("{} off", self.model.pair_label(pair)));
                        ui.horizontal(|ui| {
                            for channel in [2 * pair, 2 * pair + 1] {
                                if channel < self.model.channels() && ui.small_button(format!("Route {}", channel + 1)).clicked() {
                                    self.model.routes[channel] = if channel % 2 == 0 { ChannelSource::Left } else { ChannelSource::Right };
                                    self.changed = true;
                                }
                            }
                        });
                        continue;
                    }
                    self.pair_row(ui, pair);
                    ui.separator();
                }
            });
        });
        let windows = std::mem::take(&mut self.eq_windows);
        self.eq_windows = windows.into_iter().filter(|&(pair, id)| self.eq_editor(ctx, pair, id)).collect();

        self.commit();
        if self.save_due.is_some_and(|t| Instant::now() >= t) {
            self.save_due = None;
            self.save_current();
        } else if self.save_due.is_some() {
            ctx.request_repaint_after(Duration::from_millis(250));
        }
    }

    fn on_exit(&mut self) {
        self.save_current();
        self.stop();
    }
}
