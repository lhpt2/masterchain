//! Windows on the background service: the main window, a rack per pair (all effects side by
//! side) and single effect windows. Each is its own OS window; any of them can be the first
//! one opened (`masterchain`, `masterchain rack 3/4`, `masterchain fx 3/4 2`), the others open
//! from there. Closing windows leaves the service – and the sound – running.

mod main_view;
mod rules;
mod mixer;
mod browser;
mod presets;
mod lv2;
mod chain;
mod gfx;
mod widgets;
mod settings;

use crate::control::Client;
use crate::model::Model;
use crate::service::{BrowserEntry, PluginInfo, SliderInfo, Snapshot};
use crate::look;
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
    /// The input mixer.
    Mixer,
    /// The FX window of a mix's or a source's chain (index into `App::chain_keys`).
    MixChain(usize),
    /// The one effects window (as on the Mac): it shows `App::effects`, an output pair's chain
    /// (`Chain`) or another one (`MixChain`), switched inside the window.
    Effects,
    /// Settings, by category.
    Settings,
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
    /// …or the mix (chain key) they are added to.
    mix: Option<String>,
    /// Replacing this effect (pair, slot) instead of adding one.
    replace: Option<(usize, Uuid)>,
}

pub struct App {
    client: Client,
    /// The main window was closed: asking whether MasterChain quits or plays on (and whether
    /// to remember it).
    close_asked: Option<bool>,
    /// The close was answered: it goes through.
    close_confirmed: bool,
    root: View,
    /// Further windows opened from this one.
    windows: Vec<View>,
    model: Model,
    snapshot: Snapshot,
    revision: u64,
    meters: Vec<f32>,
    scene_name: String,
    /// The backup file to write or read (Backup… menu).
    backup_path: String,
    /// How the main window shows the effects: compact (one line per output) or as a list.
    effects_list: bool,
    /// Effects window: the plugin's interface (0), its controls (1) or both (2), for every
    /// plugin; gain staging (In, Dry/Wet, Out) shown.
    detail_mode: u8,
    gain_staging: bool,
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
    /// The output pairs the safety mute silenced (a bit per pair).
    safety_muted: u64,
    /// The chain (index into `chain_keys`) lent out while its FX window is drawn.
    lent_mix: Option<usize>,
    /// The chain the effects window shows (`View::Chain` or `View::MixChain`).
    effects: View,
    /// Chain keys of mixes and sources that FX windows were opened for.
    chain_keys: Vec<String>,
    /// The mixer window: its tab, folded mixes, outputs shown, the strip last touched (chain key
    /// or "pair:n"), levels of mixes and sources.
    mixer: mixer::MixerUi,
    settings: settings::SettingsUi,
    /// How the engine is doing (asked once a second), and when the last dropout was seen.
    engine_status: crate::service::EngineStatus,
    status_at: std::time::Instant,
    xrun_at: Option<std::time::Instant>,
    preset_edit: String,
    rename_edit: String,
    folders: crate::model::Folders,
    /// Effect presets per slot: the library that comes with it, and yours.
    preset_banks: HashMap<Uuid, (Option<rpl::Bank>, Vec<masterchain_core::reaper_presets::JsPreset>)>,
    /// The effect preset applied last, per slot.
    applied_preset: HashMap<Uuid, String>,
    /// A/B: an effect's other setting (its kind with values, and an EQ's curve), and the effects
    /// that play their B now.
    ab_other: HashMap<Uuid, (EffectKind, Option<EqProfile>)>,
    ab_b: std::collections::HashSet<Uuid>,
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
            close_asked: None,
            close_confirmed: false,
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
            lent_mix: None,
            effects: if matches!(root, View::Chain(_) | View::MixChain(_)) { root } else { View::Chain(0) },
            safety_muted: 0,
            chain_keys: Vec::new(),
            mixer: Default::default(),
            settings: Default::default(),
            engine_status: Default::default(),
            status_at: std::time::Instant::now() - Duration::from_secs(5),
            xrun_at: None,
            preset_edit: String::new(),
            rename_edit: String::new(),
            folders: crate::model::Folders::new(),
            effects_list: true,
            detail_mode: 0,
            gain_staging: false,
            backup_path: dirs::home_dir().unwrap_or_default().join("MasterChain.tar.xz").to_string_lossy().into(),
            preset_banks: HashMap::new(),
            applied_preset: HashMap::new(),
            ab_other: HashMap::new(),
            ab_b: Default::default(),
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

    /// Ctrl+Z: undo; Ctrl+Shift+Z or Ctrl+Y: redo – unless a text field has the keyboard.
    fn undo_keys(&mut self, ui: &egui::Ui) {
        if ui.ctx().egui_wants_keyboard_input() {
            return;
        }
        let (undo, redo) = ui.input_mut(|i| {
            let redo = i.consume_shortcut(&egui::KeyboardShortcut::new(egui::Modifiers::COMMAND | egui::Modifiers::SHIFT, egui::Key::Z))
                || i.consume_shortcut(&egui::KeyboardShortcut::new(egui::Modifiers::COMMAND, egui::Key::Y));
            let undo = i.consume_shortcut(&egui::KeyboardShortcut::new(egui::Modifiers::COMMAND, egui::Key::Z));
            (undo, redo)
        });
        if undo || redo {
            self.history(undo);
        }
    }

    /// One step back or forward (the service keeps the steps for all windows).
    pub(super) fn history(&mut self, back: bool) {
        self.send_edits_now(true);
        match self.client.request(if back { "undo" } else { "redo" }) {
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
        if self.status_at.elapsed() >= Duration::from_secs(1) {
            self.status_at = std::time::Instant::now();
            if let Some(status) = self.client.request("engine-status").ok().and_then(|t| json::from_str::<crate::service::EngineStatus>(&t).ok()) {
                if status.xruns > self.engine_status.xruns {
                    self.xrun_at = Some(std::time::Instant::now());
                }
                self.engine_status = status;
            }
        }
        match self.client.request("poll") {
            Ok(answer) => {
                let mut parts = answer.split_whitespace();
                let revision: u64 = parts.next().and_then(|r| r.parse().ok()).unwrap_or(0);
                let words: Vec<&str> = parts.collect();
                self.safety_muted = words.iter().find_map(|w| w.strip_prefix('s')).and_then(|m| m.parse().ok()).unwrap_or(0);
                let peaks: Vec<f32> = words.iter().filter_map(|p| p.parse().ok()).collect();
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

    /// CPU, dropouts, latency; and a warning while an interface is gone.
    pub(super) fn status_line(&mut self, ui: &mut egui::Ui) {
        let status = &self.engine_status;
        if !self.snapshot.running || status.rate <= 0.0 {
            return;
        }
        let warn = egui::Color32::from_rgb(255, 159, 10);
        let red = egui::Color32::from_rgb(255, 69, 58);
        let recent = self.xrun_at.is_some_and(|t| t.elapsed() < Duration::from_secs(10));
        let cpu_color = if status.cpu > 80.0 { red } else if status.cpu > 60.0 { warn } else { widgets::secondary(ui) };
        ui.label(egui::RichText::new(format!("CPU {:.0} %", status.cpu)).small().color(cpu_color))
            .on_hover_text("How much of each audio period the processing takes (PipeWire/JACK's DSP load)");
        ui.label(egui::RichText::new(format!("{} xrun{}", status.xruns, if status.xruns == 1 { "" } else { "s" })).small().color(if recent { red } else { widgets::secondary(ui) }))
            .on_hover_text("Dropouts since the engine started – red for 10 s after one");
        ui.label(egui::RichText::new(format!("{:.1} ms", status.latency_ms)).small().color(widgets::secondary(ui)))
            .on_hover_text(format!("Latency: a period of {} frames at {:.0} Hz, plus the longest delay compensation", status.block, status.rate));
        if !status.missing.is_empty() {
            let pairs = status.missing.iter().map(|p| self.model.pair_label(*p)).collect::<Vec<_>>().join(", ");
            let text = if self.snapshot.prefs.fallback { format!("{} Interface gone: outputs {pairs} on the fallback", look::icon::WARNING) } else { format!("{} Interface gone: outputs {pairs} silent", look::icon::WARNING) };
            ui.label(egui::RichText::new(text).small().color(warn));
        }
    }

    /// Outputs the safety mute silenced: which, why, and a button to let them play again.
    pub(super) fn safety_banner(&mut self, ui: &mut egui::Ui) {
        let pairs: Vec<usize> = (0..self.model.pair_count().min(64)).filter(|p| self.safety_muted & (1 << p) != 0).collect();
        if pairs.is_empty() {
            return;
        }
        let outputs = pairs.iter().map(|p| self.model.pair_label(*p)).collect::<Vec<_>>().join(", ");
        let red = egui::Color32::from_rgb(255, 69, 58);
        let text = format!(
            "{}  Outputs {outputs} muted for safety: the level went over {:+.0} dBFS (feedback? a plugin?). Find the cause, then let them play again.",
            look::icon::WARNING,
            self.snapshot.safety.limit_db
        );
        let mut release = false;
        egui::Frame::new().fill(red.gamma_multiply(0.15)).corner_radius(6.0).inner_margin(8.0).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.horizontal_wrapped(|ui| {
                ui.colored_label(red, text);
                release = ui.button("Let play again").on_hover_text("Let the outputs play again (they go silent again if the level goes over the limit)").clicked();
            });
        });
        if release {
            self.command("safety release");
        }
    }

    fn open(&mut self, view: View) {
        // A chain: shown in the one effects window (switched there, not a window more).
        if matches!(view, View::Chain(_) | View::MixChain(_)) {
            self.effects = view;
            if matches!(self.root, View::Chain(_) | View::MixChain(_) | View::Effects) {
                self.root = View::Effects;
                return;
            }
            return self.open(View::Effects);
        }
        if self.root != view && !self.windows.contains(&view) {
            self.windows.push(view);
        }
        self.focus = Some(view);
    }

    /// Shows an effect: selected in its pair's FX window, which opens (or comes to the front).
    fn open_effect(&mut self, pair: usize, id: Uuid) {
        self.selected.insert(pair, id);
        if let Some(m) = self.lent_mix.filter(|_| pair + 1 == self.model.chains.len()) {
            self.open(View::MixChain(m));
            return;
        }
        self.open(View::Chain(pair));
    }

    fn title(&self, view: View) -> String {
        match view {
            View::Main => "MasterChain".into(),
            View::Rack(pair) => format!("Rack {} – MasterChain", self.model.pair_label(pair)),
            View::Chain(pair) => format!("FX {} – MasterChain", self.model.pair_label(pair)),
            View::Browser => "Add effect – MasterChain".into(),
            View::Rules => "Rules – MasterChain".into(),
            View::Mixer => "Mixer – MasterChain".into(),
            View::Settings => "Settings – MasterChain".into(),
            View::MixChain(k) => format!("FX {} – MasterChain", self.chain_title(k)),
            View::Effects => "Effects – MasterChain".into(),
        }
    }

    /// Whether a view still refers to something that exists.
    fn exists(&self, view: View) -> bool {
        match view {
            View::Main => true,
            View::Rack(pair) | View::Chain(pair) => pair < self.model.chains.len(),
            View::Browser | View::Rules | View::Mixer | View::Settings => true,
            View::MixChain(k) => self.chain_keys.get(k).is_some_and(|key| self.chain_owner(key).is_some()),
            // Its chain gone: the first output's instead.
            View::Effects => true,
        }
    }

    fn show(&mut self, ui: &mut egui::Ui, view: View) {
        self.undo_keys(ui);
        match view {
            View::Main => self.main_view(ui),
            View::Rack(pair) => {
                egui::ScrollArea::horizontal().show(ui, |ui| self.rack(ui, pair));
            }
            View::Chain(pair) => self.chain_view(ui, pair),
            View::Browser => self.browser_view(ui),
            View::Rules => self.rules_view(ui),
            View::Mixer => self.mixer_view(ui),
            View::Settings => self.settings_view(ui),
            View::Effects => {
                if !self.exists(self.effects) || matches!(self.effects, View::Effects) {
                    self.effects = View::Chain(0);
                }
                match self.effects {
                    View::MixChain(k) => self.mix_chain_view(ui, k),
                    View::Chain(pair) => self.chain_view(ui, pair),
                    _ => {}
                }
            }
            View::MixChain(k) => self.mix_chain_view(ui, k),
        }
    }

    /// A mix's or a source's chain, lent out as the chain after the pairs' while drawn.
    fn mix_chain_view(&mut self, ui: &mut egui::Ui, k: usize) {
        let key = self.chain_keys[k].clone();
        let index = self.model.lend_mix_chain(&key);
        self.lent_mix = Some(k);
        self.chain_view(ui, index);
        self.lent_mix = None;
        self.model.return_mix_chain();
    }

    /// Views that lay out their own panels (the others go into a central panel).
    fn has_panels(view: View) -> bool {
        matches!(view, View::Main | View::Chain(_) | View::MixChain(_) | View::Effects | View::Browser)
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
fn meter(ui: &mut egui::Ui, width: f32, level: f32, muted: bool) {
    let (rect, _) = ui.allocate_exact_size(egui::vec2(width, 4.0), egui::Sense::hover());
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

pub(crate) fn slot_title(slot: &EffectSlot) -> String {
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

/// The EQ's response, 20 Hz – 20 kHz (log), ±12 dB, grid at 0/±6 dB and the bands.
fn eq_curve(ui: &mut egui::Ui, profile: &EqProfile, height: f32) {
    let (rect, _) = ui.allocate_exact_size(egui::vec2(ui.available_width(), height), egui::Sense::hover());
    let painter = ui.painter_at(rect);
    painter.rect_filled(rect, 6.0, ui.visuals().extreme_bg_color.gamma_multiply(0.6));
    let grid = ui.visuals().weak_text_color().gamma_multiply(0.4);
    let x_of = |f: f64| rect.left() + rect.width() * ((f / 20.0).log10() / 3.0) as f32;
    let y_of = |db: f64| rect.center().y - rect.height() / 2.0 * (db.clamp(-12.0, 12.0) / 12.0) as f32;
    for db in [-6.0, 0.0, 6.0] {
        painter.hline(rect.x_range(), y_of(db), egui::Stroke::new(if db == 0.0 { 1.0 } else { 0.5 }, grid));
    }
    for &f in FREQUENCIES.iter() {
        painter.vline(x_of(f as f64), rect.y_range(), egui::Stroke::new(0.5, grid));
    }
    let points: Vec<egui::Pos2> = (0..=200)
        .map(|i| {
            let f = 20.0 * 1000f64.powf(i as f64 / 200.0);
            egui::pos2(x_of(f), y_of(profile.magnitude_db(f, 48_000.0)))
        })
        .collect();
    painter.add(egui::Shape::line(points, egui::Stroke::new(2.0, widgets::accent(ui))));
}

/// The 10-band EQ: a vertical slider, value, frequency and Q per band, preamp, curves.
pub(super) fn eq_editor(ui: &mut egui::Ui, profile: &mut EqProfile) -> bool {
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
        if root == View::Main {
            self.closing(&ctx);
        }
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
                View::Main => [480.0, 820.0],
                View::Rack(_) => [900.0, 330.0],
                View::Chain(_) => [960.0, 640.0],
                View::Browser => [860.0, 520.0],
                View::Rules => [820.0, 560.0],
                View::Mixer => [1000.0, 720.0],
                View::MixChain(_) | View::Effects => [960.0, 680.0],
                View::Settings => [780.0, 560.0],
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
        ctx.request_repaint_after(Duration::from_millis(1000 / self.snapshot.prefs.frame_rate().max(1) as u64));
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

impl App {
    /// The main window being closed: as the Mac's Dock "Quit" asks – quit MasterChain, or keep
    /// it running in the background (the service plays on; the window opens again from the
    /// menu or with `masterchain`). Remembered when chosen so (Settings → General).
    fn closing(&mut self, ctx: &egui::Context) {
        if ctx.input(|i| i.viewport().close_requested()) && self.close_asked.is_none() && !self.close_confirmed {
            match self.snapshot.prefs.close_behavior.as_str() {
                "quit" => {
                    let _ = self.client.request("quit");
                }
                "keepRunning" => {}
                _ => {
                    ctx.send_viewport_cmd(egui::ViewportCommand::CancelClose);
                    self.close_asked = Some(false);
                }
            }
        }
        let Some(mut remember) = self.close_asked else { return };
        let mut choice = None;
        egui::Modal::new(egui::Id::unique("close-main-window")).show(ctx, |ui| {
            ui.set_max_width(360.0);
            ui.heading("Quit MasterChain?");
            ui.label("MasterChain can keep running in the background: the sound plays on, and the window opens again from the application menu or with `masterchain`.");
            ui.checkbox(&mut remember, "Don't ask again");
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                if ui.button("Keep running").clicked() {
                    choice = Some("keepRunning");
                }
                if ui.button("Quit MasterChain").clicked() {
                    choice = Some("quit");
                }
                if ui.button("Cancel").clicked() {
                    choice = Some("cancel");
                }
            });
        });
        self.close_asked = Some(remember);
        let Some(choice) = choice else { return };
        self.close_asked = None;
        if choice == "cancel" {
            return;
        }
        if remember {
            self.set_prefs(|p| p.close_behavior = choice.into());
        }
        if choice == "quit" {
            let _ = self.client.request("quit");
        }
        self.close_confirmed = true;
        ctx.send_viewport_cmd(egui::ViewportCommand::Close);
    }
}
