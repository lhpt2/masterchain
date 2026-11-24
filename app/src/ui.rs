//! Windows on the background service: the main window, a rack per pair (all effects side by
//! side) and single effect windows. Each is its own OS window; any of them can be the first
//! one opened (`masterchain`, `masterchain rack 3/4`, `masterchain fx 3/4 2`), the others open
//! from there. Closing windows leaves the service – and the sound – running.

use crate::control::Client;
use crate::model::Model;
use crate::service::{BrowserEntry, PluginInfo, SliderInfo, Snapshot};
use crate::theme::{self, Appearance};
use eframe::egui;
use masterchain_core::effects::{EffectKind, EffectSlot};
use masterchain_core::eq::{self, EqProfile, CURVES, FREQUENCIES};
use masterchain_core::json;
use masterchain_core::rpl;
use masterchain_core::routing::{ChannelSource, RoutingPreset};
use masterchain_core::volume::gain_for_level;
use std::collections::{HashMap, HashSet};
use std::time::Duration;
use uuid::Uuid;

/// The fader's length and the room for its dB value (the meters line up under it).
const FADER_WIDTH: f32 = 240.0;
const DB_WIDTH: f32 = 78.0;

enum FxAction {
    /// Show the effect (in the FX window of its pair).
    Open(Uuid),
    Bypass(usize),
    Swap(usize),
    Remove(usize),
    /// Another effect in its place (chosen in the browser).
    Replace(usize),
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
    /// A pair's FX window: the chain on the left, the selected effect on the right.
    Chain(usize),
    /// Effects and FX chains to add.
    Browser,
    /// Rules: which applications play on which output.
    Rules,
}

#[derive(Clone, Debug, Default, PartialEq)]
enum Category {
    #[default]
    All,
    BuiltIn,
    Kind(String),
    Sub(String, String),
    Chains,
}

#[derive(Default)]
struct Browser {
    entries: Vec<BrowserEntry>,
    loaded: bool,
    focused: bool,
    category: Category,
    search: String,
    /// (kind, id)
    selected: Option<(String, String)>,
    /// The pair effects are added to.
    target: usize,
    /// Replacing this effect (pair, slot) instead of adding one.
    replace: Option<(usize, Uuid)>,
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
    /// Selected effect per pair (FX windows).
    selected: HashMap<usize, Uuid>,
    /// A window to bring to the front.
    focus: Option<View>,
    browser: Browser,
    preset_edit: String,
    rename_edit: String,
    folders: crate::model::Folders,
    /// Effect presets per slot: the library that comes with it, and yours.
    preset_banks: HashMap<Uuid, (Option<rpl::Bank>, rpl::Bank)>,
    /// The effect preset applied last, per slot.
    applied_preset: HashMap<Uuid, String>,
    preset_save_name: String,
    /// LV2 plugin windows by slot, and the plugin list they're made from (read when needed).
    lv2_uis: HashMap<Uuid, masterchain_lv2::PluginUi>,
    lv2_world: Option<masterchain_lv2::World>,
    /// The kind of window an LV2 plugin (by URI) has, if MasterChain can show it.
    lv2_has_ui: HashMap<String, Option<masterchain_lv2::UiKind>>,
    /// Helper processes showing GTK plugin windows, by slot.
    lv2_helpers: HashMap<Uuid, std::process::Child>,
    /// LV2 presets by plugin URI (read when the menu opens).
    lv2_presets: HashMap<String, Vec<masterchain_lv2::Preset>>,
    /// A menu a JSFX opened (its graphics wait for the choice).
    gfx_menu: Option<GfxMenu>,
    /// Rules being edited (sent when a field is left or something else changes).
    rules_edit: Option<Vec<crate::rules::Rule>>,
    /// The applications playing now, and when they were last asked for.
    streams: Vec<crate::service::StreamInfo>,
    streams_loaded: Option<std::time::Instant>,
}

/// A JSFX's menu (gfx_showmenu), shown where it asked.
struct GfxMenu {
    slot: Uuid,
    position: egui::Pos2,
    items: Vec<MenuItem>,
    /// Shown already (the popup keeps itself open from then on).
    shown: bool,
}

#[derive(Clone, Debug, PartialEq)]
enum MenuItem {
    Item { id: i32, label: String, checked: bool, enabled: bool },
    Separator,
    Sub { label: String, items: Vec<MenuItem> },
}

/// Parses a menu as REAPER's gfx_showmenu takes it: items separated by `|`; `#` greyed out,
/// `!` checked, `>` starts a submenu (that item is its title), `<` ends it (with that item);
/// an empty item is a separator. Items are numbered from 1, submenu titles not counted.
fn parse_menu(spec: &str) -> Vec<MenuItem> {
    let mut levels: Vec<(String, Vec<MenuItem>)> = vec![(String::new(), Vec::new())];
    let mut next = 1;
    for raw in spec.split('|') {
        let (mut greyed, mut checked, mut opens, mut closes) = (false, false, false, false);
        let mut label = raw;
        while let Some(c) = label.chars().next() {
            match c {
                '#' => greyed = true,
                '!' => checked = true,
                '>' => opens = true,
                '<' => closes = true,
                _ => break,
            }
            label = &label[1..];
        }
        if opens {
            levels.push((label.to_string(), Vec::new()));
        } else {
            let item = if label.is_empty() {
                MenuItem::Separator
            } else {
                let item = MenuItem::Item { id: next, label: label.to_string(), checked, enabled: !greyed };
                next += 1;
                item
            };
            if let Some(level) = levels.last_mut() {
                level.1.push(item);
            }
        }
        if closes && levels.len() > 1 {
            let (title, items) = levels.pop().unwrap();
            if let Some(parent) = levels.last_mut() {
                parent.1.push(MenuItem::Sub { label: title, items });
            }
        }
    }
    while levels.len() > 1 {
        let (title, items) = levels.pop().unwrap();
        levels.last_mut().unwrap().1.push(MenuItem::Sub { label: title, items });
    }
    levels.pop().map(|l| l.1).unwrap_or_default()
}

/// Shows menu items; the chosen one's number.
fn menu_items(ui: &mut egui::Ui, items: &[MenuItem]) -> Option<i32> {
    let mut chosen = None;
    for item in items {
        match item {
            MenuItem::Item { id, label, checked, enabled } => {
                let text = if *checked { format!("✔ {label}") } else { format!("    {label}") };
                if ui.add_enabled(*enabled, egui::Button::new(text).frame(false)).clicked() {
                    chosen = Some(*id);
                }
            }
            MenuItem::Separator => {
                ui.separator();
            }
            MenuItem::Sub { label, items } => {
                ui.menu_button(format!("    {label}"), |ui| {
                    if let Some(id) = menu_items(ui, items) {
                        chosen = Some(id);
                    }
                });
            }
        }
    }
    chosen
}

impl App {
    pub fn new(client: Client, root: View, select: Option<Uuid>) -> Self {
        let mut app = Self {
            client,
            root,
            windows: Vec::new(),
            model: Model::new(),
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
            selected: HashMap::new(),
            focus: None,
            browser: Browser::default(),
            preset_edit: String::new(),
            rename_edit: String::new(),
            folders: crate::model::Folders::new(),
            preset_banks: HashMap::new(),
            applied_preset: HashMap::new(),
            preset_save_name: String::new(),
            lv2_uis: HashMap::new(),
            lv2_world: None,
            lv2_has_ui: HashMap::new(),
            lv2_helpers: HashMap::new(),
            lv2_presets: HashMap::new(),
            gfx_menu: None,
            rules_edit: None,
            streams: Vec::new(),
            streams_loaded: None,
        };
        app.fetch();
        app.scene_name = app.model.scene_name.clone();
        if let (View::Chain(pair), Some(id)) = (root, select) {
            app.selected.insert(pair, id);
        }
        app
    }

    fn fetch(&mut self) {
        match self.client.request("snapshot").and_then(|t| json::from_str::<Snapshot>(&t).map_err(|e| e.to_string())) {
            Ok(snapshot) => {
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
        self.focus = Some(view);
    }

    /// Shows an effect: selected in its pair's FX window, which opens (or comes to the front).
    fn open_effect(&mut self, pair: usize, id: Uuid) {
        self.selected.insert(pair, id);
        self.open(View::Chain(pair));
    }

    fn title(&self, view: View) -> String {
        match view {
            View::Main => "MasterChain".into(),
            View::Rack(pair) => format!("Rack {} – MasterChain", self.model.pair_label(pair)),
            View::Chain(pair) => format!("FX {} – MasterChain", self.model.pair_label(pair)),
            View::Browser => "Add effect – MasterChain".into(),
            View::Rules => "Rules – MasterChain".into(),
        }
    }

    /// Whether a view still refers to something that exists.
    fn exists(&self, view: View) -> bool {
        match view {
            View::Main => true,
            View::Rack(pair) | View::Chain(pair) => pair < self.model.chains.len(),
            View::Browser | View::Rules => true,
        }
    }

    fn show(&mut self, ui: &mut egui::Ui, view: View) {
        match view {
            View::Main => self.main_view(ui),
            View::Rack(pair) => {
                egui::ScrollArea::horizontal().show(ui, |ui| self.rack(ui, pair));
            }
            View::Chain(pair) => self.chain_view(ui, pair),
            View::Browser => self.browser_view(ui),
            View::Rules => self.rules_view(ui),
        }
    }

    /// Views that lay out their own panels (the others go into a central panel).
    fn has_panels(view: View) -> bool {
        matches!(view, View::Main | View::Chain(_) | View::Browser)
    }

    // --- Main window: toolbar and a row per output (target, routing, FX chain, fader, meters) --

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
                        let n = self.model.pair_count();
                        ui.weak(format!("{state} · {n} output{}{scene}", if n == 1 { "" } else { "s" }));
                    }
                }
            });
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                for pair in 0..self.model.pair_count() {
                    self.output_row(ui, pair);
                    ui.add_space(4.0);
                }
                if ui.add(egui::Button::new("＋  Add output").min_size(egui::vec2(170.0, 30.0))).on_hover_text("Another pair of outputs, with its own effect chain").clicked() {
                    self.command("add-output");
                }
            });
        });
    }

    fn toolbar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let running = self.snapshot.running;
            if ui.add(egui::Button::new(if running { "⏹" } else { "▶" }).selected(running)).on_hover_text(if running { "Stop" } else { "Start" }).clicked() {
                self.command(if running { "stop" } else { "start" });
            }
            let mut make_default = self.snapshot.make_default;
            if ui
                .toggle_value(&mut make_default, "Default output")
                .on_hover_text("Make MasterChain the system's default output, so every application plays through it")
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
            form_menu(ui, "Save…", |ui| {
                ui.add(egui::TextEdit::singleline(&mut self.scene_name).hint_text("Scene name").desired_width(160.0));
                let name = self.scene_name.trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save scene")).clicked() {
                    self.command(&format!("save-scene {name}"));
                    ui.close();
                }
            });
            ui.separator();
            self.outputs_menu(ui);
            if ui.button("Rules").on_hover_text("Which applications play on which output").clicked() {
                self.open(View::Rules);
            }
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

    /// Outputs: add one, and how they are set up by default.
    fn outputs_menu(&mut self, ui: &mut egui::Ui) {
        let defaults = self.snapshot.output_defaults.clone();
        let devices = self.snapshot.devices.clone();
        let mut command = None;
        form_menu(ui, "Outputs", |ui| {
            if ui.button("＋ Add output").clicked() {
                command = Some("add-output".to_string());
            }
            ui.separator();
            ui.weak("Default outputs");
            if ui.radio(!defaults.only_main, "Every output of the interface").on_hover_text("A pair for each channel pair of the main output's sound card – its sinks in order").clicked() {
                command = Some("output-defaults all".into());
            }
            if ui.radio(defaults.only_main, "Only the main output").clicked() {
                command = Some("output-defaults main-only".into());
            }
            ui.add_space(4.0);
            ui.weak("Main output (1/2)");
            if ui.radio(defaults.main.is_none(), "System output").on_hover_text("The default output of the system (where sound plays without MasterChain)").clicked() {
                command = Some("output-defaults main system".into());
            }
            let fixed = defaults.main.as_ref().map(|t| format!("{} · {}/{}", t.device, t.channel + 1, t.channel + 2));
            ui.menu_button(fixed.clone().map_or("A device…".to_string(), |f| format!("◉ {f}")), |ui| {
                for device in &devices {
                    ui.menu_button(&device.name, |ui| {
                        for c in (0..device.channels).step_by(2) {
                            let chosen = defaults.main.as_ref().is_some_and(|t| t.device == device.name && t.channel == c);
                            if ui.selectable_label(chosen, format!("{}/{}", c + 1, c + 2)).clicked() {
                                command = Some(format!("output-defaults main {c} {}", device.name));
                            }
                        }
                    });
                }
            });
            ui.separator();
            if ui
                .button("Set up outputs from defaults")
                .on_hover_text("Replaces the outputs with the defaults above (outputs beyond them are removed with their chains)")
                .clicked()
            {
                command = Some("default-outputs".into());
            }
            if command.is_some() {
                ui.close();
            }
        });
        if let Some(command) = command {
            self.command(&command);
        }
    }

    fn view_menu(&mut self, ui: &mut egui::Ui) {
        let appearance = self.snapshot.appearance;
        form_menu(ui, "View", |ui| {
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

    /// An output: where it plays, routing, its chain, fader and meters.
    fn output_row(&mut self, ui: &mut egui::Ui, pair: usize) {
        theme::card(ui).show(ui, |ui| {
            ui.set_width(ui.available_width());
            // Left: what and where; right: volume. Short of room, the left side gives way.
            let mut removed = false;
            // Both sides change the app; Sides runs them one after the other.
            let this = std::cell::RefCell::new(&mut *self);
            egui::Sides::new().shrink_left().show(
                ui,
                |ui| {
                    let mut this = this.borrow_mut();
                    if pair > 0 {
                        if ui.small_button("✕").on_hover_text("Remove this output (with its chain)").clicked() {
                            removed = true;
                        }
                    } else {
                        ui.add_space(22.0);
                    }
                    ui.label(egui::RichText::new(this.model.pair_label(pair)).size(16.0).strong());
                    this.target_menu(ui, pair);
                    ui.separator();
                    this.routing(ui, pair);
                },
                |ui| this.borrow_mut().fader(ui, pair),
            );
            if removed {
                self.command(&format!("remove-output {}", self.model.pair_label(pair)));
                return;
            }
            ui.horizontal_wrapped(|ui| match self.model.leader(pair) {
                None => self.fx_chips(ui, pair),
                Some(leader) => {
                    ui.weak(format!("Plays the chain of {}", self.model.pair_label(leader)));
                }
            });
        });
    }

    /// Where a pair plays: the system output or a device's channel pair (menu).
    fn target_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        let target = self.model.outputs.get(pair).cloned().unwrap_or_default();
        let found = self.snapshot.outputs_found.get(pair).copied().unwrap_or(true);
        let system = &self.snapshot.system_device;
        let mut text = if target.is_system() {
            let channels = if target.channel > 0 { format!(" · {}/{}", target.channel + 1, target.channel + 2) } else { String::new() };
            egui::RichText::new(format!("🔈 System output · {}{channels}", if system.is_empty() { "none" } else { system }))
        } else {
            egui::RichText::new(format!("🔈 {} · {}/{}", target.device, target.channel + 1, target.channel + 2))
        };
        if !found {
            text = text.color(ui.visuals().warn_fg_color);
        }
        let label = self.model.pair_label(pair);
        let mut command = None;
        let response = form_menu(ui, text, |ui| {
            if ui.selectable_label(target.is_system(), format!("System output ({})", if system.is_empty() { "none" } else { system })).clicked() {
                command = Some(format!("output {label} system"));
            }
            ui.separator();
            ui.weak("Device");
            for device in &self.snapshot.devices {
                ui.menu_button(format!("{} ({} ch)", device.name, device.channels), |ui| {
                    for c in (0..device.channels).step_by(2) {
                        let ports = match (device.ports.get(c), device.ports.get(c + 1)) {
                            (Some(l), Some(r)) => format!("{l} · {r}"),
                            (Some(l), None) => l.clone(),
                            _ => String::new(),
                        };
                        let chosen = !target.is_system() && target.device == device.name && target.channel == c;
                        let text = if c + 1 < device.channels { format!("{}/{}   {ports}", c + 1, c + 2) } else { format!("{}   {ports}", c + 1) };
                        if ui.selectable_label(chosen, text).clicked() {
                            command = Some(format!("output {label} {c} {}", device.name));
                        }
                    }
                });
            }
            if self.snapshot.devices.is_empty() {
                ui.weak("No devices found");
            }
            ui.separator();
            if ui.button("Look for devices again").clicked() {
                command = Some("rescan".into());
            }
            if pair > 0 && ui.button("Remove output").clicked() {
                command = Some(format!("remove-output {label}"));
            }
            if command.is_some() {
                ui.close();
            }
        });
        if !found {
            response.on_hover_text("This device isn't connected – the pair plays nowhere until it is.");
        }
        if let Some(command) = command {
            self.command(&command);
        }
    }

    /// The chain as small chips: click opens the effect, right-click more; then add, chain
    /// presets, rack.
    fn fx_chips(&mut self, ui: &mut egui::Ui, pair: usize) {
        let mut on = !self.model.chain_bypassed[pair];
        if ui.toggle_value(&mut on, "FX").on_hover_text("Effect chain on/off").changed() {
            self.model.chain_bypassed[pair] = !on;
            self.edited = true;
        }
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        let count = self.model.chains[pair].len();
        for (index, slot) in self.model.chains[pair].iter().enumerate() {
            let available = slot_available(slot);
            let mut text = egui::RichText::new(slot_title(slot)).small();
            if slot.bypassed || chain_off || !available {
                text = text.weak();
            }
            if slot.bypassed {
                text = text.strikethrough();
            }
            let chip = ui
                .add(egui::Button::new(text))
                .on_hover_text(if available { "Click: open · middle-click: bypass · right-click: more" } else { "Not available on Linux – audio passes through" });
            if chip.clicked() {
                action = Some(FxAction::Open(slot.id));
            }
            if chip.middle_clicked() {
                action = Some(FxAction::Bypass(index));
            }
            chip.context_menu(|ui| {
                if ui.button(if slot.bypassed { "Turn on" } else { "Bypass" }).clicked() {
                    action = Some(FxAction::Bypass(index));
                }
                if index > 0 && ui.button("Move left").clicked() {
                    action = Some(FxAction::Swap(index - 1));
                }
                if index + 1 < count && ui.button("Move right").clicked() {
                    action = Some(FxAction::Swap(index));
                }
                ui.separator();
                if ui.button("Replace…").clicked() {
                    action = Some(FxAction::Replace(index));
                }
                if ui.button("Remove").clicked() {
                    action = Some(FxAction::Remove(index));
                }
            });
        }
        self.add_menu(ui, pair);
        self.chain_menu(ui, pair);
        if ui.small_button("▤").on_hover_text("Rack: all effects in one window").clicked() {
            self.open(View::Rack(pair));
        }
        self.apply_fx_action(pair, action);
    }

    /// The effects of a chain as rows (click: open/select, middle-click: bypass, right-click:
    /// menu), then "+".
    fn slot_list(&mut self, ui: &mut egui::Ui, pair: usize, width: f32, selected: Option<Uuid>) -> Option<FxAction> {
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        for (index, slot) in self.model.chains[pair].iter().enumerate() {
            let available = slot_available(slot);
            let mut text = egui::RichText::new(slot_title(slot));
            if slot.bypassed || chain_off || !available {
                text = text.weak();
            }
            if slot.bypassed {
                text = text.strikethrough();
            }
            let button = egui::Button::selectable(selected == Some(slot.id), text).truncate().min_size(egui::vec2(width, 22.0));
            let row = ui
                .with_layout(egui::Layout::top_down_justified(egui::Align::Min), |ui| ui.add(button))
                .inner
                .on_hover_text(if available { "Click: show · middle-click: bypass · right-click: more" } else { "Not available on Linux – audio passes through" });
            if row.clicked() {
                action = Some(FxAction::Open(slot.id));
            }
            if row.middle_clicked() {
                action = Some(FxAction::Bypass(index));
            }
            row.context_menu(|ui| {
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
                if ui.button("Replace…").clicked() {
                    action = Some(FxAction::Replace(index));
                }
                if ui.button("Remove").clicked() {
                    action = Some(FxAction::Remove(index));
                }
            });
        }
        self.add_menu(ui, pair);
        action
    }

    fn apply_fx_action(&mut self, pair: usize, action: Option<FxAction>) {
        match action {
            Some(FxAction::Open(id)) => self.open_effect(pair, id),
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
            Some(FxAction::Replace(i)) => {
                if let Some(slot) = self.model.chains[pair].get(i) {
                    self.browser.target = pair;
                    self.browser.replace = Some((pair, slot.id));
                    self.open(View::Browser);
                }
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
        form_menu(ui, "+", |ui| {
            if ui.button("Browse effects…").clicked() {
                self.open_browser(pair);
                ui.close();
            }
            ui.separator();
            if ui.button("10-band EQ").clicked() {
                if let Some(id) = self.model.add_eq(pair) {
                    self.edited = true;
                    self.open_effect(pair, id);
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
                if let Some(id) = self.model.chains[pair].last().filter(|_| self.error.is_none()).map(|s| s.id) {
                    self.open_effect(pair, id);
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
        form_menu(ui, "…", |ui| {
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
        for channel in [2 * pair, 2 * pair + 1] {
            if channel >= self.model.channels() {
                continue;
            }
            let current = self.model.routes[channel];
            egui::ComboBox::from_id_salt(("route", channel))
                .width(54.0)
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
                .on_hover_text(if channel % 2 == 0 { "Left channel of this output" } else { "Right channel of this output" });
        }
        let leader = self.model.leader(pair);
        let candidates: Vec<usize> = (0..self.model.pair_count()).filter(|&p| p != pair && self.model.leader(p).is_none()).collect();
        egui::ComboBox::from_id_salt(("follows", pair))
            .width(110.0)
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

    /// Horizontal fader with its level in dB and mute (in a right-to-left layout).
    fn fader(&mut self, ui: &mut egui::Ui, pair: usize) {
        let volume = &mut self.model.volumes[pair];
        let gain = gain_for_level(volume.level);
        let db = if gain <= 0.0 { "-inf".to_string() } else { format!("{:+.1} dB", 20.0 * gain.log10()) };
        ui.add_sized([DB_WIDTH, 20.0], egui::Label::new(egui::RichText::new(db).monospace()));
        // The fader with the pair's two meters right under it.
        let levels = [self.meters.get(2 * pair).copied().unwrap_or(0.0), self.meters.get(2 * pair + 1).copied().unwrap_or(0.0)];
        let muted = volume.muted;
        let fader = ui
            .allocate_ui_with_layout(egui::vec2(FADER_WIDTH + 14.0, 36.0), egui::Layout::top_down(egui::Align::Min), |ui| {
                ui.spacing_mut().slider_width = FADER_WIDTH;
                ui.spacing_mut().item_spacing.y = 3.0;
                let fader = ui.add(egui::Slider::new(&mut volume.level, 0.0..=1.0).show_value(false)).on_hover_text("Volume (double-click: 0 dB)");
                for level in levels {
                    meter(ui, level, muted);
                }
                fader
            })
            .inner;
        if fader.double_clicked() {
            volume.level = 1.0;
        }
        self.edited |= fader.changed() || fader.double_clicked();
        let mute = egui::Button::new(egui::RichText::new("M").strong()).selected(volume.muted).min_size(egui::vec2(30.0, 22.0));
        if ui.add(mute).on_hover_text("Mute").clicked() {
            volume.muted = !volume.muted;
            self.edited = true;
        }
    }

    fn plugin(&self, slot: Uuid) -> Option<&PluginInfo> {
        self.snapshot.plugins.iter().find(|p| p.slot == slot)
    }

    // --- Rules: which applications play on which output ------------------------------------

    fn output_name(&self, pair: usize) -> String {
        let label = self.model.pair_label(pair);
        match self.model.outputs.get(pair) {
            Some(t) if t.is_system() => format!("{label} · System output"),
            Some(t) => format!("{label} · {} {}/{}", t.device, t.channel + 1, t.channel + 2),
            None => format!("{label} (gone)"),
        }
    }

    fn send_rules(&mut self, rules: Vec<crate::rules::Rule>) {
        match json::to_string(&rules) {
            Ok(text) => self.command(&format!("set-rules {}", text.replace('\n', " "))),
            Err(e) => self.error = Some(e.to_string()),
        }
    }

    fn rules_view(&mut self, ui: &mut egui::Ui) {
        use crate::rules::{rule_for, Rule, PROPERTIES};
        ui.heading("Rules");
        ui.weak("Applications a rule matches play only on its output (through that output's chain); the first enabled rule that matches decides. All others play in the main mix.");
        ui.add_space(6.0);
        let mut rules = self.rules_edit.clone().unwrap_or_else(|| self.snapshot.rules.clone());
        let pairs = self.model.pair_count();
        let mut send = false;
        let mut edited = false;
        let (mut remove, mut swap) = (None, None);
        egui::Grid::new("rules").num_columns(6).striped(true).spacing([10.0, 6.0]).show(ui, |ui| {
            for title in ["On", "Property", "Pattern (regular expression)", "Output", "", ""] {
                ui.weak(title);
            }
            ui.end_row();
            let count = rules.len();
            for (i, rule) in rules.iter_mut().enumerate() {
                send |= ui.checkbox(&mut rule.enabled, "").changed();
                let shown = if rule.property.is_empty() { "any property".to_string() } else { rule.property.clone() };
                egui::ComboBox::from_id_salt(("rule-property", i)).width(190.0).selected_text(shown).show_ui(ui, |ui| {
                    for p in PROPERTIES {
                        if ui.selectable_label(rule.property == *p, *p).clicked() {
                            rule.property = p.to_string();
                            send = true;
                        }
                    }
                    if ui.selectable_label(rule.property.is_empty(), "any property").clicked() {
                        rule.property.clear();
                        send = true;
                    }
                });
                let valid = rule.regex().is_ok() || rule.pattern.is_empty();
                let mut field = egui::TextEdit::singleline(&mut rule.pattern).desired_width(240.0).hint_text("e.g. spotify|vlc");
                if !valid {
                    field = field.text_color(ui.visuals().error_fg_color);
                }
                let response = ui.add(field);
                let response = if valid { response } else { response.on_hover_text(rule.regex().err().unwrap_or_default()) };
                edited |= response.changed();
                send |= response.lost_focus();
                egui::ComboBox::from_id_salt(("rule-output", i)).width(200.0).selected_text(self.output_name(rule.output)).show_ui(ui, |ui| {
                    for pair in 0..pairs {
                        if ui.selectable_label(rule.output == pair, self.output_name(pair)).clicked() {
                            rule.output = pair;
                            send = true;
                        }
                    }
                });
                ui.horizontal(|ui| {
                    if ui.add_enabled(i > 0, egui::Button::new("▲").small()).on_hover_text("Earlier (decides first)").clicked() {
                        swap = Some(i - 1);
                    }
                    if ui.add_enabled(i + 1 < count, egui::Button::new("▼").small()).clicked() {
                        swap = Some(i);
                    }
                });
                if ui.small_button("✕").on_hover_text("Remove this rule").clicked() {
                    remove = Some(i);
                }
                ui.end_row();
            }
        });
        if let Some(i) = swap {
            rules.swap(i, i + 1);
            send = true;
        }
        if let Some(i) = remove {
            rules.remove(i);
            send = true;
        }
        if ui.button("＋ Add rule").clicked() {
            rules.push(Rule { output: if pairs > 1 { 1 } else { 0 }, ..Default::default() });
            edited = true;
        }
        if send {
            self.rules_edit = None;
            self.send_rules(rules);
        } else if edited || self.rules_edit.is_some() {
            self.rules_edit = Some(rules);
        }

        ui.add_space(12.0);
        ui.separator();
        ui.heading("Playing now");
        if self.streams_loaded.is_none_or(|t| t.elapsed() > Duration::from_millis(1500)) {
            self.streams_loaded = Some(std::time::Instant::now());
            if let Ok(text) = self.client.request("streams") {
                self.streams = json::from_str(&text).unwrap_or_default();
            }
        }
        if self.streams.is_empty() {
            ui.weak("No application is playing.");
        }
        let mut new_rule = None;
        egui::ScrollArea::vertical().id_salt("streams").show(ui, |ui| {
            for stream in &self.streams {
                let p = &stream.properties;
                let name = p.get("application.name").or(p.get("node.name")).cloned().unwrap_or_else(|| format!("Stream {}", stream.id));
                theme::card(ui).show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    ui.horizontal(|ui| {
                        ui.strong(&name);
                        if let Some(binary) = p.get("application.process.binary") {
                            ui.weak(binary);
                        }
                        if let Some(media) = p.get("media.name") {
                            ui.weak(format!("“{media}”"));
                        }
                        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                            ui.menu_button("Make rule ▸", |ui| {
                                for pair in 0..pairs {
                                    if ui.button(self.output_name(pair)).clicked() {
                                        new_rule = Some(rule_for(p, pair));
                                        ui.close();
                                    }
                                }
                            });
                            match stream.output {
                                Some(pair) => ui.label(format!("→ {}", self.output_name(pair))),
                                None => ui.weak("→ main mix"),
                            };
                        });
                    });
                    egui::CollapsingHeader::new("Properties").id_salt(("stream", stream.id)).show(ui, |ui| {
                        egui::Grid::new(("stream-props", stream.id)).num_columns(2).show(ui, |ui| {
                            for (k, v) in p {
                                ui.weak(k);
                                ui.label(v);
                                ui.end_row();
                            }
                        });
                    });
                });
            }
        });
        if let Some(rule) = new_rule {
            let mut rules = self.snapshot.rules.clone();
            rules.push(rule);
            self.rules_edit = None;
            self.send_rules(rules);
            self.streams_loaded = None;
        }
    }

    // --- Browser: all effects and FX chains, like REAPER's "Add FX" window -------------------

    fn open_browser(&mut self, pair: usize) {
        self.browser.target = pair;
        self.browser.replace = None;
        self.open(View::Browser);
    }

    fn load_browser(&mut self, rescan: bool) {
        if rescan {
            let _ = self.client.request("rescan");
        }
        match self.client.request("list plugins").and_then(|t| json::from_str::<Vec<BrowserEntry>>(&t).map_err(|e| e.to_string())) {
            Ok(entries) => self.browser.entries = entries,
            Err(e) => self.error = Some(e),
        }
        self.browser.loaded = true;
        self.revision = 0; // chain list too
    }

    /// The items of the chosen category matching the search.
    fn browser_items(&self) -> Vec<BrowserEntry> {
        let b = &self.browser;
        let builtin = || BrowserEntry { kind: "eq".into(), id: "eq".into(), name: "10-band EQ".into(), category: "Built-in".into(), author: "MasterChain".into() };
        let chains = || self.lists.chains.iter().map(|n| BrowserEntry { kind: "chain".into(), id: n.clone(), name: n.clone(), category: "FX chain".into(), author: String::new() });
        let mut items: Vec<BrowserEntry> = match &b.category {
            Category::All => std::iter::once(builtin()).chain(b.entries.iter().cloned()).collect(),
            Category::BuiltIn => vec![builtin()],
            Category::Kind(kind) => b.entries.iter().filter(|e| e.kind == *kind).cloned().collect(),
            Category::Sub(kind, category) => b.entries.iter().filter(|e| e.kind == *kind && e.category == *category).cloned().collect(),
            Category::Chains => chains().collect(),
        };
        let search = b.search.trim().to_lowercase();
        if !search.is_empty() {
            items.retain(|e| search.split_whitespace().all(|w| format!("{} {} {}", e.name, e.category, e.author).to_lowercase().contains(w)));
        }
        items
    }

    /// Adds the effect (or loads the chain) to the target pair – or puts it in the place of
    /// the effect being replaced, with that one's gain staging and bypass.
    fn browser_use(&mut self, item: &BrowserEntry) {
        let pair = self.browser.target;
        if pair >= self.model.chains.len() {
            return;
        }
        let replace = self.browser.replace.take().filter(|(p, _)| *p == pair && item.kind != "chain");
        let before: Vec<Uuid> = self.model.chains[pair].iter().map(|s| s.id).collect();
        self.browser_add(item, pair, replace.is_none());
        let Some((_, old)) = replace else { return };
        // The new one is the slot that wasn't there before; it goes in the old one's place.
        let chain = &self.model.chains[pair];
        let (Some(new_index), Some(old_index)) =
            (chain.iter().position(|s| !before.contains(&s.id)), chain.iter().position(|s| s.id == old))
        else {
            return;
        };
        let mut slot = self.model.chains[pair].remove(new_index);
        let previous = &self.model.chains[pair][old_index];
        slot.bypassed = previous.bypassed;
        slot.input_gain = previous.input_gain;
        slot.output_gain = previous.output_gain;
        let id = slot.id;
        self.model.chains[pair].insert(old_index, slot);
        self.model.remove_slot(pair, old_index + 1);
        self.edited = true;
        self.open_effect(pair, id);
    }

    /// Adds the effect (or loads the chain) to the end of the pair's chain; `open`: shows it.
    fn browser_add(&mut self, item: &BrowserEntry, pair: usize, open: bool) {
        let label = self.model.pair_label(pair);
        match item.kind.as_str() {
            "eq" => {
                if let Some(id) = self.model.add_eq(pair) {
                    self.edited = true;
                    if open {
                        self.open_effect(pair, id);
                    }
                }
            }
            "chain" => {
                self.command(&format!("chain {label} {}", item.id));
                self.open(View::Chain(pair));
            }
            kind => {
                let what = match kind {
                    "lv2" => format!("lv2:{}", item.id),
                    "clap" => format!("clap:{}", item.id),
                    _ => item.id.clone(),
                };
                self.command(&format!("add {label} {what}"));
                self.fetch();
                if let Some(id) = self.model.chains[pair].last().filter(|_| open && self.error.is_none()).map(|s| s.id) {
                    self.open_effect(pair, id);
                }
            }
        }
    }

    fn browser_view(&mut self, ui: &mut egui::Ui) {
        if !self.browser.loaded {
            self.load_browser(false);
        }
        egui::Panel::top("browser-top").show(ui, |ui| {
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                let search = ui.add(egui::TextEdit::singleline(&mut self.browser.search).hint_text("Search effects…").desired_width(260.0));
                if !self.browser.focused {
                    search.request_focus();
                    self.browser.focused = true;
                }
                ui.label("Add to");
                let pairs: Vec<usize> = self.model.active_pairs().into_iter().filter(|&p| self.model.leader(p).is_none()).collect();
                let target = self.browser.target;
                egui::ComboBox::from_id_salt("browser-target").width(70.0).selected_text(self.model.pair_label(target)).show_ui(ui, |ui| {
                    for p in pairs {
                        if ui.selectable_label(p == target, self.model.pair_label(p)).clicked() {
                            self.browser.target = p;
                        }
                    }
                });
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if ui.button("Rescan").on_hover_text("Look for new JSFX and LV2 effects").clicked() {
                        self.load_browser(true);
                    }
                });
            });
            ui.add_space(4.0);
        });
        let items = self.browser_items();
        let selected = self.browser.selected.clone().and_then(|(kind, id)| items.iter().find(|e| e.kind == kind && e.id == id).cloned());
        egui::Panel::bottom("browser-bottom").show(ui, |ui| {
            ui.add_space(4.0);
            ui.horizontal(|ui| {
                match &selected {
                    Some(item) => {
                        ui.strong(&item.name);
                        ui.weak(match item.kind.as_str() {
                            "lv2" | "clap" => item.id.clone(),
                            "jsfx" => item.id.clone(),
                            _ => item.category.clone(),
                        });
                    }
                    None if self.browser.replace.is_some() => {
                        ui.weak(format!("{} effects · double-click replaces the effect on {}", items.len(), self.model.pair_label(self.browser.target)));
                    }
                    None => {
                        ui.weak(format!("{} effects · double-click adds to {}", items.len(), self.model.pair_label(self.browser.target)));
                    }
                }
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let Some(item) = selected.clone() else { return };
                    if item.kind == "chain" {
                        if ui.button("Delete").clicked() {
                            self.command(&format!("delete-chain {}", item.id));
                            self.browser.selected = None;
                        }
                        if ui.add(egui::Button::new("Load").selected(true)).clicked() {
                            self.browser_use(&item);
                        }
                    } else if ui.add(egui::Button::new(if self.browser.replace.is_some() { "Replace" } else { "Add" }).selected(true)).clicked() {
                        self.browser_use(&item);
                    }
                });
            });
            ui.add_space(2.0);
        });
        egui::Panel::left("browser-categories").resizable(true).default_size(190.0).size_range(140.0..=320.0).show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::vertical().show(ui, |ui| self.categories(ui));
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            let widths = [ui.available_width() * 0.42, 52.0, ui.available_width() * 0.25];
            ui.horizontal(|ui| {
                for (title, width) in ["Name", "Type", "Category"].iter().zip(widths) {
                    cell(ui, width, 18.0, egui::Label::new(egui::RichText::new(*title).weak()));
                }
                ui.label(egui::RichText::new("Author").weak());
            });
            ui.separator();
            let row_height = 22.0;
            let mut chosen = None;
            egui::ScrollArea::vertical().auto_shrink(false).show_rows(ui, row_height, items.len(), |ui, range| {
                for item in &items[range] {
                    let is_selected = selected.as_ref().is_some_and(|s| s.kind == item.kind && s.id == item.id);
                    ui.horizontal(|ui| {
                        let name = ui
                            .allocate_ui_with_layout(egui::vec2(widths[0], row_height - 2.0), egui::Layout::top_down_justified(egui::Align::Min), |ui| {
                                ui.add(egui::Button::selectable(is_selected, &item.name).truncate())
                            })
                            .inner;
                        let kind = match item.kind.as_str() {
                            "jsfx" => "JS",
                            "lv2" => "LV2",
                            "clap" => "CLAP",
                            "chain" => "Chain",
                            _ => "Built-in",
                        };
                        cell(ui, widths[1], row_height - 2.0, egui::Label::new(egui::RichText::new(kind).weak()));
                        cell(ui, widths[2], row_height - 2.0, egui::Label::new(&item.category).truncate());
                        ui.add(egui::Label::new(egui::RichText::new(&item.author).weak()).truncate());
                        if name.clicked() {
                            self.browser.selected = Some((item.kind.clone(), item.id.clone()));
                        }
                        if name.double_clicked() {
                            chosen = Some(item.clone());
                        }
                    });
                }
            });
            if let Some(item) = chosen {
                self.browser_use(&item);
            }
        });
    }

    fn categories(&mut self, ui: &mut egui::Ui) {
        let mut pick = |ui: &mut egui::Ui, category: Category, text: String, indent: bool| {
            ui.horizontal(|ui| {
                if indent {
                    ui.add_space(14.0);
                }
                if ui.add(egui::Button::selectable(self.browser.category == category, text).truncate()).clicked() {
                    self.browser.category = category;
                    self.browser.selected = None;
                }
            });
        };
        let count = |kind: &str| self.browser.entries.iter().filter(|e| e.kind == kind).count();
        let (jsfx, lv2, clap) = (count("jsfx"), count("lv2"), count("clap"));
        let groups = |kind: &str| {
            let mut names: Vec<String> = self.browser.entries.iter().filter(|e| e.kind == kind && !e.category.is_empty()).map(|e| e.category.clone()).collect();
            names.sort_by_key(|n| n.to_lowercase());
            names.dedup();
            names
        };
        let (jsfx_groups, lv2_groups, clap_groups) = (groups("jsfx"), groups("lv2"), groups("clap"));
        let chains = self.lists.chains.len();
        pick(ui, Category::All, "All effects".into(), false);
        pick(ui, Category::BuiltIn, "Built-in".into(), false);
        pick(ui, Category::Kind("jsfx".into()), format!("JSFX ({jsfx})"), false);
        for g in jsfx_groups {
            pick(ui, Category::Sub("jsfx".into(), g.clone()), g, true);
        }
        pick(ui, Category::Kind("clap".into()), format!("CLAP ({clap})"), false);
        for g in clap_groups {
            pick(ui, Category::Sub("clap".into(), g.clone()), g, true);
        }
        pick(ui, Category::Kind("lv2".into()), format!("LV2 ({lv2})"), false);
        for g in lv2_groups {
            pick(ui, Category::Sub("lv2".into(), g.clone()), g, true);
        }
        ui.separator();
        pick(ui, Category::Chains, format!("FX chains ({chains})"), false);
    }

    /// The pair's chain preset: choose, save, save as, rename, delete.
    fn preset_bar(&mut self, ui: &mut egui::Ui, pair: usize) {
        let (name, modified) = self.snapshot.chain_presets.get(pair).cloned().unwrap_or_default();
        let label = self.model.pair_label(pair);
        let shown = match (name.is_empty(), modified) {
            (true, _) => "No preset".to_string(),
            (false, true) => format!("{name} ✱"),
            (false, false) => name.clone(),
        };
        let mut load = None;
        egui::ComboBox::from_id_salt(("preset", pair)).width(ui.available_width() - 8.0).selected_text(shown).show_ui(ui, |ui| {
            if self.lists.chains.is_empty() {
                ui.weak("No saved chains");
            }
            for chain in &self.lists.chains {
                if ui.selectable_label(*chain == name, chain).clicked() {
                    load = Some(chain.clone());
                }
            }
        });
        if let Some(chain) = load {
            self.command(&format!("chain {label} {chain}"));
        }
        ui.horizontal(|ui| {
            let save = ui.add_enabled(!name.is_empty() && modified, egui::Button::new("Save")).on_hover_text("Save the changes to this preset");
            if save.clicked() {
                self.command(&format!("save-chain {label} {name}"));
            }
            form_menu(ui, "Save as…", |ui| {
                if self.preset_edit.is_empty() {
                    self.preset_edit = name.clone();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_edit).hint_text("Preset name").desired_width(160.0));
                let new = self.preset_edit.trim().to_string();
                let exists = self.lists.chains.contains(&new);
                if ui.add_enabled(!new.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    self.command(&format!("save-chain {label} {new}"));
                    self.preset_edit.clear();
                    ui.close();
                }
            });
            ui.add_enabled_ui(!name.is_empty(), |ui| {
                form_menu(ui, "⋯", |ui| {
                    ui.label("Rename to");
                    if self.rename_edit.is_empty() {
                        self.rename_edit = name.clone();
                    }
                    ui.add(egui::TextEdit::singleline(&mut self.rename_edit).desired_width(160.0));
                    let new = self.rename_edit.trim().to_string();
                    if ui.add_enabled(!new.is_empty() && new != name, egui::Button::new("Rename")).clicked() {
                        self.command(&format!("rename-chain {name}\t{new}"));
                        self.rename_edit.clear();
                        ui.close();
                    }
                    ui.separator();
                    if ui.button(format!("Delete “{name}”")).clicked() {
                        self.command(&format!("delete-chain {name}"));
                        ui.close();
                    }
                });
            });
        });
    }

    // --- Effect presets (EQ and JSFX): REAPER preset libraries, as on the Mac ---------------

    /// Your preset library of a slot's effect, and its name inside the file.
    fn user_bank_file(&self, slot: &EffectSlot) -> Option<(std::path::PathBuf, String)> {
        match &slot.kind {
            EffectKind::Eq { .. } => Some((self.folders.presets.join("10-band EQ.rpl"), "MasterChain 10-band EQ".into())),
            EffectKind::Jsfx { path, .. } => {
                let stem = std::path::Path::new(path).file_stem()?.to_string_lossy().into_owned();
                let name = self.plugin(slot.id).map_or(stem.clone(), |p| p.name.clone());
                Some((self.folders.presets.join(format!("{stem}.rpl")), format!("JS: {name}")))
            }
            _ => None,
        }
    }

    fn banks(&mut self, slot: &EffectSlot) -> Option<&(Option<rpl::Bank>, rpl::Bank)> {
        if !self.preset_banks.contains_key(&slot.id) {
            let (file, name) = self.user_bank_file(slot)?;
            let factory = self.plugin(slot.id).and_then(|p| p.factory_presets.clone()).and_then(|p| rpl::Bank::load(std::path::Path::new(&p)));
            let user = rpl::Bank::load(&file).unwrap_or_else(|| rpl::Bank::new(&name));
            self.preset_banks.insert(slot.id, (factory, user));
        }
        self.preset_banks.get(&slot.id)
    }

    /// The effect's current values as preset sliders.
    fn current_sliders(&self, slot: &EffectSlot) -> std::collections::BTreeMap<u32, f64> {
        match &slot.kind {
            EffectKind::Eq { profile_id } => self.model.profiles.get(profile_id).map(|p| p.preset_sliders().into_iter().collect()).unwrap_or_default(),
            EffectKind::Jsfx { sliders, .. } => sliders.clone(),
            _ => Default::default(),
        }
    }

    fn apply_preset(&mut self, pair: usize, index: usize, preset: &rpl::Preset) {
        let slot = &mut self.model.chains[pair][index];
        match &mut slot.kind {
            EffectKind::Eq { profile_id } => {
                if let Some(profile) = self.model.profiles.get_mut(profile_id) {
                    profile.apply_preset_sliders(&preset.sliders);
                }
            }
            EffectKind::Jsfx { sliders, .. } => sliders.extend(preset.sliders.iter().map(|(k, v)| (*k, *v))),
            _ => return,
        }
        self.applied_preset.insert(slot.id, preset.name.clone());
        self.edited = true;
    }

    /// Preset menu of an EQ or JSFX: the presets that come with it, yours, save, delete.
    fn effect_presets(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = self.model.chains[pair][index].clone();
        if let EffectKind::Lv2 { uri, name, .. } = &slot.kind {
            self.lv2_preset_menu(ui, pair, index, uri, name);
            return;
        }
        if self.user_bank_file(&slot).is_none() {
            return;
        }
        let current = self.applied_preset.get(&slot.id).cloned();
        let mut apply = None;
        let mut save = None;
        let mut delete = None;
        form_menu(ui, current.clone().map_or("Presets".to_string(), |n| format!("Preset: {n}")), |ui| {
            let Some((factory, user)) = self.banks(&slot).cloned() else { return };
            egui::ScrollArea::vertical().max_height(320.0).show(ui, |ui| {
                if let Some(factory) = factory.filter(|b| !b.presets.is_empty()) {
                    ui.weak("Factory");
                    for preset in &factory.presets {
                        if ui.selectable_label(current.as_deref() == Some(preset.name.as_str()), &preset.name).clicked() {
                            apply = Some(preset.clone());
                        }
                    }
                    ui.separator();
                }
                ui.weak("Yours");
                if user.presets.is_empty() {
                    ui.weak("  none yet");
                }
                for preset in &user.presets {
                    if ui.selectable_label(current.as_deref() == Some(preset.name.as_str()), &preset.name).clicked() {
                        apply = Some(preset.clone());
                    }
                }
            });
            ui.separator();
            ui.horizontal(|ui| {
                if self.preset_save_name.is_empty() {
                    self.preset_save_name = current.clone().unwrap_or_default();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_save_name).hint_text("Preset name").desired_width(150.0));
                let name = self.preset_save_name.trim().to_string();
                let exists = user.presets.iter().any(|p| p.name == name);
                if ui.add_enabled(!name.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    save = Some(name);
                }
            });
            if let Some(name) = current.clone().filter(|n| user.presets.iter().any(|p| p.name == *n)) {
                if ui.button(format!("Delete “{name}”")).clicked() {
                    delete = Some(name);
                }
            }
            if apply.is_some() || save.is_some() || delete.is_some() {
                ui.close();
            }
        });
        if let Some(preset) = apply {
            self.apply_preset(pair, index, &preset);
        }
        if save.is_some() || delete.is_some() {
            let Some((file, _)) = self.user_bank_file(&slot) else { return };
            let Some((_, mut user)) = self.banks(&slot).cloned() else { return };
            if let Some(name) = save {
                user.set(rpl::Preset { name: name.clone(), sliders: self.current_sliders(&slot) });
                self.applied_preset.insert(slot.id, name);
            }
            if let Some(name) = delete {
                user.remove(&name);
                self.applied_preset.remove(&slot.id);
            }
            if let Err(e) = user.save(&file) {
                self.error = Some(format!("The preset couldn't be saved: {e}"));
            }
            self.preset_banks.clear(); // other slots of the same effect share the file
            self.preset_save_name.clear();
        }
    }

    /// LV2 presets: the plugin's own and yours (preset bundles in ~/.lv2).
    fn lv2_preset_menu(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, uri: &str, plugin_name: &str) {
        let id = self.model.chains[pair][index].id;
        let current = self.applied_preset.get(&id).cloned();
        let mut apply = None;
        let mut save = None;
        let mut delete = None;
        form_menu(ui, current.clone().map_or("Presets".to_string(), |n| format!("Preset: {n}")), |ui| {
            if !self.lv2_presets.contains_key(uri) {
                let list = self.lv2_world().presets(uri);
                self.lv2_presets.insert(uri.to_string(), list);
            }
            let presets = self.lv2_presets[uri].clone();
            egui::ScrollArea::vertical().max_height(320.0).show(ui, |ui| {
                for (title, user) in [("Factory", false), ("Yours", true)] {
                    let group: Vec<&masterchain_lv2::Preset> = presets.iter().filter(|p| p.user == user).collect();
                    if group.is_empty() && !user {
                        continue;
                    }
                    ui.weak(title);
                    if group.is_empty() {
                        ui.weak("  none yet");
                    }
                    for preset in group {
                        if ui.selectable_label(current.as_deref() == Some(preset.label.as_str()), &preset.label).clicked() {
                            apply = Some(preset.clone());
                        }
                    }
                    if !user {
                        ui.separator();
                    }
                }
            });
            ui.separator();
            ui.horizontal(|ui| {
                if self.preset_save_name.is_empty() {
                    self.preset_save_name = current.clone().unwrap_or_default();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_save_name).hint_text("Preset name").desired_width(150.0));
                let name = self.preset_save_name.trim().to_string();
                let exists = presets.iter().any(|p| p.user && p.label == name);
                if ui.add_enabled(!name.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    save = Some(name);
                }
            });
            if let Some(mine) = current.as_ref().and_then(|n| presets.iter().find(|p| p.user && p.label == *n)) {
                if ui.button(format!("Delete “{}”", mine.label)).clicked() {
                    delete = Some(mine.clone());
                }
            }
            if apply.is_some() || save.is_some() || delete.is_some() {
                ui.close();
            }
        });
        if let Some(preset) = apply {
            let values = self.lv2_world().preset_values(&preset.uri);
            if let EffectKind::Lv2 { controls, .. } = &mut self.model.chains[pair][index].kind {
                controls.extend(values);
                self.edited = true;
            }
            self.applied_preset.insert(id, preset.label);
        }
        if let Some(label) = save {
            let values: Vec<(String, f32)> = match &self.model.chains[pair][index].kind {
                EffectKind::Lv2 { controls, .. } => controls.iter().map(|(k, v)| (k.clone(), *v)).collect(),
                _ => Vec::new(),
            };
            let (uri, plugin_name) = (uri.to_string(), plugin_name.to_string());
            match self.lv2_world().save_preset(&uri, &plugin_name, &label, &values) {
                Ok(_) => {
                    self.applied_preset.insert(id, label);
                }
                Err(e) => self.error = Some(format!("The preset couldn't be saved: {e}")),
            }
            self.lv2_presets.remove(&uri);
            self.preset_save_name.clear();
        }
        if let Some(preset) = delete {
            if let Err(e) = self.lv2_world().delete_preset(&preset) {
                self.error = Some(format!("The preset couldn't be deleted: {e}"));
            }
            self.applied_preset.remove(&id);
            self.lv2_presets.remove(uri);
        }
    }

    // --- LV2 plugin windows ----------------------------------------------------------------

    fn lv2_world(&mut self) -> &masterchain_lv2::World {
        self.lv2_world.get_or_insert_with(masterchain_lv2::World::load)
    }

    /// "Plugin window" for an LV2 effect that has its own window.
    fn plugin_window_button(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = &self.model.chains[pair][index];
        if let EffectKind::Clap { .. } = slot.kind {
            // Shown by the service, which runs the plugin.
            let id = slot.id;
            let Some(info) = self.plugin(id).filter(|p| p.has_window).cloned() else { return };
            if ui.add(egui::Button::new("Plugin window").selected(info.window_open)).on_hover_text("The plugin's own window").clicked() {
                let action = if info.window_open { "close" } else { "open" };
                let display = std::env::var("DISPLAY").unwrap_or_default();
                self.command(&format!("clap-gui {id} {action} {display}"));
            }
            return;
        }
        let EffectKind::Lv2 { uri, name, .. } = &slot.kind else { return };
        let (id, uri, name) = (slot.id, uri.clone(), name.clone());
        if !self.lv2_has_ui.contains_key(&uri) {
            let kind = self.lv2_world().ui_info(&uri).map(|u| u.kind);
            self.lv2_has_ui.insert(uri.clone(), kind);
        }
        let Some(kind) = self.lv2_has_ui[&uri] else { return };
        if kind.needs_helper() {
            // GTK windows: in a helper process of their own.
            let running = self.lv2_helpers.get_mut(&id).is_some_and(|c| matches!(c.try_wait(), Ok(None)));
            if !running {
                self.lv2_helpers.remove(&id);
            }
            if ui.add(egui::Button::new("Plugin window").selected(running)).on_hover_text("The plugin's own window").clicked() {
                if let Some(mut child) = self.lv2_helpers.remove(&id) {
                    let _ = child.kill();
                    let _ = child.wait();
                } else {
                    let exe = std::env::current_exe().map_err(|e| e.to_string());
                    match exe.and_then(|exe| std::process::Command::new(exe).args(["lv2-ui", &id.to_string()]).spawn().map_err(|e| e.to_string())) {
                        Ok(child) => {
                            self.lv2_helpers.insert(id, child);
                        }
                        Err(e) => self.error = Some(format!("The plugin window couldn't be opened: {e}")),
                    }
                }
            }
            return;
        }
        let open = self.lv2_uis.contains_key(&id);
        if ui.add(egui::Button::new("Plugin window").selected(open)).on_hover_text("The plugin's own window").clicked() {
            if open {
                self.lv2_uis.remove(&id);
            } else {
                let title = format!("{name} – {}", self.model.pair_label(pair));
                match self.lv2_world().open_ui(&uri, &title) {
                    Ok(window) => {
                        self.lv2_uis.insert(id, window);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
        }
    }

    /// "Own process": the plugin runs in a process of its own, so a crash only stops it.
    fn process_toggle(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = &mut self.model.chains[pair][index];
        if !matches!(slot.kind, EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. }) {
            return;
        }
        let mut own = slot.separate_process;
        let toggle = ui
            .toggle_value(&mut own, "Own process")
            .on_hover_text("Run the plugin in a process of its own: if it crashes, only this effect stops (its audio passes through) and it can be restarted.");
        if toggle.changed() {
            slot.separate_process = own;
            self.edited = true;
        }
    }

    /// Keeps the open plugin windows going and their values in step with the setup.
    fn drive_plugin_uis(&mut self) {
        let ids: Vec<Uuid> = self.lv2_uis.keys().copied().collect();
        for id in ids {
            let position = self.model.chains.iter().enumerate().find_map(|(p, c)| c.iter().position(|s| s.id == id).map(|i| (p, i)));
            let Some((pair, index)) = position else {
                self.lv2_uis.remove(&id); // the effect was removed
                continue;
            };
            let Some(window) = self.lv2_uis.get_mut(&id) else { continue };
            if !window.idle() {
                self.lv2_uis.remove(&id);
                continue;
            }
            let EffectKind::Lv2 { controls, .. } = &mut self.model.chains[pair][index].kind else { continue };
            for (port, value) in window.take_changes() {
                if let Some(symbol) = window.symbol(port) {
                    controls.insert(symbol.to_string(), value);
                    window.noted(port, value);
                    self.edited = true;
                }
            }
            for (symbol, value) in controls.iter() {
                if let Some(port) = window.port(symbol) {
                    window.set(port, *value);
                }
            }
            // Meters and other output values from the running plugin.
            if let Ok(answer) = self.client.request(&format!("lv2-outputs {id}")) {
                for (port, value) in answer.split_whitespace().filter_map(|pv| pv.split_once('=')) {
                    if let (Ok(port), Ok(value)) = (port.parse(), value.parse()) {
                        window.set(port, value);
                    }
                }
            }
        }
    }

    // --- FX window, rack and effect views ----------------------------------------------------

    /// Like REAPER's FX chain window: the effects on the left, the selected one on the right.
    fn chain_view(&mut self, ui: &mut egui::Ui, pair: usize) {
        // Keep a valid selection: the chosen effect, else the first one.
        let chain = &self.model.chains[pair];
        let selected = self.selected.get(&pair).copied().filter(|id| chain.iter().any(|s| s.id == *id)).or(chain.first().map(|s| s.id));
        match selected {
            Some(id) => self.selected.insert(pair, id),
            None => self.selected.remove(&pair),
        };
        egui::Panel::left(("fx-list", pair)).resizable(true).default_size(200.0).size_range(140.0..=360.0).show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                let mut on = !self.model.chain_bypassed[pair];
                if ui.toggle_value(&mut on, "FX").on_hover_text("Effect chain on/off").changed() {
                    self.model.chain_bypassed[pair] = !on;
                    self.edited = true;
                }
                ui.strong(self.model.pair_label(pair));
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if ui.small_button("▤").on_hover_text("Rack: all effects side by side").clicked() {
                        self.open(View::Rack(pair));
                    }
                    self.chain_menu(ui, pair);
                });
            });
            self.preset_bar(ui, pair);
            ui.separator();
            let width = ui.available_width();
            let action = egui::ScrollArea::vertical().show(ui, |ui| self.slot_list(ui, pair, width, selected)).inner;
            match action {
                Some(FxAction::Open(id)) => {
                    self.selected.insert(pair, id);
                }
                other => self.apply_fx_action(pair, other),
            }
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            let Some(index) = selected.and_then(|id| self.model.chains[pair].iter().position(|s| s.id == id)) else {
                ui.centered_and_justified(|ui| ui.weak("No effects yet – add one with + on the left."));
                return;
            };
            let slot = self.model.chains[pair][index].clone();
            ui.horizontal(|ui| {
                ui.heading(slot_title(&slot));
                if let Some(plugin) = self.plugin(slot.id).filter(|p| !p.author.is_empty()) {
                    ui.weak(format!("by {}", plugin.author));
                }
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let mut on = !slot.bypassed;
                    let text = if on { "On" } else { "Bypassed" };
                    if ui.toggle_value(&mut on, text).changed() {
                        self.model.chains[pair][index].bypassed = !on;
                        self.edited = true;
                    }
                    self.effect_presets(ui, pair, index);
                    self.plugin_window_button(ui, pair, index);
                    self.process_toggle(ui, pair, index);
                });
            });
            ui.separator();
            egui::ScrollArea::both().auto_shrink(false).show(ui, |ui| self.effect_panel(ui, pair, index, false));
        });
    }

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
                if ui.small_button("⧉").on_hover_text("Show in the FX window").clicked() {
                    self.open_effect(pair, slot.id);
                }
                self.plugin_window_button(ui, pair, index);
            });
        }
        match &slot.kind {
            EffectKind::Eq { profile_id } => {
                if let Some(profile) = self.model.profiles.get_mut(profile_id) {
                    self.edited |= eq_editor(ui, profile);
                }
            }
            EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. } => self.plugin_panel(ui, pair, index, !in_rack),
            _ => {
                ui.weak("Not available on Linux –\nkept in the setup,\naudio passes through.");
            }
        }
    }
}

impl App {
    /// A JSFX or LV2 effect: its graphics (JSFX) or its controls.
    fn plugin_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, fill: bool) {
        let id = self.model.chains[pair][index].id;
        let Some(plugin) = self.plugin(id).cloned() else {
            ui.weak("Loading…");
            return;
        };
        if let Some(error) = &plugin.error {
            ui.colored_label(ui.visuals().warn_fg_color, error);
            ui.weak("Audio passes through.");
            if self.model.chains[pair][index].separate_process && ui.button("Restart").on_hover_text("Start the plugin's process again").clicked() {
                self.command(&format!("restart {id}"));
            }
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
        if fill {
            // In the FX window the sliders use the width there is.
            ui.spacing_mut().slider_width = (ui.available_width() - 260.0).clamp(160.0, 640.0);
        }
        // Current values: JSFX sliders by index, LV2 controls by symbol.
        let kind = &self.model.chains[pair][index].kind;
        let mut values: Vec<f64> = plugin
            .sliders
            .iter()
            .map(|s| match kind {
                EffectKind::Jsfx { sliders, .. } => sliders.get(&s.index).copied().unwrap_or(s.default),
                EffectKind::Lv2 { controls, .. } => controls.get(&s.symbol).map_or(s.default, |v| *v as f64),
                EffectKind::Clap { params, .. } => params.get(&s.index).copied().unwrap_or(s.default),
                _ => s.default,
            })
            .collect();
        let mut changes = Vec::new();
        egui::Grid::new(("controls", id)).num_columns(2).striped(true).show(ui, |ui| {
            for (i, s) in plugin.sliders.iter().enumerate() {
                if control_row(ui, id, s, &mut values[i]) {
                    changes.push(i);
                }
                ui.end_row();
            }
        });
        if !changes.is_empty() {
            match &mut self.model.chains[pair][index].kind {
                EffectKind::Jsfx { sliders, .. } => {
                    for i in changes {
                        sliders.insert(plugin.sliders[i].index, values[i]);
                    }
                }
                EffectKind::Lv2 { controls, .. } => {
                    for i in changes {
                        controls.insert(plugin.sliders[i].symbol.clone(), values[i] as f32);
                    }
                }
                EffectKind::Clap { params, .. } => {
                    for i in changes {
                        params.insert(plugin.sliders[i].index, values[i]);
                    }
                }
                _ => {}
            }
            self.edited = true;
        }
        if plugin.sliders.is_empty() {
            ui.weak("No controls.");
        }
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
            // Held now, or pressed during this frame (a quick click is shorter than a frame).
            let down = |button: egui::PointerButton| i.pointer.button_down(button) || i.pointer.button_pressed(button);
            let buttons = ((down(egui::PointerButton::Primary) as u32) * masterchain_ysfx::BUTTON_LEFT)
                | ((down(egui::PointerButton::Middle) as u32) * masterchain_ysfx::BUTTON_MIDDLE)
                | ((down(egui::PointerButton::Secondary) as u32) * masterchain_ysfx::BUTTON_RIGHT);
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
        // While an effect's menu is open its graphics wait for the choice: no new frames.
        let answer = if self.gfx_menu.is_some() {
            Ok(String::new())
        } else {
            self.client.request(&format!("gfx {id} {input} {}", keys.join(" ")))
        };
        if let Some(menu) = answer.as_deref().ok().and_then(|a| a.strip_prefix("menu ")) {
            let mut parts = menu.splitn(3, ' ');
            let x: f32 = parts.next().and_then(|v| v.parse().ok()).unwrap_or(0.0);
            let y: f32 = parts.next().and_then(|v| v.parse().ok()).unwrap_or(0.0);
            let spec = parts.next().unwrap_or("");
            self.gfx_menu = Some(GfxMenu { slot: id, position: rect.min + egui::vec2(x, y) / ppp, items: parse_menu(spec), shown: false });
        }
        if self.gfx_menu.as_ref().is_some_and(|m| m.slot == id) {
            self.show_gfx_menu(&response);
        }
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

impl App {
    /// The open JSFX menu (an egui menu popup: submenus open on hover); a choice – or none,
    /// when it's closed otherwise – is sent to the effect.
    fn show_gfx_menu(&mut self, response: &egui::Response) {
        let Some(menu) = &mut self.gfx_menu else { return };
        let open = (!menu.shown).then_some(egui::SetOpenCommand::Bool(true));
        menu.shown = true;
        let (slot, position, items) = (menu.slot, menu.position, menu.items.clone());
        let popup_id = response.id.with("gfx-menu");
        let shown = egui::Popup::from_response(response)
            .kind(egui::PopupKind::Menu)
            .id(popup_id)
            .at_position(position)
            .open_memory(open)
            .close_behavior(egui::PopupCloseBehavior::CloseOnClick)
            .show(|ui| {
                ui.set_min_width(180.0);
                menu_items(ui, &items)
            });
        let chosen = shown.and_then(|r| r.inner);
        let closed = !egui::Popup::is_id_open(&response.ctx, popup_id);
        let choice = chosen.or(closed.then_some(0));
        if let Some(choice) = choice {
            egui::Popup::close_id(&response.ctx, popup_id);
            self.gfx_menu = None;
            if let Err(e) = self.client.request(&format!("gfx-menu {slot} {choice}")) {
                self.error = Some(e);
            }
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

/// A horizontal peak meter (−60 … 0 dB) as long as the fader above it: green, yellow above
/// −12 dB, red above −3 dB.
fn meter(ui: &mut egui::Ui, level: f32, muted: bool) {
    let (rect, _) = ui.allocate_exact_size(egui::vec2(FADER_WIDTH, 5.0), egui::Sense::hover());
    let painter = ui.painter();
    painter.rect_filled(rect, 2.5, ui.visuals().extreme_bg_color);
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
        let right = rect.left() + rect.width() * fill;
        painter.rect_filled(egui::Rect::from_min_max(rect.left_top(), egui::pos2(right, rect.bottom())), 2.5, color);
    }
}

fn slot_title(slot: &EffectSlot) -> String {
    match &slot.kind {
        EffectKind::Eq { .. } => "EQ".into(),
        EffectKind::Lv2 { name, .. } | EffectKind::Clap { name, .. } => name.clone(),
        EffectKind::Jsfx { path, .. } => std::path::Path::new(path).file_stem().map_or(path.clone(), |s| s.to_string_lossy().into_owned()),
        EffectKind::AudioUnit { component, .. } => format!("AU {}", component.name),
    }
}

fn slot_available(slot: &EffectSlot) -> bool {
    matches!(slot.kind, EffectKind::Eq { .. } | EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. })
}

/// A menu with fields or sliders: stays open while clicking inside it (closed by
/// `ui.close()` or a click outside).
fn form_menu<R>(ui: &mut egui::Ui, text: impl Into<egui::WidgetText>, content: impl FnOnce(&mut egui::Ui) -> R) -> egui::Response {
    use egui::containers::menu::{MenuButton, MenuConfig};
    let config = MenuConfig::new().close_behavior(egui::PopupCloseBehavior::CloseOnClickOutside);
    let text: egui::WidgetText = text.into();
    MenuButton::new(text).config(config).ui(ui, content).0
}

/// A table cell: the widget left-aligned in a fixed width.
fn cell(ui: &mut egui::Ui, width: f32, height: f32, widget: impl egui::Widget) -> egui::Response {
    ui.allocate_ui_with_layout(egui::vec2(width, height), egui::Layout::left_to_right(egui::Align::Center), |ui| {
        ui.set_width(width);
        ui.add(widget)
    })
    .inner
}

/// One control: name and a slider, switch or choice; whether it changed.
fn control_row(ui: &mut egui::Ui, id: Uuid, s: &SliderInfo, value: &mut f64) -> bool {
    ui.label(&s.name);
    let (lo, hi) = if s.min <= s.max { (s.min, s.max) } else { (s.max, s.min) };
    if s.toggle {
        let mut on = *value > (lo + hi) / 2.0;
        let text = if on { "On" } else { "Off" };
        let changed = ui.toggle_value(&mut on, text).changed();
        if changed {
            *value = if on { hi } else { lo };
        }
        return changed;
    }
    if !s.choices.is_empty() {
        let values: Vec<f64> = if s.choice_values.len() == s.choices.len() { s.choice_values.clone() } else { (0..s.choices.len()).map(|i| s.min + i as f64).collect() };
        let current = values.iter().position(|v| (v - *value).abs() < 1e-4).and_then(|i| s.choices.get(i).cloned()).unwrap_or_else(|| format!("{value}"));
        let mut changed = false;
        egui::ComboBox::from_id_salt(("choice", id, s.index)).selected_text(current).show_ui(ui, |ui| {
            for (choice, v) in s.choices.iter().zip(&values) {
                if ui.selectable_label((v - *value).abs() < 1e-4, choice).clicked() {
                    *value = *v;
                    changed = true;
                }
            }
        });
        return changed;
    }
    let mut slider = egui::Slider::new(value, lo..=hi).logarithmic(s.log);
    if s.step > 0.0 {
        slider = slider.step_by(s.step);
    }
    ui.add(slider).changed()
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
        self.drive_plugin_uis();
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
        if Self::has_panels(root) {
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
                View::Main => [1040.0, 600.0],
                View::Rack(_) => [900.0, 330.0],
                View::Chain(_) => [820.0, 440.0],
                View::Browser => [860.0, 520.0],
                View::Rules => [820.0, 560.0],
            });
            if self.focus == Some(view) {
                ctx.send_viewport_cmd_to(id, egui::ViewportCommand::Focus);
            }
            let open = ctx.show_viewport_immediate(id, builder, |ui, _| {
                if Self::has_panels(view) {
                    self.show(ui, view);
                } else {
                    egui::CentralPanel::default().show(ui, |ui| {
                        theme::backdrop(ui, &self.snapshot.appearance);
                        self.show(ui, view)
                    });
                }
                !ui.ctx().input(|i| i.viewport().close_requested())
            });
            if open {
                kept.push(view);
            }
        }
        kept.extend(std::mem::take(&mut self.windows)); // opened from the further windows
        self.focus = None;
        self.windows = kept;

        self.send_edits();
        ctx.request_repaint_after(Duration::from_millis(40));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_reaper_menus() {
        let items = parse_menu("First|#Greyed|!Checked||>Sub|One|<Two|Last");
        assert_eq!(items[0], MenuItem::Item { id: 1, label: "First".into(), checked: false, enabled: true });
        assert_eq!(items[1], MenuItem::Item { id: 2, label: "Greyed".into(), checked: false, enabled: false });
        assert_eq!(items[2], MenuItem::Item { id: 3, label: "Checked".into(), checked: true, enabled: true });
        assert_eq!(items[3], MenuItem::Separator);
        let MenuItem::Sub { label, items: sub } = &items[4] else { panic!("{:?}", items[4]) };
        assert_eq!(label, "Sub");
        assert_eq!(sub.len(), 2);
        assert!(matches!(&sub[1], MenuItem::Item { id: 5, .. }));
        assert!(matches!(&items[5], MenuItem::Item { id: 6, .. }));
    }
}
