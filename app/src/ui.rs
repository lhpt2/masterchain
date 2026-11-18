//! Windows on the background service: the main window, a rack per pair (all effects side by
//! side) and single effect windows. Each is its own OS window; any of them can be the first
//! one opened (`masterchain`, `masterchain rack 3/4`, `masterchain fx 3/4 2`), the others open
//! from there. Closing windows leaves the service – and the sound – running.

use crate::control::Client;
use crate::model::Model;
use crate::service::{PluginInfo, Snapshot};
use crate::theme::{self, Appearance};
use eframe::egui;
use masterchain_core::effects::{EffectKind, EffectSlot};
use masterchain_core::eq::{self, EqProfile, CURVES, FREQUENCIES};
use masterchain_core::json;
use masterchain_core::routing::{ChannelSource, RoutingPreset};
use masterchain_core::volume::gain_for_level;
use std::collections::{HashMap, HashSet};
use std::time::Duration;
use uuid::Uuid;

const STRIP_WIDTH: f32 = 128.0;
const STRIP_HEIGHT: f32 = 430.0;
const FX_LIST_HEIGHT: f32 = 132.0;
const FADER_HEIGHT: f32 = 140.0;

enum FxAction {
    Open(Uuid),
    Bypass(usize),
    Swap(usize),
    Remove(usize),
}

/// Lists for the menus, fetched when the setup changes (JSFX when the menu opens), not on
/// every frame.
#[derive(Default)]
struct Lists {
    scenes: Vec<String>,
    chains: Vec<String>,
    jsfx: Vec<(String, String)>,
    jsfx_loaded: Option<std::time::Instant>,
    filter: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum View {
    Main,
    Rack(usize),
    Effect(usize, Uuid),
}

pub struct App {
    client: Client,
    root: View,
    /// Further windows opened from this one.
    windows: Vec<View>,
    model: Model,
    snapshot: Snapshot,
    revision: u64,
    meters: Vec<f32>,
    scene_name: String,
    chain_names: Vec<String>,
    /// Local edits to send to the service.
    edited: bool,
    error: Option<String>,
    /// JSFX graphics: the last frame per slot, slots shown as sliders instead, the one with
    /// keyboard focus.
    textures: HashMap<Uuid, egui::TextureHandle>,
    show_sliders: HashSet<Uuid>,
    gfx_focus: Option<Uuid>,
    /// The look currently set up.
    applied: Option<Appearance>,
    lists: Lists,
    /// Window title last set.
    title: String,
    last_sent: std::time::Instant,
}

impl App {
    pub fn new(client: Client, root: View) -> Self {
        let mut app = Self {
            client,
            root,
            windows: Vec::new(),
            model: Model::new(2),
            snapshot: Snapshot::default(),
            revision: 0,
            meters: Vec::new(),
            scene_name: String::new(),
            chain_names: Vec::new(),
            edited: false,
            error: None,
            textures: HashMap::new(),
            show_sliders: HashSet::new(),
            gfx_focus: None,
            applied: None,
            lists: Lists::default(),
            title: String::new(),
            last_sent: std::time::Instant::now(),
        };
        app.fetch();
        app.scene_name = app.model.scene_name.clone();
        app
    }

    fn fetch(&mut self) {
        match self.client.request("snapshot").and_then(|t| json::from_str::<Snapshot>(&t).map_err(|e| e.to_string())) {
            Ok(snapshot) => {
                self.model.fit(snapshot.state.routes.len());
                self.model.apply_state(snapshot.state.clone());
                self.revision = snapshot.revision;
                self.snapshot = snapshot;
                let lines = |answer: Result<String, String>| answer.unwrap_or_default().lines().filter(|l| !l.is_empty()).map(str::to_string).collect();
                self.lists.scenes = lines(self.client.request("list scenes"));
                self.lists.chains = lines(self.client.request("list chains"));
            }
            Err(e) => self.error = Some(e),
        }
    }

    /// Runs a service command; the setup is fetched again afterwards.
    fn command(&mut self, command: &str) {
        self.send_edits_now(true);
        match self.client.request(command) {
            Ok(_) => self.error = None,
            Err(e) => self.error = Some(e),
        }
        self.revision = 0;
    }

    fn send_edits(&mut self) {
        self.send_edits_now(false);
    }

    /// Edits go to the service at most ~60 times a second (dragging a fader); `now` forces it.
    fn send_edits_now(&mut self, now: bool) {
        if !self.edited || (!now && self.last_sent.elapsed() < Duration::from_millis(16)) {
            return;
        }
        self.edited = false;
        self.last_sent = std::time::Instant::now();
        let state = json::to_string(&self.model.state()).map_err(|e| e.to_string());
        match state.and_then(|s| self.client.request(&format!("set-state {s}"))) {
            Ok(revision) => self.revision = revision.trim().parse().unwrap_or(0),
            Err(e) => self.error = Some(e),
        }
    }

    fn poll(&mut self) {
        match self.client.request("poll") {
            Ok(answer) => {
                let mut parts = answer.split_whitespace();
                let revision: u64 = parts.next().and_then(|r| r.parse().ok()).unwrap_or(0);
                let peaks: Vec<f32> = parts.filter_map(|p| p.parse().ok()).collect();
                self.meters.resize(peaks.len(), 0.0);
                for (m, p) in self.meters.iter_mut().zip(peaks) {
                    *m = p.max(*m * 0.85);
                }
                if revision != self.revision {
                    self.fetch();
                }
            }
            Err(e) => self.error = Some(e),
        }
    }

    fn open(&mut self, view: View) {
        if self.root != view && !self.windows.contains(&view) {
            self.windows.push(view);
        }
    }

    fn title(&self, view: View) -> String {
        match view {
            View::Main => "MasterChain".into(),
            View::Rack(pair) => format!("Rack {} – MasterChain", self.model.pair_label(pair)),
            View::Effect(pair, id) => {
                let name = self.model.chains.get(pair).and_then(|c| c.iter().find(|s| s.id == id)).map_or("Effect".into(), slot_title);
                format!("{name} – {}", self.model.pair_label(pair))
            }
        }
    }

    /// Whether a view still refers to something that exists.
    fn exists(&self, view: View) -> bool {
        match view {
            View::Main => true,
            View::Rack(pair) => pair < self.model.chains.len(),
            View::Effect(pair, id) => self.model.chains.get(pair).is_some_and(|c| c.iter().any(|s| s.id == id)),
        }
    }

    fn show(&mut self, ui: &mut egui::Ui, view: View) {
        match view {
            View::Main => self.main_view(ui),
            View::Rack(pair) => {
                egui::ScrollArea::horizontal().show(ui, |ui| self.rack(ui, pair));
            }
            View::Effect(pair, id) => {
                if let Some(index) = self.model.chains[pair].iter().position(|s| s.id == id) {
                    self.effect_panel(ui, pair, index, false);
                }
            }
        }
    }

    // --- Main window: toolbar and mixer (one strip per output pair, like REAPER's mixer) ---

    fn main_view(&mut self, ui: &mut egui::Ui) {
        egui::Panel::top("toolbar").show(ui, |ui| {
            ui.add_space(4.0);
            self.toolbar(ui);
            ui.add_space(2.0);
        });
        egui::Panel::bottom("status").show(ui, |ui| {
            ui.horizontal(|ui| {
                let message = self.error.clone().or(self.snapshot.message.clone());
                match message {
                    Some(message) => {
                        ui.colored_label(ui.visuals().warn_fg_color, message);
                        if ui.small_button("✕").clicked() {
                            self.error = None;
                            self.command("clear-message");
                        }
                    }
                    None => {
                        let state = if self.snapshot.running { "Running" } else { "Stopped" };
                        let scene = if self.model.scene_name.is_empty() { String::new() } else { format!(" · Scene “{}”", self.model.scene_name) };
                        ui.weak(format!("{state} · {} outputs{scene}", self.model.channels()));
                    }
                }
            });
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::both().show(ui, |ui| {
                // Strips as high as the window (at least STRIP_HEIGHT).
                let height = (ui.available_height() - 22.0).max(STRIP_HEIGHT);
                ui.horizontal_top(|ui| {
                    let active = self.model.active_pairs();
                    for pair in 0..self.model.pair_count() {
                        if active.contains(&pair) {
                            self.strip(ui, pair, height);
                        } else {
                            self.off_strip(ui, pair, height);
                        }
                    }
                });
            });
        });
    }

    fn toolbar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let running = self.snapshot.running;
            if ui.add(egui::Button::new(if running { "⏹" } else { "▶" }).selected(running)).on_hover_text(if running { "Stop" } else { "Start" }).clicked() {
                self.command(if running { "stop" } else { "start" });
            }
            ui.separator();
            let current = self.snapshot.state.device_name.clone();
            let mut chosen = None;
            egui::ComboBox::from_id_salt("device")
                .width(170.0)
                .selected_text(if current.is_empty() { "Output device…".to_string() } else { current.clone() })
                .show_ui(ui, |ui| {
                    for device in &self.snapshot.devices {
                        if ui.selectable_label(device.name == current, format!("{} ({} ch)", device.name, device.channels)).clicked() {
                            chosen = Some(device.name.clone());
                        }
                    }
                    ui.separator();
                    if ui.button("Look for devices again").clicked() {
                        chosen = Some(String::new());
                    }
                });
            match chosen {
                Some(name) if name.is_empty() => self.command("rescan"),
                Some(name) => self.command(&format!("device {name}")),
                None => {}
            }
            let mut make_default = self.snapshot.make_default;
            if ui
                .toggle_value(&mut make_default, "System output")
                .on_hover_text("Make “MasterChain Input” the default output, so every application plays through MasterChain")
                .changed()
            {
                self.command(if make_default { "default on" } else { "default off" });
            }
            ui.separator();

            let mut load = None;
            egui::ComboBox::from_id_salt("scenes")
                .width(140.0)
                .selected_text(if self.model.scene_name.is_empty() { "Scene…".to_string() } else { self.model.scene_name.clone() })
                .show_ui(ui, |ui| {
                    if self.lists.scenes.is_empty() {
                        ui.weak("No saved scenes");
                    }
                    for name in &self.lists.scenes {
                        if ui.selectable_label(*name == self.model.scene_name, name).clicked() {
                            load = Some(name.clone());
                        }
                    }
                });
            if let Some(name) = load {
                self.command(&format!("scene {name}"));
                self.scene_name = name;
            }
            ui.menu_button("Save…", |ui| {
                ui.add(egui::TextEdit::singleline(&mut self.scene_name).hint_text("Scene name").desired_width(160.0));
                let name = self.scene_name.trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save scene")).clicked() {
                    self.command(&format!("save-scene {name}"));
                    ui.close();
                }
            });
            ui.separator();
            ui.menu_button("Routing", |ui| {
                for (preset, label) in [
                    (RoutingPreset::StereoAllPairs, "Stereo on all pairs"),
                    (RoutingPreset::FirstPairOnly, "First pair only"),
                    (RoutingPreset::MonoAll, "Mono everywhere"),
                ] {
                    if ui.button(label).clicked() {
                        self.model.routes = preset.routes(self.model.channels());
                        self.edited = true;
                        ui.close();
                    }
                }
            });
            self.view_menu(ui);
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Quit").on_hover_text("Stop MasterChain completely (closing the window keeps it running)").clicked() {
                    let _ = self.client.request("quit");
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
            });
        });
    }

    fn view_menu(&mut self, ui: &mut egui::Ui) {
        let appearance = self.snapshot.appearance;
        ui.menu_button("View", |ui| {
            if ui.radio(appearance.glass, "Glass").clicked() {
                self.command("appearance glass");
            }
            if ui.radio(!appearance.glass, "Classic").clicked() {
                self.command("appearance classic");
            }
            ui.separator();
            let mut transparent = appearance.transparent;
            if ui.checkbox(&mut transparent, "Transparent windows").on_hover_text("The desktop shows through (needs a compositor)").changed() {
                self.command(if transparent { "appearance transparent on" } else { "appearance transparent off" });
            }
            let mut opacity = appearance.opacity;
            let slider = ui.add_enabled(appearance.transparent, egui::Slider::new(&mut opacity, 0.15..=1.0).text("Opacity").show_value(false));
            if slider.changed() {
                self.snapshot.appearance.opacity = opacity; // live, sent when let go
            }
            if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
                self.command(&format!("appearance opacity {opacity:.2}"));
            }
        });
    }

    /// A pair that's off: narrow, with buttons to route it.
    fn off_strip(&mut self, ui: &mut egui::Ui, pair: usize, height: f32) {
        theme::card(ui).show(ui, |ui| {
            ui.set_width(56.0);
            ui.set_min_height(height);
            ui.vertical_centered(|ui| {
                ui.weak("off");
                ui.add_space(8.0);
                for channel in [2 * pair, 2 * pair + 1] {
                    if channel < self.model.channels() && ui.small_button(format!("{}", channel + 1)).on_hover_text("Route this output").clicked() {
                        self.model.routes[channel] = if channel % 2 == 0 { ChannelSource::Left } else { ChannelSource::Right };
                        self.edited = true;
                    }
                }
                ui.add_space((height - 110.0).max(0.0));
                ui.weak(self.model.pair_label(pair));
            });
        });
    }

    /// A channel strip: effect chain, routing, fader with meters, mute, name.
    fn strip(&mut self, ui: &mut egui::Ui, pair: usize, height: f32) {
        theme::card(ui).show(ui, |ui| {
            ui.set_width(STRIP_WIDTH);
            ui.set_min_height(height);
            ui.vertical(|ui| {
                match self.model.leader(pair) {
                    None => self.fx_list(ui, pair),
                    Some(leader) => {
                        ui.allocate_ui(egui::vec2(STRIP_WIDTH, FX_LIST_HEIGHT + 38.0), |ui| {
                            ui.set_min_height(FX_LIST_HEIGHT + 38.0);
                            ui.vertical_centered(|ui| {
                                ui.add_space(30.0);
                                ui.weak(format!("Plays the chain\nof {}", self.model.pair_label(leader)));
                            });
                        });
                    }
                }
                ui.separator();
                self.routing(ui, pair);
                ui.separator();
                self.fader(ui, pair);
                let label = self.model.pair_label(pair);
                ui.with_layout(egui::Layout::bottom_up(egui::Align::Center), |ui| {
                    ui.strong(egui::RichText::new(label).size(15.0));
                });
            });
        });
    }

    fn fx_list(&mut self, ui: &mut egui::Ui, pair: usize) {
        ui.horizontal(|ui| {
            let mut on = !self.model.chain_bypassed[pair];
            if ui.toggle_value(&mut on, "FX").on_hover_text("Effect chain on/off").changed() {
                self.model.chain_bypassed[pair] = !on;
                self.edited = true;
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.small_button("▤").on_hover_text("Rack: all effects in one window").clicked() {
                    self.open(View::Rack(pair));
                }
                self.chain_menu(ui, pair);
            });
        });
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        egui::Frame::new().fill(ui.visuals().extreme_bg_color).corner_radius(6).inner_margin(3).show(ui, |ui| {
            ui.set_min_size(egui::vec2(STRIP_WIDTH - 6.0, FX_LIST_HEIGHT));
            for (index, slot) in self.model.chains[pair].iter().enumerate() {
                let available = slot_available(slot);
                let mut text = egui::RichText::new(slot_title(slot));
                if slot.bypassed || chain_off || !available {
                    text = text.weak();
                }
                if slot.bypassed {
                    text = text.strikethrough();
                }
                let row = ui
                    .add_sized([STRIP_WIDTH - 6.0, 20.0], egui::Button::selectable(false, text).truncate())
                    .on_hover_text(if available { "Click: open · right-click: more" } else { "Not available on Linux – audio passes through" });
                if row.clicked() && available {
                    action = Some(FxAction::Open(slot.id));
                }
                if row.middle_clicked() {
                    action = Some(FxAction::Bypass(index));
                }
                row.context_menu(|ui| {
                    if available && ui.button("Open").clicked() {
                        action = Some(FxAction::Open(slot.id));
                    }
                    if ui.button(if slot.bypassed { "Turn on" } else { "Bypass" }).clicked() {
                        action = Some(FxAction::Bypass(index));
                    }
                    if index > 0 && ui.button("Move up").clicked() {
                        action = Some(FxAction::Swap(index - 1));
                    }
                    if index + 1 < self.model.chains[pair].len() && ui.button("Move down").clicked() {
                        action = Some(FxAction::Swap(index));
                    }
                    ui.separator();
                    if ui.button("Remove").clicked() {
                        action = Some(FxAction::Remove(index));
                    }
                });
            }
            self.add_menu(ui, pair);
        });
        match action {
            Some(FxAction::Open(id)) => self.open(View::Effect(pair, id)),
            Some(FxAction::Bypass(i)) => {
                let slot = &mut self.model.chains[pair][i];
                slot.bypassed = !slot.bypassed;
                self.edited = true;
            }
            Some(FxAction::Swap(i)) => {
                self.model.chains[pair].swap(i, i + 1);
                self.edited = true;
            }
            Some(FxAction::Remove(i)) => {
                self.model.remove_slot(pair, i);
                self.edited = true;
            }
            None => {}
        }
    }

    /// "+": the built-in EQ and the JSFX effects found (with a filter).
    fn add_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        if self.model.chains[pair].len() >= masterchain_core::effects::MAX_SLOTS_PER_PAIR {
            return;
        }
        let label = self.model.pair_label(pair);
        ui.menu_button("+", |ui| {
            if ui.button("10-band EQ").clicked() {
                if let Some(id) = self.model.add_eq(pair) {
                    self.edited = true;
                    self.open(View::Effect(pair, id));
                }
                ui.close();
            }
            ui.separator();
            // The JSFX folders are scanned when the menu opens, not on every frame.
            if self.lists.jsfx_loaded.is_none_or(|t| t.elapsed() > Duration::from_secs(10)) {
                let files = self.client.request("list jsfx").unwrap_or_default();
                self.lists.jsfx = files.lines().filter_map(|l| l.split_once('\t')).map(|(n, p)| (n.to_string(), p.to_string())).collect();
                self.lists.jsfx_loaded = Some(std::time::Instant::now());
            }
            if self.lists.jsfx.is_empty() {
                ui.weak("No JSFX effects found.\nPut them in ~/.local/share/masterchain/jsfx\n(REAPER's Effects folder is searched too).");
                return;
            }
            ui.add(egui::TextEdit::singleline(&mut self.lists.filter).hint_text("Filter JSFX…").desired_width(220.0));
            let filter = self.lists.filter.to_lowercase();
            let mut chosen = None;
            egui::ScrollArea::vertical().max_height(360.0).show(ui, |ui| {
                for (name, path) in self.lists.jsfx.iter().filter(|(n, _)| filter.is_empty() || n.to_lowercase().contains(&filter)) {
                    if ui.button(name).on_hover_text(path).clicked() {
                        chosen = Some(path.clone());
                    }
                }
            });
            if let Some(path) = chosen {
                self.command(&format!("add {label} {path}")); // reports a compile error
                self.fetch();
                if let Some(slot) = self.model.chains[pair].last().filter(|_| self.error.is_none()) {
                    self.open(View::Effect(pair, slot.id));
                }
                ui.close();
            }
        });
    }

    fn chain_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        if self.chain_names.len() <= pair {
            self.chain_names.resize(pair + 1, String::new());
        }
        let label = self.model.pair_label(pair);
        ui.menu_button("…", |ui| {
            ui.label("Load chain");
            if self.lists.chains.is_empty() {
                ui.weak("No saved chains");
            }
            let mut chosen = None;
            for name in &self.lists.chains {
                if ui.button(name).clicked() {
                    chosen = Some(name.clone());
                }
            }
            if let Some(name) = chosen {
                self.command(&format!("chain {label} {name}"));
                ui.close();
            }
            ui.separator();
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.chain_names[pair]).hint_text("Name").desired_width(120.0));
                let name = self.chain_names[pair].trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save")).clicked() {
                    self.command(&format!("save-chain {label} {name}"));
                    ui.close();
                }
            });
        });
    }

    fn routing(&mut self, ui: &mut egui::Ui, pair: usize) {
        ui.horizontal(|ui| {
            for channel in [2 * pair, 2 * pair + 1] {
                if channel >= self.model.channels() {
                    continue;
                }
                let current = self.model.routes[channel];
                egui::ComboBox::from_id_salt(("route", channel))
                    .width(STRIP_WIDTH / 2.0 - 12.0)
                    .selected_text(current.label())
                    .show_ui(ui, |ui| {
                        for source in ChannelSource::ALL {
                            if ui.selectable_label(source == current, source.label()).clicked() {
                                self.model.routes[channel] = source;
                                self.edited = true;
                            }
                        }
                    })
                    .response
                    .on_hover_text(format!("Output {}", channel + 1));
            }
        });
        let leader = self.model.leader(pair);
        let candidates: Vec<usize> = (0..self.model.pair_count()).filter(|&p| p != pair && self.model.leader(p).is_none()).collect();
        egui::ComboBox::from_id_salt(("follows", pair))
            .width(STRIP_WIDTH - 8.0)
            .selected_text(leader.map_or("Own chain".to_string(), |l| format!("Follows {}", self.model.pair_label(l))))
            .show_ui(ui, |ui| {
                if ui.selectable_label(leader.is_none(), "Own chain").clicked() {
                    self.model.set_leader(pair, None);
                    self.edited = true;
                }
                for p in candidates {
                    if ui.selectable_label(leader == Some(p), format!("Follows {}", self.model.pair_label(p))).clicked() {
                        self.model.set_leader(pair, Some(p));
                        self.edited = true;
                    }
                }
            });
    }

    /// Vertical fader with the pair's two meters beside it, the level in dB and mute.
    fn fader(&mut self, ui: &mut egui::Ui, pair: usize) {
        let meters = [self.meters.get(2 * pair).copied(), self.meters.get(2 * pair + 1).copied()];
        let volume = &mut self.model.volumes[pair];
        ui.horizontal(|ui| {
            ui.add_space(14.0);
            let style = ui.style_mut();
            style.spacing.slider_width = FADER_HEIGHT;
            let fader = ui.add(egui::Slider::new(&mut volume.level, 0.0..=1.0).vertical().show_value(false));
            if fader.double_clicked() {
                volume.level = 1.0;
            }
            self.edited |= fader.changed() || fader.double_clicked();
            ui.add_space(10.0);
            for level in meters.into_iter().flatten() {
                meter(ui, level, volume.muted);
            }
        });
        let gain = gain_for_level(volume.level);
        let db = if gain <= 0.0 { "-inf".to_string() } else { format!("{:+.1} dB", 20.0 * gain.log10()) };
        ui.vertical_centered(|ui| {
            ui.monospace(db);
            let mute = egui::Button::new(egui::RichText::new("M").strong()).selected(volume.muted).min_size(egui::vec2(36.0, 22.0));
            if ui.add(mute).on_hover_text("Mute").clicked() {
                volume.muted = !volume.muted;
                self.edited = true;
            }
        });
    }

    fn plugin(&self, slot: Uuid) -> Option<&PluginInfo> {
        self.snapshot.plugins.iter().find(|p| p.slot == slot)
    }

    // --- Rack and effect windows -------------------------------------------------------------

    fn rack(&mut self, ui: &mut egui::Ui, pair: usize) {
        ui.horizontal_top(|ui| {
            if self.model.chains[pair].is_empty() {
                ui.label("No effects on this output.");
            }
            for index in 0..self.model.chains[pair].len() {
                theme::card(ui).show(ui, |ui| {
                    ui.vertical(|ui| self.effect_panel(ui, pair, index, true));
                });
            }
        });
    }

    /// An effect's controls; in the rack with a title bar (bypass, own window).
    fn effect_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, in_rack: bool) {
        let slot = self.model.chains[pair][index].clone();
        if in_rack {
            ui.horizontal(|ui| {
                ui.strong(slot_title(&slot));
                let mut on = !slot.bypassed;
                let text = if on { "On" } else { "Off" };
                if ui.toggle_value(&mut on, text).changed() {
                    self.model.chains[pair][index].bypassed = !on;
                    self.edited = true;
                }
                if slot_available(&slot) && ui.small_button("⧉").on_hover_text("Open in its own window").clicked() {
                    self.open(View::Effect(pair, slot.id));
                }
            });
        }
        match &slot.kind {
            EffectKind::Eq { profile_id } => {
                if let Some(profile) = self.model.profiles.get_mut(profile_id) {
                    self.edited |= eq_editor(ui, profile);
                }
            }
            EffectKind::Jsfx { .. } => self.jsfx_panel(ui, pair, index, !in_rack),
            _ => {
                ui.weak("Not available on Linux –\nkept in the setup,\naudio passes through.");
            }
        }
    }
}

impl App {
    fn jsfx_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, fill: bool) {
        let id = self.model.chains[pair][index].id;
        let Some(plugin) = self.plugin(id).cloned() else {
            ui.weak("Loading…");
            return;
        };
        if let Some(error) = &plugin.error {
            ui.colored_label(ui.visuals().warn_fg_color, error);
            ui.weak("Audio passes through.");
            return;
        }
        if let Some(size) = plugin.gfx {
            let mut sliders = self.show_sliders.contains(&id);
            ui.horizontal(|ui| {
                if ui.selectable_label(!sliders, "Graphics").clicked() {
                    sliders = false;
                }
                if ui.selectable_label(sliders, "Sliders").clicked() {
                    sliders = true;
                }
            });
            if sliders {
                self.show_sliders.insert(id);
            } else {
                self.show_sliders.remove(&id);
                self.gfx_view(ui, id, size, fill);
                return;
            }
        }
        if !plugin.author.is_empty() {
            ui.weak(format!("{} · {}", plugin.name, plugin.author));
        }
        let EffectKind::Jsfx { sliders, .. } = &mut self.model.chains[pair][index].kind else { return };
        let mut changed = false;
        egui::Grid::new(("jsfx", id)).num_columns(2).striped(true).show(ui, |ui| {
            for s in &plugin.sliders {
                let mut value = sliders.get(&s.index).copied().unwrap_or(s.default);
                ui.label(&s.name);
                if !s.choices.is_empty() {
                    let current = s.choices.get(value.round().max(0.0) as usize).cloned().unwrap_or_else(|| format!("{value}"));
                    egui::ComboBox::from_id_salt(("choice", id, s.index)).selected_text(current).show_ui(ui, |ui| {
                        for (i, choice) in s.choices.iter().enumerate() {
                            let v = s.min + i as f64;
                            if ui.selectable_label(value == v, choice).clicked() {
                                value = v;
                                changed = true;
                                sliders.insert(s.index, value);
                            }
                        }
                    });
                } else {
                    let (lo, hi) = if s.min <= s.max { (s.min, s.max) } else { (s.max, s.min) };
                    let mut slider = egui::Slider::new(&mut value, lo..=hi);
                    if s.step > 0.0 {
                        slider = slider.step_by(s.step);
                    }
                    if ui.add(slider).changed() {
                        sliders.insert(s.index, value);
                        changed = true;
                    }
                }
                ui.end_row();
            }
        });
        if plugin.sliders.is_empty() {
            ui.weak("No controls.");
        }
        self.edited |= changed;
    }
}

impl App {
    /// An effect's own graphics: rendered by the service, shown here, input passed back.
    fn gfx_view(&mut self, ui: &mut egui::Ui, id: Uuid, requested: (u32, u32), fill: bool) {
        let size = if fill {
            ui.available_size().max(egui::vec2(120.0, 80.0))
        } else {
            egui::vec2(requested.0 as f32, requested.1 as f32)
        };
        let (rect, response) = ui.allocate_exact_size(size, egui::Sense::click_and_drag());
        if response.clicked() || response.drag_started() || response.secondary_clicked() {
            self.gfx_focus = Some(id);
        }
        let focused = self.gfx_focus == Some(id);
        let ppp = ui.ctx().pixels_per_point();
        let (input, keys) = ui.input(|i| {
            let m = i.modifiers;
            let mods = ((m.shift as u32) * masterchain_ysfx::MOD_SHIFT) | ((m.ctrl as u32) * masterchain_ysfx::MOD_CTRL) | ((m.alt as u32) * masterchain_ysfx::MOD_ALT) | ((m.mac_cmd as u32) * masterchain_ysfx::MOD_SUPER);
            let pos = i.pointer.latest_pos().map_or(egui::pos2(-1.0, -1.0), |p| ((p - rect.min) * ppp).to_pos2());
            let buttons = ((i.pointer.primary_down() as u32) * masterchain_ysfx::BUTTON_LEFT) | ((i.pointer.middle_down() as u32) * masterchain_ysfx::BUTTON_MIDDLE) | ((i.pointer.secondary_down() as u32) * masterchain_ysfx::BUTTON_RIGHT);
            let over = i.pointer.latest_pos().is_some_and(|p| rect.contains(p));
            let (wheel, hwheel) = if over { (i.smooth_scroll_delta().y / 50.0, i.smooth_scroll_delta().x / 50.0) } else { (0.0, 0.0) };
            let mut keys = Vec::new();
            if focused {
                for event in &i.events {
                    match event {
                        egui::Event::Text(text) => {
                            for c in text.chars() {
                                keys.push(format!("{mods}:{}:1", c as u32));
                                keys.push(format!("{mods}:{}:0", c as u32));
                            }
                        }
                        egui::Event::Key { key, pressed, modifiers, .. } => {
                            let code = key_code(*key, modifiers.ctrl || modifiers.alt);
                            if let Some(code) = code {
                                keys.push(format!("{mods}:{code}:{}", *pressed as u8));
                            }
                        }
                        _ => {}
                    }
                }
            }
            let input = format!(
                "{} {} {} {:.0} {:.0} {buttons} {mods} {wheel:.3} {hwheel:.3} {} {}",
                (size.x * ppp) as u32,
                (size.y * ppp) as u32,
                ppp,
                pos.x,
                pos.y,
                focused as u8,
                over as u8
            );
            (input, keys)
        });
        let answer = self.client.request(&format!("gfx {id} {input} {}", keys.join(" ")));
        let parts: Vec<String> = answer.as_deref().unwrap_or("").splitn(5, ' ').map(str::to_string).collect();
        if let [w, h, changed, _fps, path] = parts.as_slice() {
            let (w, h): (usize, usize) = (w.parse().unwrap_or(0), h.parse().unwrap_or(0));
            if changed == "1" || !self.textures.contains_key(&id) {
                if let Ok(mut pixels) = std::fs::read(path) {
                    if pixels.len() == w * h * 4 && w > 0 {
                        for px in pixels.as_chunks_mut::<4>().0 {
                            px.swap(0, 2); // BGRA → RGBA
                            px[3] = 255;
                        }
                        let image = egui::ColorImage::from_rgba_unmultiplied([w, h], &pixels);
                        match self.textures.get_mut(&id) {
                            Some(texture) => texture.set(image, egui::TextureOptions::LINEAR),
                            None => {
                                let texture = ui.ctx().load_texture(format!("gfx-{id}"), image, egui::TextureOptions::LINEAR);
                                self.textures.insert(id, texture);
                            }
                        }
                    }
                }
            }
        } else if let Err(e) = answer {
            ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, e, egui::FontId::default(), ui.visuals().warn_fg_color);
        }
        if let Some(texture) = self.textures.get(&id) {
            let uv = egui::Rect::from_min_max(egui::pos2(0.0, 0.0), egui::pos2(1.0, 1.0));
            ui.painter().image(texture.id(), rect, uv, egui::Color32::WHITE);
        }
        if focused {
            ui.painter().rect_stroke(rect, 2.0, ui.visuals().selection.stroke, egui::StrokeKind::Outside);
        }
    }
}

/// ysfx key code for keys that don't come as text (and letters with Ctrl/Alt).
fn key_code(key: egui::Key, with_modifier: bool) -> Option<u32> {
    use egui::Key::*;
    use masterchain_ysfx::keys;
    Some(match key {
        Backspace => keys::BACKSPACE,
        Escape => keys::ESCAPE,
        Delete => keys::DELETE,
        Enter => 13,
        Tab => 9,
        ArrowLeft => keys::LEFT,
        ArrowUp => keys::UP,
        ArrowRight => keys::RIGHT,
        ArrowDown => keys::DOWN,
        PageUp => keys::PAGE_UP,
        PageDown => keys::PAGE_DOWN,
        Home => keys::HOME,
        End => keys::END,
        Insert => keys::INSERT,
        F1 | F2 | F3 | F4 | F5 | F6 | F7 | F8 | F9 | F10 | F11 | F12 => {
            keys::F1 + ["F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12"].iter().position(|n| *n == key.name())? as u32
        }
        _ if with_modifier => {
            let name = key.name();
            let c = name.chars().next()?;
            if name.len() == 1 && c.is_ascii_alphanumeric() {
                c.to_ascii_lowercase() as u32
            } else {
                return None;
            }
        }
        _ => return None,
    })
}

/// A vertical peak meter (−60 … 0 dB), green, yellow above −12 dB, red above −3 dB.
fn meter(ui: &mut egui::Ui, level: f32, muted: bool) {
    let (rect, _) = ui.allocate_exact_size(egui::vec2(7.0, FADER_HEIGHT), egui::Sense::hover());
    let painter = ui.painter();
    painter.rect_filled(rect, 3.0, ui.visuals().extreme_bg_color);
    let db = 20.0 * level.max(1e-6).log10();
    let fill = ((db + 60.0) / 60.0).clamp(0.0, 1.0);
    if fill > 0.0 {
        let color = if muted {
            egui::Color32::GRAY
        } else if db > -3.0 {
            egui::Color32::from_rgb(255, 69, 58)
        } else if db > -12.0 {
            egui::Color32::from_rgb(255, 214, 10)
        } else {
            egui::Color32::from_rgb(48, 209, 88)
        };
        let top = rect.bottom() - rect.height() * fill;
        painter.rect_filled(egui::Rect::from_min_max(egui::pos2(rect.left(), top), rect.right_bottom()), 3.0, color);
    }
}

fn slot_title(slot: &EffectSlot) -> String {
    match &slot.kind {
        EffectKind::Eq { .. } => "EQ".into(),
        EffectKind::Lv2 { name, .. } => name.clone(),
        EffectKind::Jsfx { path, .. } => std::path::Path::new(path).file_stem().map_or(path.clone(), |s| s.to_string_lossy().into_owned()),
        EffectKind::AudioUnit { component, .. } => format!("AU {}", component.name),
    }
}

fn slot_available(slot: &EffectSlot) -> bool {
    matches!(slot.kind, EffectKind::Eq { .. } | EffectKind::Jsfx { .. })
}

/// The 10-band EQ: a vertical slider, value, frequency and Q per band, preamp, curves.
fn eq_editor(ui: &mut egui::Ui, profile: &mut EqProfile) -> bool {
    let mut changed = false;
    ui.horizontal(|ui| {
        for (band, &f) in FREQUENCIES.iter().enumerate() {
            ui.vertical(|ui| {
                let gain = &mut profile.gains[band];
                changed |= ui.add(egui::Slider::new(gain, eq::GAIN_RANGE.0..=eq::GAIN_RANGE.1).vertical().step_by(0.1).show_value(false)).changed();
                ui.label(format!("{:+.1}", gain));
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
    ui.horizontal_wrapped(|ui| {
        for (name, gains) in CURVES {
            if ui.small_button(name).clicked() {
                profile.gains = gains.to_vec();
                changed = true;
            }
        }
    });
    changed
}

impl eframe::App for App {
    fn clear_color(&self, _visuals: &egui::Visuals) -> [f32; 4] {
        Appearance::clear_color()
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        self.poll();
        if self.applied != Some(self.snapshot.appearance) {
            self.snapshot.appearance.apply(&ctx);
            self.applied = Some(self.snapshot.appearance);
        }
        if !self.exists(self.root) {
            ctx.send_viewport_cmd(egui::ViewportCommand::Close);
            return;
        }
        let title = self.title(self.root);
        if title != self.title {
            ctx.send_viewport_cmd(egui::ViewportCommand::Title(title.clone()));
            self.title = title;
        }
        let root = self.root;
        if root == View::Main {
            self.show(ui, root);
        } else {
            egui::CentralPanel::default().show(ui, |ui| {
                theme::backdrop(ui, &self.snapshot.appearance);
                self.show(ui, root)
            });
        }

        // Further windows, each its own OS window.
        let windows = std::mem::take(&mut self.windows);
        let mut kept = Vec::new();
        for view in windows {
            if !self.exists(view) {
                continue;
            }
            let id = egui::ViewportId::from_hash_of(format!("{view:?}"));
            let builder = egui::ViewportBuilder::default().with_title(self.title(view)).with_transparent(true).with_inner_size(match view {
                View::Main => [900.0, 600.0],
                View::Rack(_) => [900.0, 330.0],
                View::Effect(..) => [520.0, 300.0],
            });
            let open = ctx.show_viewport_immediate(id, builder, |ui, _| {
                egui::CentralPanel::default().show(ui, |ui| {
                    theme::backdrop(ui, &self.snapshot.appearance);
                    self.show(ui, view)
                });
                !ui.ctx().input(|i| i.viewport().close_requested())
            });
            if open {
                kept.push(view);
            }
        }
        kept.extend(std::mem::take(&mut self.windows)); // opened from the further windows
        self.windows = kept;

        self.send_edits();
        ctx.request_repaint_after(Duration::from_millis(40));
    }
}
