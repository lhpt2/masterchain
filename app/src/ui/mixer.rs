//! The mixer window (docs/ui-spec/mixer-window.md), as on the Mac: tabs Mixer, Matrix,
//! Effects, Graph, Rules. Sources play into mixes; mixes play on outputs (through the outputs'
//! chains) or into other mixes. "Everything else" – what plays in no mix of its own – is a
//! source in one mix at least.

use super::*;
use masterchain_core::mixer::{self as mx, route_bit, GroupKind, InputMix, MixSource, MixerGroup, SourceKind};
use std::collections::{BTreeSet, HashMap};

const MAX_MIXES: usize = 16;
const MAX_SOURCES: usize = 32;
const STRIP: f32 = 92.0;
/// Height of the strips' footer (level text; a mix's outputs under it), the same in every strip
/// so faders line up.
const FOOTER: f32 = 84.0;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Tab {
    #[default]
    Mixer,
    Matrix,
    Effects,
    Graph,
    Rules,
}

/// Whose chain a chain key is.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Owner {
    Mix(usize),
    /// A mix's post-fader chain.
    MixPost(usize),
    /// An output pair's post-fader chain.
    PairPost(usize),
    /// A source: (mix, source) of its first strip.
    Source(usize, usize),
}

#[derive(Default)]
pub struct MixerUi {
    pub tab: Tab,
    folded: BTreeSet<Uuid>,
    /// The mix docked on the mixer's left (it stays in view while the others scroll).
    docked: Option<Uuid>,
    hide_outputs: bool,
    /// The strip last touched: a chain key, or "pair:<n>" (the Effects tab shows its chain).
    touched: Option<String>,
    mix_levels: Vec<Level>,
    source_levels: HashMap<String, Level>,
    pair_levels: Vec<Level>,
    /// Output matrix: single points instead of left and right together.
    unlinked: bool,
    /// REAPER export/import: the file, and whether the export is a whole project.
    reaper_path: String,
    reaper_project: bool,
    /// A mix dropped onto another one this frame: (from, to).
    mix_drop: Option<(usize, usize)>,
    /// The "Audio processes" window is open.
    processes: bool,
    /// Marked strips ("src:<mix>:<source>", "strip:<mix>:<source>:<channel>"): a fader, mute,
    /// solo or pan moved on one of them moves them all.
    marked: BTreeSet<String>,
    /// The strip marked last (for Shift ranges), and the strips in the order last shown.
    mark_anchor: Option<String>,
    strip_order: Vec<String>,
    shown_order: Vec<String>,
}

/// A mix being dragged: its place.
#[derive(Clone, Copy)]
struct MixPayload(usize);

/// A source being dragged: its mix and its place there.
#[derive(Clone, Copy)]
struct SourcePayload(usize, usize);

enum SourceAction {
    Remove,
    MoveTo(Uuid),
    CopyTo(Uuid),
}

enum GroupAction {
    New(GroupKind),
    Toggle(usize),
    Delete(usize),
}

enum MixAction {
    Delete,
    Move(i64),
}

impl App {
    // MARK: Chains of mixes and sources

    /// Whose chain a key is (its first place).
    pub(super) fn chain_owner(&self, key: &str) -> Option<Owner> {
        if let Some(pair) = key.strip_prefix("post:").and_then(|p| p.parse::<usize>().ok()) {
            return (pair < self.model.pair_count()).then_some(Owner::PairPost(pair));
        }
        if let Some(m) = self.model.mixes.iter().position(|m| m.post_chain_key().eq_ignore_ascii_case(key)) {
            return Some(Owner::MixPost(m));
        }
        for (m, mix) in self.model.mixes.iter().enumerate() {
            if mix.chain_key().eq_ignore_ascii_case(key) {
                return Some(Owner::Mix(m));
            }
        }
        for (m, mix) in self.model.mixes.iter().enumerate() {
            if let Some(s) = mix.sources.iter().position(|s| s.chain_key() == key) {
                return Some(Owner::Source(m, s));
            }
        }
        None
    }

    /// The title of a registered chain (a mix's or a source's name).
    pub(super) fn chain_title(&self, k: usize) -> String {
        let Some(key) = self.chain_keys.get(k) else { return String::new() };
        match self.chain_owner(key) {
            Some(Owner::Mix(m)) => self.model.mix_name(m),
            Some(Owner::MixPost(m)) => format!("{} · post-fader", self.model.mix_name(m)),
            Some(Owner::PairPost(p)) => format!("Outputs {} · post-fader", self.model.pair_label(p)),
            Some(Owner::Source(m, s)) => source_label(&self.model.mixes[m].sources[s].kind, &[]).0,
            None => key.clone(),
        }
    }

    fn chain_index(&mut self, key: &str) -> usize {
        match self.chain_keys.iter().position(|k| k == key) {
            Some(k) => k,
            None => {
                self.chain_keys.push(key.to_string());
                self.chain_keys.len() - 1
            }
        }
    }

    /// Opens the FX window of a mix's or a source's chain.
    pub(super) fn open_key_chain(&mut self, key: &str) {
        let k = self.chain_index(key);
        self.open(View::MixChain(k));
    }

    /// Opens the plugin browser for a mix's or a source's chain.
    fn open_key_browser(&mut self, key: &str) {
        self.browser.target = usize::MAX;
        self.browser.mix = Some(key.to_string());
        self.browser.replace = None;
        self.open(View::Browser);
    }

    // MARK: Window

    pub(super) fn mixer_view(&mut self, ui: &mut egui::Ui) {
        self.mixer_refresh();
        ui.vertical_centered(|ui| {
            egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.5)).corner_radius(7.0).inner_margin(2.0).show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 2.0;
                    for (tab, icon, title) in [
                        (Tab::Mixer, look::icon::FADERS, "Mixer"),
                        (Tab::Matrix, look::icon::GRID, "Matrix"),
                        (Tab::Effects, look::icon::SLIDERS_H, "Effects"),
                        (Tab::Graph, look::icon::GRAPH, "Graph"),
                        (Tab::Rules, look::icon::LIST, "Rules"),
                    ] {
                        let button = egui::Button::selectable(self.mixer.tab == tab, format!("{icon}  {title}")).min_size(egui::vec2(84.0, 24.0));
                        if ui.add(button).clicked() {
                            self.mixer.tab = tab;
                        }
                    }
                });
            })
            .response
            .on_hover_text("The mixer, the routing as a matrix, the effects, the routing as a graph, the rules and defaults");
        });
        ui.separator();
        match self.mixer.tab {
            Tab::Mixer => self.mixer_tab(ui),
            Tab::Matrix => {
                egui::ScrollArea::both().auto_shrink([false, false]).show(ui, |ui| self.matrix_tab(ui));
            }
            Tab::Effects => self.effects_tab(ui),
            Tab::Graph => self.graph_tab(ui),
            Tab::Rules => self.rules_view(ui),
        }
        self.send_edits();
    }

    /// The applications playing (every 2 s) and the mixes' and sources' levels.
    fn mixer_refresh(&mut self) {
        if self.streams_loaded.is_none_or(|t| t.elapsed() > Duration::from_millis(2000)) {
            self.streams_loaded = Some(std::time::Instant::now());
            if let Ok(text) = self.client.request("streams") {
                self.streams = json::from_str(&text).unwrap_or_default();
            }
        }
        #[derive(serde::Deserialize, Default)]
        struct Levels {
            mixes: Vec<Level>,
            sources: std::collections::BTreeMap<String, Level>,
            pairs: Vec<Level>,
        }
        let Some(levels) = self.client.request("mixer-meters").ok().and_then(|t| json::from_str::<Levels>(&t).ok()) else { return };
        // Peaks fall back slowly (held), the rest as it is.
        let hold = |old: &Level, new: Level| Level { peak: [new.peak[0].max(old.peak[0] * 0.85), new.peak[1].max(old.peak[1] * 0.85)], ..new };
        self.mixer.mix_levels = levels.mixes.into_iter().enumerate().map(|(m, new)| hold(&self.mixer.mix_levels.get(m).cloned().unwrap_or_default(), new)).collect();
        for (key, new) in levels.sources {
            let old = self.mixer.source_levels.get(&key).cloned().unwrap_or_default();
            self.mixer.source_levels.insert(key, hold(&old, new));
        }
        self.mixer.pair_levels = levels.pairs;
    }

    // MARK: Tab "Mixer"

    fn mixer_tab(&mut self, ui: &mut egui::Ui) {
        self.processes_window(ui);
        // The strips in the order shown last frame (for Shift ranges); Escape unmarks them.
        self.mixer.shown_order = std::mem::take(&mut self.mixer.strip_order);
        if ui.input(|i| i.key_pressed(egui::Key::Escape)) {
            self.mixer.marked.clear();
        }
        ui.spacing_mut().item_spacing.y = 8.0;
        self.safety_banner(ui);
        if !self.engine_status.missing.is_empty() {
            ui.horizontal(|ui| self.status_line(ui));
        }
        ui.horizontal(|ui| {
            let full = self.model.mixes.len() >= MAX_MIXES;
            if ui.add_enabled(!full, egui::Button::new(format!("{}  New mix", look::icon::PLUS))).clicked() {
                self.model.mixes.push(InputMix::new(""));
                self.edited = true;
            }
            if self.unassigned_sources() > 0 && ui.small_button(format!("{}  Show unassigned sources", look::icon::INFO)).on_hover_text("The matrix, with the applications that are in no mix").clicked() {
                self.mixer.tab = Tab::Matrix;
            }
            if !self.snapshot.running {
                ui.colored_label(egui::Color32::from_rgb(255, 159, 10), format!("{}  MasterChain is stopped: the mixes play once it runs.", look::icon::PAUSE));
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.menu_button(look::icon::DOTS, |ui| {
                    let mut show = !self.mixer.hide_outputs;
                    if ui.checkbox(&mut show, "Show the outputs as strips").changed() {
                        self.mixer.hide_outputs = !show;
                    }
                    let mut idle = self.snapshot.prefs.hide_idle_sources;
                    if ui.checkbox(&mut idle, "Hide idle sources").on_hover_text("Applications in a mix that play nothing now: their strips hidden").changed() {
                        self.set_prefs(|p| p.hide_idle_sources = idle);
                    }
                    ui.horizontal(|ui| {
                        ui.label("Fader height");
                        let slider = ui.add(egui::Slider::new(&mut self.snapshot.prefs.fader_extra, -150.0..=300.0).show_value(false));
                        if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
                            self.push_prefs();
                        }
                        if ui.small_button("Reset").clicked() {
                            self.set_prefs(|p| p.fader_extra = 0.0);
                        }
                    });
                    if ui.add_enabled(!self.snapshot.prefs.strip_widths.is_empty(), egui::Button::new("Reset all strip widths")).clicked() {
                        self.set_prefs(|p| p.strip_widths.clear());
                        ui.close();
                    }
                    if ui.button(format!("{}  Settings…", look::icon::GEAR)).clicked() {
                        self.open(View::Settings);
                        ui.close();
                    }
                    ui.separator();
                    if ui.button("Hide all sources (mixes folded)").clicked() {
                        self.mixer.folded = self.model.mixes.iter().map(|m| m.id).collect();
                        ui.close();
                    }
                    if ui.button("Show all sources").clicked() {
                        self.mixer.folded.clear();
                        ui.close();
                    }
                    ui.separator();
                    ui.menu_button("REAPER", |ui| self.reaper_menu(ui));
                    ui.separator();
                    if ui.button("Audio processes…").on_hover_text("What plays now: each application's streams, its process and the mixes it is in").clicked() {
                        self.mixer.processes = true;
                        ui.close();
                    }
                    if ui.button("Graph…").clicked() {
                        self.mixer.tab = Tab::Graph;
                        ui.close();
                    }
                    if ui.button("Rules/Defaults…").clicked() {
                        self.mixer.tab = Tab::Rules;
                        ui.close();
                    }
                })
                .response
                .on_hover_text("More: outputs as strips, fold the mixes, REAPER, the graph, rules for applications");
                widgets::info_badge(
                    ui,
                    "Applications in a mix play only through it (each gets a MasterChain sink of its own). What plays in no mix of its own \
                     (“Everything else”) plays in the mixes it is routed to (input matrix, a screen marks them). Applications that start \
                     playing without a rule arrive in the mixes chosen for them (a tray marks them; Rules, input matrix). A source's \
                     effect chain is shared by its mixes (it runs once). Mixes play on outputs – through the outputs' chains – or into \
                     other mixes.",
                );
                if !self.snapshot.capture_device.is_empty() {
                    ui.weak(format!("{}  {}", look::icon::MIC, self.snapshot.capture_device)).on_hover_text("Where the inputs come from: the system's default input");
                }
            });
        });
        let height = (ui.available_height() - 18.0).max(380.0);
        let mut source_actions = Vec::new();
        let mut mix_actions = Vec::new();
        let docked = self.mixer.docked.and_then(|id| self.model.mixes.iter().position(|m| m.id == id));
        ui.horizontal_top(|ui| {
            ui.spacing_mut().item_spacing.x = 10.0;
            if let Some(m) = docked {
                let (sources, mix) = self.mix_group(ui, m, height);
                source_actions.extend(sources);
                if let Some(a) = mix {
                    mix_actions.push((m, a));
                }
            }
            egui::ScrollArea::horizontal().auto_shrink([false, false]).show(ui, |ui| {
                ui.horizontal_top(|ui| {
                    ui.spacing_mut().item_spacing.x = 14.0;
                    for m in (0..self.model.mixes.len()).filter(|m| Some(*m) != docked) {
                        let (sources, mix) = self.mix_group(ui, m, height);
                        source_actions.extend(sources);
                        if let Some(a) = mix {
                            mix_actions.push((m, a));
                        }
                    }
                    if !self.mixer.hide_outputs {
                        let (rect, _) = ui.allocate_exact_size(egui::vec2(8.0, height - 10.0), egui::Sense::hover());
                        for x in [rect.center().x - 2.0, rect.center().x + 2.0] {
                            ui.painter().vline(x, rect.y_range(), egui::Stroke::new(2.0, ui.visuals().weak_text_color()));
                        }
                        self.outputs_group(ui, height);
                    }
                });
            });
        });
        // Changes after drawing (indices stay valid while drawing).
        if let Some((from, to)) = self.mixer.mix_drop.take() {
            if from < self.model.mixes.len() && to < self.model.mixes.len() {
                let mix = self.model.mixes.remove(from);
                self.model.mixes.insert(to, mix);
                self.edited = true;
            }
        }
        for (m, s, action) in source_actions.into_iter().rev() {
            let Some(source) = self.model.mixes.get(m).and_then(|x| x.sources.get(s)).cloned() else { continue };
            match action {
                SourceAction::Remove => {
                    self.model.mixes[m].sources.remove(s);
                }
                SourceAction::MoveTo(target) => {
                    let from = self.model.mixes[m].id;
                    self.model.mixes = mx::moving_source(&self.model.mixes, source.id, from, target);
                }
                SourceAction::CopyTo(target) => {
                    if let Some(mix) = self.model.mixes.iter_mut().find(|x| x.id == target) {
                        mix.add(MixSource { id: Uuid::new_v4(), ..source });
                    }
                }
            }
            self.edited = true;
        }
        for (m, action) in mix_actions {
            match action {
                MixAction::Delete if self.model.mixes.len() > 1 => {
                    let mix = self.model.mixes.remove(m);
                    self.model.mix_chains.remove(&mix.chain_key());
                    for other in &mut self.model.mixes {
                        mx::set_routes_into(other, mix.id, 0);
                    }
                }
                MixAction::Delete => {}
                MixAction::Move(step) => {
                    if let Some(order) = mx::order_moving_by(&self.model.mixes, self.model.mixes[m].id, step) {
                        self.model.mixes = mx::ordered(&self.model.mixes, &order);
                    }
                }
            }
            self.model.ensure_everything_else();
            self.edited = true;
        }
    }

    /// Applications playing now that are in no mix.
    fn unassigned_sources(&self) -> usize {
        let captured = self.model.captured_apps();
        self.running_apps().iter().filter(|(id, _)| !captured.contains(id)).count()
    }

    /// One mix: its sources' strips (unless folded), "Add source", its own strip.
    /// Source changes come as (mix, source, change); a source dropped here comes from another mix.
    fn mix_group(&mut self, ui: &mut egui::Ui, m: usize, height: f32) -> (Vec<(usize, usize, SourceAction)>, Option<MixAction>) {
        let mut source_actions = Vec::new();
        let mut mix_action = None;
        let folded = self.mixer.folded.contains(&self.model.mixes[m].id);
        let running = if self.snapshot.prefs.hide_idle_sources { self.running_apps() } else { Vec::new() };
        let fill = ui.visuals().faint_bg_color.gamma_multiply(1.8);
        let dragging = egui::DragAndDrop::payload::<SourcePayload>(ui.ctx()).is_some_and(|p| p.0 != m) || egui::DragAndDrop::payload::<MixPayload>(ui.ctx()).is_some_and(|p| p.0 != m);
        let group = egui::Frame::new().fill(fill).corner_radius(8.0).inner_margin(6.0).show(ui, |ui| {
            ui.set_min_height(height);
            ui.horizontal_top(|ui| {
                ui.spacing_mut().item_spacing.x = 4.0;
                if !folded {
                    for s in 0..self.model.mixes[m].sources.len() {
                        if matches!(self.model.mixes[m].sources[s].kind, SourceKind::Others {}) {
                            continue;
                        }
                        if self.snapshot.prefs.hide_idle_sources && matches!(&self.model.mixes[m].sources[s].kind, SourceKind::App { bundle_id, .. } if !running.iter().any(|(id, _)| id == bundle_id)) {
                            continue;
                        }
                        if let Some(action) = self.source_strip(ui, m, s, height) {
                            source_actions.push((m, s, action));
                        }
                        if self.model.mixes[m].sources.get(s).is_some_and(|x| x.strips() > 1) && !self.model.mixes[m].stereo {
                            self.channel_strips(ui, m, s, height);
                        }
                    }
                    self.add_source_strip(ui, m, height);
                }
                mix_action = self.mix_strip(ui, m, height);
            });
        });
        // Sources dragged here from another mix: moved, or copied with Ctrl.
        if dragging && group.response.contains_pointer() {
            ui.painter().rect_stroke(group.response.rect, 8.0, egui::Stroke::new(2.0, widgets::accent(ui)), egui::StrokeKind::Inside);
        }
        if let Some(payload) = group.response.dnd_release_payload::<SourcePayload>() {
            let SourcePayload(from, s) = *payload;
            if from != m {
                let target = self.model.mixes[m].id;
                let copy = ui.input(|i| i.modifiers.command);
                source_actions.push((from, s, if copy { SourceAction::CopyTo(target) } else { SourceAction::MoveTo(target) }));
            }
        }
        if let Some(payload) = group.response.dnd_release_payload::<MixPayload>() {
            if payload.0 != m {
                self.mixer.mix_drop = Some((payload.0, m));
            }
        }
        (source_actions, mix_action)
    }

    // MARK: Strips

    fn source_strip(&mut self, ui: &mut egui::Ui, m: usize, s: usize, height: f32) -> Option<SourceAction> {
        let mut action = None;
        let running = self.running_apps();
        let accent = widgets::accent(ui);
        let source = self.model.mixes[m].sources[s].clone();
        let key = source.chain_key();
        let remote = self.track_address(self.model.mixes[m].id, Some(source.id));
        let (name, icon, tip) = source_label(&source.kind, &running);
        let faded = matches!(&source.kind, SourceKind::App { bundle_id, .. } if !running.iter().any(|(id, _)| id == bundle_id));
        let stereo = !matches!(source.kind, SourceKind::Input { .. });
        let mut levels = self.mixer.source_levels.get(&key).cloned().unwrap_or_default();
        if !self.snapshot.prefs.source_meter_detail {
            // Settings: sources' meters without RMS and loudness
            levels.rms = [0.0; 2];
            levels.lufs = [-999.0; 2];
        }
        let gain = (source.gain_db as f32, source.muted);
        let others: Vec<(Uuid, String)> = self.model.mixes.iter().enumerate().filter(|(i, _)| *i != m).map(|(i, x)| (x.id, self.model.mix_name(i))).collect();
        let mut changed = source.clone();
        let mut input_db = self.model.input_gains.get(&key).copied().unwrap_or(0.0) as f32;
        let mut inverted = self.model.inverted.contains(&key);
        let mut gain_changed = false;
        let mut open_chain = false;
        let mut set_channels: Option<Option<usize>> = None;
        let mut set_flags: Option<(bool, bool, bool)> = None;
        let mark = format!("src:{}:{}", self.model.mixes[m].id, source.id);
        let marked = self.mixer.marked.contains(&mark);
        self.mixer.strip_order.push(mark.clone());
        let width = self.strip_width(&key, STRIP);
        let stroke = if marked { egui::Stroke::new(2.0, accent) } else { egui::Stroke::NONE };
        let response = egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.75)).stroke(stroke).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
            ui.set_width(width);
            ui.set_min_height(height - 12.0);
            ui.vertical_centered(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                let color = if faded { ui.visuals().weak_text_color() } else { ui.visuals().text_color() };
                // The icon is the handle: drag it onto another mix (Ctrl: copy).
                let handle = ui.dnd_drag_source(ui.make_persistent_id(("mix-source", source.id)), SourcePayload(m, s), |ui| {
                    ui.label(egui::RichText::new(icon).size(20.0).color(color));
                });
                handle.response.on_hover_text(format!("{tip}\nDrag onto another mix to move it there (Ctrl: copy)")).on_hover_cursor(egui::CursorIcon::Grab);
                ui.add(egui::Label::new(egui::RichText::new(&name).small().strong().color(color)).truncate()).on_hover_text(&tip);
                // Input gain before the chain, polarity.
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 3.0;
                    ui.add_space(6.0);
                    let knob = widgets::knob(ui, &mut input_db, -24.0, 24.0, 0.0, 22.0).on_hover_text(format!("Input gain before the effect chain: {input_db:+.1} dB (double-click the knob: 0 dB)"));
                    gain_changed |= knob.changed();
                    ui.label(egui::RichText::new(format!("{input_db:+.1}")).small().monospace());
                    if ui.add(egui::Button::selectable(inverted, egui::RichText::new("Ø").small().strong())).on_hover_text("Invert the polarity (phase) of this source").clicked() {
                        inverted = !inverted;
                        gain_changed = true;
                    }
                });
                open_chain |= self.strip_fx_list(ui, &key, None, height);
                let mut pan = changed.pan as f32;
                if widgets::pan(ui, &mut pan, stereo, width - 6.0).changed() {
                    changed.pan = pan as f64;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 3.0;
                    ui.add_space(4.0);
                    if widgets::letter_button(ui, "M", changed.muted, egui::Color32::from_rgb(255, 69, 58), "Mute") {
                        changed.muted = !changed.muted;
                    }
                    if widgets::letter_button(ui, "S", changed.solo, egui::Color32::from_rgb(255, 214, 10), "Solo in this mix: it plays only its soloed sources") {
                        changed.solo = !changed.solo;
                    }
                    let (icon, help) = if changed.linked_gain {
                        (look::icon::LINK, "Fader linked: it moves with this source's linked faders in the other mixes (click: unlink)")
                    } else {
                        (look::icon::LINK_BREAK, "Link the fader with this source's linked faders in the other mixes")
                    };
                    if ui.add(egui::Button::selectable(changed.linked_gain, egui::RichText::new(icon).small())).on_hover_text(help).clicked() {
                        changed.linked_gain = !changed.linked_gain;
                    }
                });
                let mut db = changed.gain_db as f32;
                self.fader_with_meters(ui, &mut db, levels, changed.muted, accent, height, "Level of this source in the mix (double-click: 0 dB; right-click: MIDI learn)", &remote);
                changed.gain_db = db as f64;
            });
        });
        self.width_handle(ui, response.response.rect, &key, STRIP);
        let response = response.response.interact(egui::Sense::click());
        if response.clicked() {
            self.mixer.touched = Some(key.clone());
            let modifiers = ui.input(|i| i.modifiers);
            self.mark(&mark, modifiers);
        }
        response.context_menu(|ui| {
            if ui.button("Effects…").clicked() {
                open_chain = true;
                ui.close();
            }
            if !others.is_empty() {
                ui.menu_button("Move to mix", |ui| {
                    for (id, name) in &others {
                        if ui.button(name).clicked() {
                            action = Some(SourceAction::MoveTo(*id));
                            ui.close();
                        }
                    }
                });
                ui.menu_button("Also in mix", |ui| {
                    for (id, name) in &others {
                        if ui.button(name).clicked() {
                            action = Some(SourceAction::CopyTo(*id));
                            ui.close();
                        }
                    }
                });
            }
            ui.separator();
            ui.menu_button("Channels", |ui| {
                let known = if source.channels > 0 { format!("As it plays ({})", source.channels) } else { "As it plays".into() };
                if ui.radio(source.chosen_channels.is_none(), known).clicked() {
                    set_channels = Some(None);
                    ui.close();
                }
                for n in [2usize, 4, 6, 8, 12, 16] {
                    if ui.radio(source.chosen_channels == Some(n), n.to_string()).clicked() {
                        set_channels = Some(Some(n));
                        ui.close();
                    }
                }
            });
            if source.strips() > 1 {
                let mut flags = (source.links_strip_faders, source.links_strip_mutes, source.first_two_only);
                ui.checkbox(&mut flags.0, "Link the channels' faders");
                ui.checkbox(&mut flags.1, "Link the channels' mutes");
                if self.model.mixes[m].stereo {
                    ui.checkbox(&mut flags.2, "Only its first two channels").on_hover_text("In this stereo mix: only left and right, else all its channels mixed down");
                }
                if flags != (source.links_strip_faders, source.links_strip_mutes, source.first_two_only) {
                    set_flags = Some(flags);
                }
            }
            ui.separator();
            if ui.button(egui::RichText::new("Remove from the mix").color(egui::Color32::from_rgb(255, 69, 58))).clicked() {
                action = Some(SourceAction::Remove);
                ui.close();
            }
        });
        if open_chain {
            self.open_key_chain(&key);
        }
        if gain_changed {
            self.model.input_gains.insert(key.clone(), input_db as f64);
            if inverted {
                self.model.inverted.insert(key.clone());
            } else {
                self.model.inverted.remove(&key);
            }
            self.edited = true;
        }
        if let Some(n) = set_channels {
            changed.chosen_channels = n;
        }
        if let Some((faders, mutes, two)) = set_flags {
            changed.links_strip_faders = faders;
            changed.links_strip_mutes = mutes;
            changed.first_two_only = two;
        }
        if changed != source && marked && self.mixer.marked.len() > 1 {
            // The other marked strips follow: the fader by as much, mute, solo and pan as set.
            let delta = changed.gain_db - source.gain_db;
            let (mute, solo, pan) = (changed.muted != source.muted, changed.solo != source.solo, changed.pan != source.pan);
            self.follow_marked(&mark, |other| {
                other.gain_db = (other.gain_db + delta).clamp(-60.0, 12.0);
                if mute {
                    other.muted = changed.muted;
                }
                if solo {
                    other.solo = changed.solo;
                }
                if pan {
                    other.pan = changed.pan;
                }
            }, |other, k| {
                other.set_strip_gain_db(k, (other.strip_gain_db(k) + delta).clamp(-60.0, 12.0));
                if mute {
                    other.set_strip_muted(k, changed.muted);
                }
            });
        }
        if changed != source {
            let mix_id = self.model.mixes[m].id;
            let moved = (changed.gain_db as f32, changed.muted) != gain && changed.linked_gain;
            self.model.mixes[m].sources[s] = changed.clone();
            if moved {
                self.model.mixes = mx::following_linked_gain(&self.model.mixes, &changed, mix_id);
            }
            self.edited = true;
        }
        action
    }

    /// The fader with its two meters, the level under it (the footer).
    /// `remote`: the strip's OSC address ("/track/3"), for MIDI learn on a right-click.
    fn fader_with_meters(&mut self, ui: &mut egui::Ui, db: &mut f32, levels: Level, muted: bool, accent: egui::Color32, height: f32, help: &str, remote: &str) -> bool {
        let fader_height = self.fader_height(height);
        // Down to the bottom: every strip's fader on the same line.
        ui.add_space((ui.available_height() - fader_height - FOOTER - 14.0).max(0.0));
        let mut changed = false;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 2.0;
            ui.add_space(8.0);
            let fader = widgets::fader(ui, db, -60.0, 12.0, accent, fader_height, help);
            changed = fader.changed();
            self.midi_learn_menu(&fader, remote);
            meters(ui, &levels, fader_height - 24.0, muted);
        });
        level_text(ui, *db, &levels, self.snapshot.prefs.show_loudness && levels.lufs[1] > -998.0);
        changed
    }

    /// A strip's effects: the FX bar (on/off, count, open, add) and the effects' names. True: the
    /// chain's window is to be opened. `pair`: an output's chain (else a mix's or a source's).
    fn strip_fx_list(&mut self, ui: &mut egui::Ui, key: &str, pair: Option<usize>, height: f32) -> bool {
        let mut open = false;
        let slots: Vec<(Uuid, String, bool, bool)> = match pair {
            Some(p) => self.model.chains.get(p).map(|c| c.iter().map(|s| (s.id, super::slot_title(s), s.bypassed, s.separate_process)).collect()).unwrap_or_default(),
            None => self.model.mix_chains.get(key).map(|c| c.iter().map(|s| (s.id, super::slot_title(s), s.bypassed, s.separate_process)).collect()).unwrap_or_default(),
        };
        let mut toggle = None;
        let mut remove = None;
        let mut replace = None;
        let mut restart = None;
        let mut rack = false;
        let mut show = None;
        let mut add = false;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 2.0;
            ui.label(egui::RichText::new(if slots.is_empty() { "FX".to_string() } else { format!("FX {}", slots.len()) }).small().strong());
            let chain = match pair {
                Some(p) => self.model.chains.get(p).cloned().unwrap_or_default(),
                None => self.model.mix_chains.get(key).cloned().unwrap_or_default(),
            };
            let ms = self.chain_latency_ms(&chain);
            if ms >= 0.5 {
                ui.label(egui::RichText::new(format!("{ms:.1} ms")).small().color(widgets::secondary(ui))).on_hover_text(format!("Latency: the effects delay this by {ms:.1} ms"));
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.small_button(look::icon::PLUS).on_hover_text("Add an effect (plugin browser)").clicked() {
                    add = true;
                }
                let chain = ui.small_button(look::icon::SLIDERS_H).on_hover_text("The effect chain in the effects window (right-click: more)");
                if chain.clicked() {
                    open = true;
                }
                chain.context_menu(|ui| {
                    if ui.button("Add an effect…").clicked() {
                        add = true;
                        ui.close();
                    }
                    if ui.button("Effects window…").clicked() {
                        open = true;
                        ui.close();
                    }
                    if pair.is_some() && ui.button("Single view…").on_hover_text("All effects side by side (rack)").clicked() {
                        rack = true;
                        ui.close();
                    }
                });
            });
        });
        let list_height = (height * 0.16).clamp(36.0, 140.0);
        egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.6)).corner_radius(4.0).inner_margin(2.0).show(ui, |ui| {
            ui.set_width(ui.available_width());
            ui.set_height(list_height);
            egui::ScrollArea::vertical().id_salt(("fx", key, pair)).show(ui, |ui| {
                if slots.is_empty() {
                    let r = ui.add(egui::Label::new(egui::RichText::new("No effects – double-click or ＋").small().weak()).sense(egui::Sense::click()));
                    if r.double_clicked() {
                        add = true;
                    }
                }
                for (id, title, bypassed, separate) in &slots {
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 2.0;
                        if widgets::power(ui, !bypassed, if *bypassed { "Turn on" } else { "Bypass" }) {
                            toggle = Some(*id);
                        }
                        let mut text = egui::RichText::new(title).small();
                        if *bypassed {
                            text = text.strikethrough().weak();
                        }
                        let label = ui.add(egui::Label::new(text).truncate().sense(egui::Sense::click())).on_hover_text("Click to open (right-click: more)");
                        if label.clicked() {
                            show = Some(*id);
                        }
                        label.context_menu(|ui| {
                            if ui.button("Open").clicked() {
                                show = Some(*id);
                                ui.close();
                            }
                            if *separate && ui.button("Reload plugin").on_hover_text("Start the plugin's process again").clicked() {
                                restart = Some(*id);
                                ui.close();
                            }
                            if pair.is_some() && ui.button("Replace…").clicked() {
                                replace = Some(*id);
                                ui.close();
                            }
                            ui.separator();
                            if ui.button("Remove").clicked() {
                                remove = Some(*id);
                                ui.close();
                            }
                        });
                    });
                }
            });
        });
        if let Some(id) = toggle {
            let chain = match pair {
                Some(p) => self.model.chains.get_mut(p),
                None => self.model.mix_chains.get_mut(key),
            };
            if let Some(slot) = chain.and_then(|c| c.iter_mut().find(|s| s.id == id)) {
                slot.bypassed = !slot.bypassed;
                self.edited = true;
            }
        }
        if let Some(id) = restart {
            self.command(&format!("restart {id}"));
        }
        if let Some(id) = remove {
            match pair {
                Some(p) => {
                    if let Some(i) = self.model.chains.get(p).and_then(|c| c.iter().position(|s| s.id == id)) {
                        self.model.remove_slot(p, i);
                    }
                }
                None => {
                    if let Some(chain) = self.model.mix_chains.get_mut(key) {
                        if let Some(i) = chain.iter().position(|s| s.id == id) {
                            if let Some(profile) = chain.remove(i).eq_profile_id() {
                                self.model.profiles.remove(&profile);
                            }
                        }
                    }
                }
            }
            self.edited = true;
        }
        if let (Some(p), Some(id)) = (pair, replace) {
            self.browser.target = p;
            self.browser.replace = Some((p, id));
            self.open(super::View::Browser);
        }
        if let (Some(p), true) = (pair, rack) {
            self.open(super::View::Rack(p));
        }
        match (pair, show) {
            (Some(p), Some(id)) => self.open_effect(p, id),
            (None, Some(id)) => {
                self.selected.insert(self.model.chains.len(), id);
                open = true;
            }
            _ => {}
        }
        if add {
            match pair {
                Some(p) => self.open_browser(p),
                None => self.open_key_browser(key),
            }
        }
        open
    }

    fn add_source_strip(&mut self, ui: &mut egui::Ui, m: usize, height: f32) {
        let full = self.model.mixes[m].sources.len() >= MAX_SOURCES;
        let (rect, response) = ui.allocate_exact_size(egui::vec2(64.0, height - 12.0), egui::Sense::click());
        let color = widgets::secondary(ui);
        let r = rect.shrink(2.0);
        for (a, b) in [(r.left_top(), r.right_top()), (r.right_top(), r.right_bottom()), (r.right_bottom(), r.left_bottom()), (r.left_bottom(), r.left_top())] {
            ui.painter().add(egui::Shape::dashed_line(&[a, b], egui::Stroke::new(1.0, color), 5.0, 4.0));
        }
        ui.painter().text(rect.center() - egui::vec2(0.0, 10.0), egui::Align2::CENTER_CENTER, look::icon::PLUS_CIRCLE, egui::FontId::proportional(24.0), color);
        ui.painter().text(rect.center() + egui::vec2(0.0, 14.0), egui::Align2::CENTER_CENTER, "Add source", egui::FontId::proportional(11.0), color);
        let empty = self.model.mixes[m].sources.iter().all(|s| matches!(s.kind, SourceKind::Others {}));
        let tip = if empty && self.model.new_app_mix_ids().contains(&self.model.mixes[m].id) {
            "Applications without a rule of their own arrive here when they play. Click to add a source."
        } else {
            "Add a running application or inputs of the interface"
        };
        let response = response.on_hover_text(tip);
        if full {
            return;
        }
        let present: Vec<String> = self.model.mixes[m].sources.iter().map(|s| s.kind.key()).collect();
        let running = self.running_apps();
        let channels = self.snapshot.capture_channels.clone();
        let mut added = None;
        egui::Popup::menu(&response).show(|ui| {
            ui.set_min_width(240.0);
            ui.label(egui::RichText::new("Running applications").strong());
            if running.is_empty() {
                ui.weak("None");
            }
            for (id, name) in &running {
                let kind = SourceKind::App { bundle_id: id.clone(), name: name.clone() };
                if ui.add_enabled(!present.contains(&kind.key()), egui::Button::new(format!("{}  {name}", look::icon::APP))).on_hover_text(id).clicked() {
                    added = Some(kind);
                    ui.close();
                }
            }
            ui.separator();
            ui.label(egui::RichText::new("Inputs of the interface (mono)").strong());
            if channels.is_empty() {
                ui.weak("No input device");
            }
            for (c, name) in channels.iter().enumerate() {
                let kind = SourceKind::Input { channel: c as i64 };
                if ui.add_enabled(!present.contains(&kind.key()), egui::Button::new(format!("{}  Input {} ({name})", look::icon::MIC, c + 1))).clicked() {
                    added = Some(kind);
                    ui.close();
                }
            }
            if channels.len() >= 2 {
                ui.separator();
                ui.label(egui::RichText::new("Input pairs (stereo)").strong());
                for c in (0..channels.len() - 1).step_by(2) {
                    let kind = SourceKind::InputPair { first_channel: c as i64 };
                    if ui.add_enabled(!present.contains(&kind.key()), egui::Button::new(format!("{}  Input {} + Input {}", look::icon::MIC, c + 1, c + 2))).clicked() {
                        added = Some(kind);
                        ui.close();
                    }
                }
            }
        });
        if let Some(kind) = added {
            self.model.mixes[m].add(MixSource::new(kind));
            self.edited = true;
        }
    }

    fn mix_strip(&mut self, ui: &mut egui::Ui, m: usize, height: f32) -> Option<MixAction> {
        let mut action = None;
        let accent = widgets::accent(ui);
        let mix = self.model.mixes[m].clone();
        let key = mix.chain_key();
        let remote = self.track_address(mix.id, None);
        let id = mix.id;
        let count = self.model.mixes.len();
        let folded = self.mixer.folded.contains(&id);
        let new_apps = self.model.new_app_mix_ids();
        let arrive = new_apps.contains(&id);
        let everything = self.model.everything_else_mixes();
        let plays_else = everything.contains(&id);
        let levels = self.mixer.mix_levels.get(m).cloned().unwrap_or_default();
        let pairs = self.model.pair_count();
        let labels: Vec<String> = (0..pairs).map(|p| self.model.pair_label(p)).collect();
        let others: Vec<(Uuid, String, bool)> = self
            .model
            .mixes
            .iter()
            .enumerate()
            .filter(|(i, _)| *i != m)
            .map(|(i, x)| (x.id, self.model.mix_name(i), mx::would_loop(&self.model.mixes, id, x.id)))
            .collect();
        let post_key = mix.post_chain_key();
        let mut open_post = false;
        let mut toggle_dock = false;
        let groups = self.model.groups.clone();
        let mut group_mute = None;
        let mut group_action: Option<GroupAction> = None;
        let mut changed = mix.clone();
        let mut open_chain = false;
        let mut set_arrive = None;
        let mut set_else = None;
        let mut toggle_fold = false;
        let width = self.strip_width(&key, STRIP + 16.0);
        let response = egui::Frame::new().fill(accent.gamma_multiply(0.16)).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
            ui.set_width(width);
            ui.set_min_height(height - 12.0);
            ui.vertical_centered(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                let icon = if plays_else { look::icon::DESKTOP } else { look::icon::SLIDERS };
                // The icon is the handle: drag it onto another mix to put this one there.
                let handle = ui.dnd_drag_source(ui.make_persistent_id(("mix-drag", mix.id)), MixPayload(m), |ui| {
                    ui.label(egui::RichText::new(icon).size(20.0));
                });
                handle.response.on_hover_text("A mix: its sources summed, through its chain, at its volume.\nDrag onto another mix to put it there").on_hover_cursor(egui::CursorIcon::Grab);
                let mut name = changed.name.clone();
                let field = egui::TextEdit::singleline(&mut name).hint_text(format!("Mix {}", m + 1)).font(egui::TextStyle::Small).align(egui::Align2::CENTER_CENTER);
                if ui.add(field).changed() {
                    changed.name = name;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 4.0;
                    ui.add_space(8.0);
                    let sources = mix.sources.iter().filter(|s| !matches!(s.kind, SourceKind::Others {})).count();
                    let (icon, help) = if folded {
                        (look::icon::CARET_RIGHT, format!("Show the sources' strips ({sources})"))
                    } else {
                        ("\u{e138}", "Hide the sources' strips: only the mix's own".to_string())
                    };
                    if ui.small_button(icon).on_hover_text(help).clicked() {
                        toggle_fold = true;
                    }
                    if arrive {
                        ui.label(look::icon::TRAY).on_hover_text("Applications that start playing without a rule arrive here");
                    }
                    if plays_else {
                        ui.label(look::icon::DESKTOP).on_hover_text("Everything else plays here: what plays in no mix of its own – system sounds, applications without a strip");
                    }
                    let pinned = self.mixer.docked == Some(id);
                    let help = if pinned { "Docked on the mixer's left (click: among the other mixes)" } else { "Dock on the mixer's left: it stays in view while the others scroll" };
                    if ui.add(egui::Button::selectable(pinned, egui::RichText::new(look::icon::PIN).small())).on_hover_text(help).clicked() {
                        toggle_dock = true;
                    }
                    if self.post_button(ui, &post_key, "Post-fader effects: after the volume, on what goes out (a meter, say)") {
                        open_post = true;
                    }
                });
                open_chain |= self.strip_fx_list(ui, &key, None, height);
                let mut pan = changed.pan as f32;
                if widgets::pan(ui, &mut pan, true, width - 8.0).changed() {
                    changed.pan = pan as f64;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 3.0;
                    ui.add_space(20.0);
                    if widgets::letter_button(ui, "M", changed.muted, egui::Color32::from_rgb(255, 69, 58), "Mute the mix") {
                        changed.muted = !changed.muted;
                    }
                    if widgets::letter_button(ui, "S", changed.solo, egui::Color32::from_rgb(255, 214, 10), "Solo: only the soloed mixes play") {
                        changed.solo = !changed.solo;
                    }
                    for (g, group) in groups.iter().enumerate().filter(|(_, g)| g.kind == GroupKind::Mute && g.members.contains(&id)) {
                        let help = format!("Mute group “{}”: mutes all its mixes", group.name);
                        if widgets::letter_button(ui, &group.short_name(), group.muted, egui::Color32::from_rgb(255, 159, 10), &help) {
                            group_mute = Some(g);
                        }
                    }
                });
                let mut db = changed.volume_db as f32;
                self.fader_with_meters(ui, &mut db, levels, changed.muted, accent, height, "Volume of the mix (double-click: 0 dB; right-click: MIDI learn)", &remote);
                changed.volume_db = db as f64;
                ui.label(egui::RichText::new("Outputs").small().strong().color(widgets::secondary(ui)));
                ui.menu_button(egui::RichText::new(outputs_text(&changed, &labels, &others)).small(), |ui| {
                    for (p, label) in labels.iter().enumerate() {
                        let mut on = changed.output_pairs().contains(&(p as i64));
                        if ui.checkbox(&mut on, format!("Outputs {label}")).changed() {
                            changed.set_playing(p as i64, on);
                        }
                    }
                    if !others.is_empty() {
                        ui.separator();
                        ui.label(egui::RichText::new("Into mixes (nested)").small().strong());
                        for (other, name, loops) in &others {
                            let mut on = changed.into_mixes.contains(other);
                            let r = ui.add_enabled(!*loops || on, egui::Checkbox::new(&mut on, name));
                            let r = if *loops { r.on_hover_text(format!("{name} plays into this mix: that would be a loop")) } else { r };
                            if r.changed() {
                                mx::set_routes_into(&mut changed, *other, if on { route_bit::STRAIGHT } else { 0 });
                            }
                        }
                    }
                })
                .response
                .on_hover_text("Output pairs the mix plays on – through their effect chains – and the mixes it plays into (nested, after its fader, before their chains)");
            });
        });
        self.width_handle(ui, response.response.rect, &key, STRIP + 16.0);
        let safe_key = crate::model::Model::recall_safe_key(None, Some(mix.id));
        self.recall_safe_badge(ui, response.response.rect, &safe_key);
        let response = response.response.interact(egui::Sense::click());
        if response.clicked() {
            self.mixer.touched = Some(key.clone());
        }
        response.context_menu(|ui| {
            self.recall_safe_toggle(ui, &safe_key, "Recall Safe: loading a scene leaves this mix as it is (sources, levels, routing, chains)");
            if ui.button("Effects…").clicked() {
                open_chain = true;
                ui.close();
            }
            if ui.button("Post-fader effects…").clicked() {
                open_post = true;
                ui.close();
            }
            ui.separator();
            if ui.add_enabled(m > 0, egui::Button::new("Move left")).clicked() {
                action = Some(MixAction::Move(-1));
                ui.close();
            }
            if ui.add_enabled(m + 1 < count, egui::Button::new("Move right")).clicked() {
                action = Some(MixAction::Move(1));
                ui.close();
            }
            ui.separator();
            let mut on = arrive;
            if ui.add_enabled(!(arrive && new_apps.len() == 1), egui::Checkbox::new(&mut on, "New applications come here")).changed() {
                set_arrive = Some(on);
            }
            let mut on = plays_else;
            if ui.add_enabled(!(plays_else && everything.len() == 1), egui::Checkbox::new(&mut on, "Everything else plays here")).changed() {
                set_else = Some(on);
            }
            ui.separator();
            let mut stereo = self.model.mixes[m].stereo;
            if ui.checkbox(&mut stereo, "Stereo mix").on_hover_text("Multichannel sources come in as two channels (mixed down, or only their first two); the mix stays at two").changed() {
                self.model.mixes[m].stereo = stereo;
                self.edited = true;
            }
            let mut per_channel = self.model.mixes[m].chains_per_channel;
            if ui.checkbox(&mut per_channel, "Chains per channel").on_hover_text("Its chains work on each of its channels alone (else on each pair of them)").changed() {
                self.model.mixes[m].chains_per_channel = per_channel;
                self.edited = true;
            }
            ui.separator();
            ui.menu_button("Groups", |ui| {
                for (kind, title, new) in [(GroupKind::Mute, "Mute groups", "New mute group with this mix"), (GroupKind::Link, "Linked faders", "New fader link with this mix")] {
                    let of_kind: Vec<(usize, &MixerGroup)> = groups.iter().enumerate().filter(|(_, g)| g.kind == kind).collect();
                    if !of_kind.is_empty() {
                        ui.label(egui::RichText::new(title).small().strong());
                        for (g, group) in of_kind {
                            let mut on = group.members.contains(&id);
                            if ui.checkbox(&mut on, &group.name).changed() {
                                group_action = Some(GroupAction::Toggle(g));
                            }
                        }
                    }
                    if ui.button(new).clicked() {
                        group_action = Some(GroupAction::New(kind));
                        ui.close();
                    }
                    ui.separator();
                }
                if !groups.is_empty() {
                    ui.menu_button("Delete", |ui| {
                        for (g, group) in groups.iter().enumerate() {
                            if ui.button(egui::RichText::new(&group.name).color(egui::Color32::from_rgb(255, 69, 58))).clicked() {
                                group_action = Some(GroupAction::Delete(g));
                                ui.close();
                            }
                        }
                    });
                }
            });
            ui.separator();
            if ui.add_enabled(count > 1, egui::Button::new(egui::RichText::new("Delete the mix").color(egui::Color32::from_rgb(255, 69, 58)))).clicked() {
                action = Some(MixAction::Delete);
                ui.close();
            }
        });
        if toggle_fold {
            if folded {
                self.mixer.folded.remove(&id);
            } else {
                self.mixer.folded.insert(id);
            }
        }
        if open_chain {
            self.open_key_chain(&key);
        }
        if let Some(on) = set_arrive {
            self.set_new_app_mix(id, on);
        }
        if let Some(on) = set_else {
            self.set_plays_everything_else(m, on);
        }
        if open_post {
            self.open_key_chain(&post_key);
        }
        if toggle_dock {
            self.mixer.docked = if self.mixer.docked == Some(id) { None } else { Some(id) };
        }
        if let Some(g) = group_mute {
            self.model.groups[g].muted = !self.model.groups[g].muted;
            self.edited = true;
        }
        if let Some(a) = group_action {
            self.group_action(a, id);
        }
        if changed != mix {
            // Linked faders move by the same value, all at the same level.
            if changed.volume_db != mix.volume_db {
                let linked = mx::linked_mixes(&self.model.groups, id);
                for other in self.model.mixes.iter_mut().filter(|x| linked.contains(&x.id)) {
                    other.volume_db = changed.volume_db;
                }
            }
            self.model.mixes[m] = changed;
            self.edited = true;
        }
        action
    }

    fn group_action(&mut self, action: GroupAction, mix: Uuid) {
        match action {
            GroupAction::New(kind) => {
                let count = self.model.groups.iter().filter(|g| g.kind == kind).count() + 1;
                let name = if kind == GroupKind::Link { format!("Link {count}") } else { format!("Mute {count}") };
                self.model.groups.push(MixerGroup { id: Uuid::new_v4(), name, kind, members: vec![mix], muted: false });
            }
            GroupAction::Toggle(g) => self.toggle_member(g, mix),
            GroupAction::Delete(g) => {
                self.model.groups.remove(g);
            }
        }
        self.edited = true;
    }

    /// A mix into a group or out of it; joining a link, it takes the others' level.
    fn toggle_member(&mut self, g: usize, mix: Uuid) {
        let group = &mut self.model.groups[g];
        if group.members.contains(&mix) {
            group.members.retain(|m| *m != mix);
            return;
        }
        group.members.push(mix);
        if group.kind == GroupKind::Link {
            let other = group.members.iter().find(|m| **m != mix).copied();
            let db = other.and_then(|o| self.model.mixes.iter().find(|x| x.id == o)).map(|x| x.volume_db);
            if let (Some(db), Some(target)) = (db, self.model.mixes.iter_mut().find(|x| x.id == mix)) {
                target.volume_db = db;
            }
        }
        self.edited = true;
    }

    /// Mute groups or fader links: a row per group (name, delete), a column per mix.
    fn group_matrix(&mut self, ui: &mut egui::Ui, kind: GroupKind) {
        let names: Vec<(Uuid, String)> = self.model.mixes.iter().enumerate().map(|(i, m)| (m.id, self.model.mix_name(i))).collect();
        let mut toggle = None;
        let mut delete = None;
        let mut renamed = None;
        let cell = egui::vec2(60.0, 22.0);
        egui::Grid::new(("groups", kind == GroupKind::Mute)).spacing([4.0, 3.0]).show(ui, |ui| {
            ui.label("");
            ui.label("");
            for (_, name) in &names {
                ui.add_sized([cell.x, 18.0], egui::Label::new(egui::RichText::new(name).small().strong()).truncate());
            }
            ui.end_row();
            for (g, group) in self.model.groups.iter().enumerate().filter(|(_, g)| g.kind == kind) {
                let mut name = group.name.clone();
                if ui.add(egui::TextEdit::singleline(&mut name).desired_width(140.0).hint_text("Name")).changed() {
                    renamed = Some((g, name));
                }
                if ui.small_button(look::icon::MINUS).on_hover_text("Delete this group").clicked() {
                    delete = Some(g);
                }
                for (id, mix) in &names {
                    let on = group.members.contains(id);
                    let tip = if on { format!("{mix} is in {} – click: out", group.name) } else { format!("{mix} into {}", group.name) };
                    if widgets::matrix_cell(ui, on, None, false, cell).on_hover_text(tip).clicked() {
                        toggle = Some((g, *id));
                    }
                }
                ui.end_row();
            }
        });
        let new = if kind == GroupKind::Mute { "New mute group" } else { "New fader link" };
        if ui.add(egui::Button::new(format!("{}  {new}", look::icon::PLUS)).frame(false)).clicked() {
            let count = self.model.groups.iter().filter(|g| g.kind == kind).count() + 1;
            let name = if kind == GroupKind::Link { format!("Link {count}") } else { format!("Mute {count}") };
            self.model.groups.push(MixerGroup { id: Uuid::new_v4(), name, kind, members: Vec::new(), muted: false });
            self.edited = true;
        }
        if let Some((g, name)) = renamed {
            self.model.groups[g].name = name;
            self.edited = true;
        }
        if let Some((g, mix)) = toggle {
            self.toggle_member(g, mix);
        }
        if let Some(g) = delete {
            self.model.groups.remove(g);
            self.edited = true;
        }
    }

    /// "Post" / "Post 2": the post-fader chain (accent while it has effects). True: open it.
    fn post_button(&self, ui: &mut egui::Ui, key: &str, help: &str) -> bool {
        let count = self.model.mix_chains.get(key).map_or(0, |c| c.len());
        let text = if count == 0 { "Post".to_string() } else { format!("Post {count}") };
        let mut text = egui::RichText::new(text).small().strong();
        if count > 0 {
            text = text.color(widgets::accent(ui));
        }
        ui.add(egui::Button::new(text).frame(false)).on_hover_text(help).clicked()
    }

    /// New applications into a mix too, or not any more (not out of the last one).
    fn set_new_app_mix(&mut self, id: Uuid, on: bool) {
        let mut ids = self.model.new_app_mix_ids();
        if on {
            if !ids.contains(&id) {
                ids.push(id);
            }
        } else if ids.len() > 1 {
            ids.retain(|x| *x != id);
        }
        self.model.new_app_mixes = self.model.mixes.iter().map(|m| m.id).filter(|x| ids.contains(x)).collect();
        self.edited = true;
    }

    /// Everything else into a mix, or out of it (not out of the last one).
    fn set_plays_everything_else(&mut self, m: usize, on: bool) {
        let plays = |mix: &InputMix| mix.sources.iter().any(|s| matches!(s.kind, SourceKind::Others {}));
        if on && !plays(&self.model.mixes[m]) {
            self.model.mixes[m].sources.insert(0, MixSource::new(SourceKind::Others {}));
        } else if !on && plays(&self.model.mixes[m]) && self.model.everything_else_mixes().len() > 1 {
            self.model.mixes[m].sources.retain(|s| !matches!(s.kind, SourceKind::Others {}));
        }
        self.edited = true;
    }

    /// The outputs as strips: what plays there, their chain, mute, volume.
    fn outputs_group(&mut self, ui: &mut egui::Ui, height: f32) {
        let fill = ui.visuals().faint_bg_color.gamma_multiply(1.8);
        egui::Frame::new().fill(fill).corner_radius(8.0).inner_margin(6.0).show(ui, |ui| {
            ui.set_min_height(height);
            ui.vertical(|ui| {
                ui.label(egui::RichText::new(format!("{}  Outputs", look::icon::SPEAKER)).small().strong());
                ui.horizontal_top(|ui| {
                    ui.spacing_mut().item_spacing.x = 4.0;
                    for pair in 0..self.model.pair_count() {
                        self.output_strip(ui, pair, height - 24.0);
                    }
                });
            });
        });
    }

    fn output_strip(&mut self, ui: &mut egui::Ui, pair: usize, height: f32) {
        let accent = widgets::accent(ui);
        let label = self.model.pair_label(pair);
        let title = self.output_name(pair);
        let levels = Level {
            peak: [self.meters.get(2 * pair).copied().unwrap_or(0.0), self.meters.get(2 * pair + 1).copied().unwrap_or(0.0)],
            ..self.mixer.pair_levels.get(pair).cloned().unwrap_or_default()
        };
        let names: Vec<String> = (0..self.model.mixes.len()).map(|m| self.model.mix_name(m)).collect();
        let playing: Vec<bool> = self.model.mixes.iter().map(|m| m.output_pairs().contains(&(pair as i64))).collect();
        let mut toggle = None;
        let mut open_post = false;
        let mut release = false;
        let width_key = format!("pair:{pair}");
        let width = self.strip_width(&width_key, STRIP);
        let fill = if self.snapshot.prefs.color_by_pair {
            super::settings::pair_color(&self.snapshot.prefs, pair).gamma_multiply(0.22)
        } else {
            ui.visuals().extreme_bg_color.gamma_multiply(0.75)
        };
        let response = egui::Frame::new().fill(fill).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
            ui.set_width(width);
            ui.set_min_height(height - 12.0);
            ui.vertical_centered(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                ui.label(egui::RichText::new(look::icon::SPEAKER_HIFI).size(20.0));
                ui.label(egui::RichText::new(&label).small().strong()).on_hover_text(format!("Outputs {title}"));
                let what: Vec<&str> = names.iter().zip(&playing).filter(|(_, on)| **on).map(|(n, _)| n.as_str()).collect();
                let text = if what.is_empty() { "Nothing".to_string() } else { what.join(", ") };
                ui.menu_button(egui::RichText::new(text).small(), |ui| {
                    for (m, name) in names.iter().enumerate() {
                        let mut on = playing[m];
                        if ui.checkbox(&mut on, name).changed() {
                            toggle = Some((m, on));
                        }
                    }
                })
                .response
                .on_hover_text("What these outputs play: the mixes (through the outputs' effect chain)");
                if self.strip_fx_list(ui, &format!("pair:{pair}"), Some(pair), height) {
                    self.open(View::Chain(pair));
                }
                let volume = self.model.volumes[pair].clone();
                if self.safety_muted & (1 << pair.min(63)) != 0
                    && ui
                        .add(egui::Button::new(egui::RichText::new(format!("{}  Safety mute", look::icon::WARNING)).small().color(egui::Color32::WHITE)).fill(egui::Color32::from_rgb(255, 69, 58)))
                        .on_hover_text("Muted for safety: the level went far too high. Click to let these outputs play again.")
                        .clicked()
                {
                    release = true;
                }
                ui.horizontal(|ui| {
                    ui.add_space(12.0);
                    if widgets::letter_button(ui, "M", volume.muted, egui::Color32::from_rgb(255, 69, 58), "Mute these outputs") {
                        self.model.volumes[pair].muted = !volume.muted;
                        self.edited = true;
                    }
                    if self.post_button(ui, &format!("post:{pair}"), "Post-fader effects: after the volume, on what goes out (a meter, say)") {
                        open_post = true;
                    }
                });
                let gain = gain_for_level(volume.level);
                let mut db = if gain <= 0.0 { -60.0 } else { (20.0 * gain.log10()).max(-60.0) as f32 };
                let fader_height = self.fader_height(height);
                ui.add_space((ui.available_height() - fader_height - FOOTER - 14.0).max(0.0));
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 2.0;
                    ui.add_space(8.0);
                    let fader = widgets::fader(ui, &mut db, -60.0, 0.0, accent, fader_height, "Volume of the outputs (double-click: 0 dB; right-click: MIDI learn)");
                    self.midi_learn_menu(&fader, &format!("/masterchain/output/{}", pair + 1));
                    if fader.changed() {
                        self.model.volumes[pair].level = if db <= -60.0 { 0.0 } else { 10f64.powf(db as f64 / 20.0).sqrt() };
                        self.edited = true;
                    }
                    meters(ui, &levels, fader_height - 24.0, volume.muted);
                });
                level_text(ui, db, &levels, self.snapshot.prefs.show_loudness);
            });
        });
        self.width_handle(ui, response.response.rect, &width_key, STRIP);
        let safe_key = crate::model::Model::recall_safe_key(Some(pair), None);
        self.recall_safe_badge(ui, response.response.rect, &safe_key);
        let response = response.response.interact(egui::Sense::click());
        if response.clicked() {
            self.mixer.touched = Some(format!("pair:{pair}"));
        }
        response.context_menu(|ui| {
            self.recall_safe_toggle(ui, &safe_key, "Recall Safe: loading a scene leaves these outputs as they are (routing, volume, chain)");
            if ui.button("Effects…").clicked() {
                self.open(View::Chain(pair));
                ui.close();
            }
            if ui.button("Post-fader effects…").clicked() {
                open_post = true;
                ui.close();
            }
        });
        if open_post {
            self.open_key_chain(&format!("post:{pair}"));
        }
        if release {
            self.command("safety release");
        }
        if let Some((m, on)) = toggle {
            self.model.mixes[m].set_playing(pair as i64, on);
            self.edited = true;
        }
    }

    // MARK: Tab "Matrix"

    fn matrix_tab(&mut self, ui: &mut egui::Ui) {
        ui.set_max_width(980.0);
        ui.heading("Input routing");
        ui.label(
            egui::RichText::new(
                "Applications and inputs into the mixes. “New applications”: the mixes applications without a rule arrive in (several; \
                 the tray marks them). “Everything else”: what plays in no mix of its own – system sounds, applications without a strip.",
            )
            .small()
            .color(widgets::secondary(ui)),
        );
        self.input_matrix(ui);
        ui.separator();
        ui.horizontal(|ui| {
            ui.heading("Output routing");
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let text = if self.mixer.unlinked { "Link stereo pairs" } else { "Unlink stereo pairs" };
                if ui.button(format!("{}  {text}", look::icon::LINK)).clicked() {
                    self.mixer.unlinked = !self.mixer.unlinked;
                }
            });
        });
        ui.label(
            egui::RichText::new(
                "The mixes onto the outputs, through the outputs' chains, and into other mixes (nested). A click routes left and right \
                 together (as they are or swapped; again: off); with “Unlink stereo pairs”, only this point. ⇄ swaps a pair's left and right.",
            )
            .small()
            .color(widgets::secondary(ui)),
        );
        self.output_matrix(ui);
        ui.separator();
        ui.heading("Mute groups");
        ui.label(egui::RichText::new("Mixes in a mute group get its mute button in their strips: it mutes them all.").small().color(widgets::secondary(ui)));
        self.group_matrix(ui, GroupKind::Mute);
        ui.separator();
        ui.heading("Fader links");
        ui.label(egui::RichText::new("Linked mixes' faders move together, all at the same value.").small().color(widgets::secondary(ui)));
        self.group_matrix(ui, GroupKind::Link);
    }

    fn input_matrix(&mut self, ui: &mut egui::Ui) {
        let mixes: Vec<(Uuid, String)> = self.model.mixes.iter().enumerate().map(|(i, m)| (m.id, self.model.mix_name(i))).collect();
        let new_apps = self.model.new_app_mix_ids();
        let everything = self.model.everything_else_mixes();
        // Rows in a stable order: applications by name, input channels, pairs after their channels.
        let mut rows: Vec<SourceKind> = Vec::new();
        let mut apps: Vec<(String, String)> = self.running_apps();
        for mix in &self.model.mixes {
            for s in &mix.sources {
                if let SourceKind::App { bundle_id, name } = &s.kind {
                    if !apps.iter().any(|(id, _)| id == bundle_id) {
                        apps.push((bundle_id.clone(), name.clone()));
                    }
                }
            }
        }
        apps.sort_by_key(|a| a.1.to_lowercase());
        rows.extend(apps.into_iter().map(|(bundle_id, name)| SourceKind::App { bundle_id, name }));
        let channels = self.snapshot.capture_channels.len().max(self.model.device_inputs());
        let in_mix = |kind: &SourceKind| self.model.mixes.iter().any(|m| m.sources.iter().any(|s| s.kind.key() == kind.key()));
        for c in 0..channels {
            rows.push(SourceKind::Input { channel: c as i64 });
            if c % 2 == 1 {
                let pair = SourceKind::InputPair { first_channel: c as i64 - 1 };
                if in_mix(&pair) || true {
                    rows.push(pair);
                }
            }
        }
        let captured = self.model.captured_apps();
        let mut toggles: Vec<(usize, SourceKind, bool)> = Vec::new();
        let mut arrive = None;
        let mut else_toggle = None;
        let cell = egui::vec2(60.0, 22.0);
        egui::Grid::new("input-matrix").spacing([4.0, 3.0]).show(ui, |ui| {
            ui.label("");
            for (i, (id, name)) in mixes.iter().enumerate() {
                let tray = if new_apps.contains(id) { format!("{} ", look::icon::TRAY) } else { String::new() };
                ui.add_sized([cell.x, 18.0], egui::Label::new(egui::RichText::new(format!("{tray}{name}")).small().strong()).truncate()).on_hover_text(format!("Mix {}: {name}", i + 1));
            }
            ui.end_row();
            ui.label(egui::RichText::new(format!("{}  New applications", look::icon::TRAY)).italics().color(widgets::secondary(ui)));
            for (i, (id, name)) in mixes.iter().enumerate() {
                let on = new_apps.contains(id);
                let last = on && new_apps.len() == 1;
                let tip = if last { "New applications arrive in one mix at least – mark another mix first".to_string() } else if on { format!("New applications arrive in {name} – click: not any more") } else { format!("New applications arrive in {name} as well") };
                if widgets::matrix_cell(ui, on, None, last, cell).on_hover_text(tip).clicked() && !last {
                    arrive = Some((i, !on));
                }
            }
            ui.end_row();
            ui.label(egui::RichText::new(format!("{}  Everything else", look::icon::DESKTOP)).italics().color(widgets::secondary(ui)))
                .on_hover_text("Everything else: what plays in no mix of its own – system sounds and alerts, applications without a strip in any mix (not the ones a rule leaves out of MasterChain).");
            for (i, (id, name)) in mixes.iter().enumerate() {
                let on = everything.contains(id);
                let last = on && everything.len() == 1;
                let tip = if last { "Everything else plays in one mix at least – route it into another mix first".to_string() } else if on { format!("Everything else plays in {name} – click: out") } else { format!("Everything else (what plays in no mix of its own) into {name} as well") };
                if widgets::matrix_cell(ui, on, None, last, cell).on_hover_text(tip).clicked() && !last {
                    else_toggle = Some((i, !on));
                }
            }
            ui.end_row();
            for kind in &rows {
                let (name, icon, tip) = source_label(kind, &self.running_apps());
                let unassigned = matches!(kind, SourceKind::App { bundle_id, .. } if !captured.contains(bundle_id));
                let text = egui::RichText::new(format!("{icon}  {name}"));
                let text = if unassigned { text.color(egui::Color32::from_rgb(255, 159, 10)) } else { text };
                ui.label(text).on_hover_text(if unassigned { format!("{tip} – in no mix: it plays as Everything else") } else { tip });
                for (i, (_, mix_name)) in mixes.iter().enumerate() {
                    let on = self.model.mixes[i].sources.iter().any(|s| s.kind.key() == kind.key());
                    let tip = if on { format!("{name} plays in {mix_name} – click: out") } else { format!("{name} into {mix_name}") };
                    if widgets::matrix_cell(ui, on, None, false, cell).on_hover_text(tip).clicked() {
                        toggles.push((i, kind.clone(), !on));
                    }
                }
                ui.end_row();
            }
        });
        if let Some((i, on)) = arrive {
            let id = self.model.mixes[i].id;
            self.set_new_app_mix(id, on);
        }
        if let Some((i, on)) = else_toggle {
            self.set_plays_everything_else(i, on);
        }
        for (i, kind, on) in toggles {
            let mix = &mut self.model.mixes[i];
            if on {
                mix.add(MixSource::new(kind));
            } else {
                mix.sources.retain(|s| s.kind.key() != kind.key());
            }
            self.edited = true;
        }
    }

    fn output_matrix(&mut self, ui: &mut egui::Ui) {
        let pairs = self.model.pair_count();
        let count = self.model.mixes.len();
        let names: Vec<String> = (0..count).map(|m| self.model.mix_name(m)).collect();
        let linked = !self.mixer.unlinked;
        let cell = egui::vec2(26.0, 22.0);
        let mut set_pair: Option<(usize, usize, i64)> = None;
        let mut set_into: Option<(usize, usize, i64)> = None;
        // A single point of a channel beyond the first two: (mix, channel, output, on), and into
        // another mix: (mix, channel, target, its channel, on).
        let mut set_output: Option<(usize, usize, i64, bool)> = None;
        let mut set_target: Option<(usize, usize, usize, usize, bool)> = None;
        let widths: Vec<usize> = self.model.mixes.iter().map(|m| m.channels()).collect();
        let mut swap = None;
        egui::Grid::new("output-matrix").spacing([3.0, 3.0]).show(ui, |ui| {
            // Header: pairs (with ⇄), then the mixes to play into.
            ui.label("");
            for pair in 0..pairs {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 2.0;
                    ui.label(egui::RichText::new(self.model.pair_label(pair)).small().strong()).on_hover_text(format!("Outputs {}", self.output_name(pair)));
                    if ui.small_button("⇄").on_hover_text(format!("Swap left and right of {}", self.model.pair_label(pair))).clicked() {
                        swap = Some(pair);
                    }
                });
                ui.label("");
            }
            for (t, name) in names.iter().enumerate() {
                ui.add_sized([2.0 * cell.x + 3.0, 18.0], egui::Label::new(egui::RichText::new(format!("→ {name}")).small().strong()).truncate()).on_hover_text(format!("Into {name} (nested, after the fader)"));
                for _ in 1..widths[t] {
                    ui.label("");
                }
            }
            ui.end_row();
            ui.label("");
            for pair in 0..pairs {
                for side in ["L", "R"] {
                    let channel = 2 * pair + if side == "L" { 1 } else { 2 };
                    ui.add_sized([cell.x, 16.0], egui::Label::new(egui::RichText::new(channel.to_string()).small().weak()));
                }
            }
            for &width in &widths {
                for c in 0..width {
                    ui.add_sized([cell.x, 16.0], egui::Label::new(egui::RichText::new(InputMix::channel_name(c, width)).small().weak()));
                }
            }
            ui.end_row();
            for m in 0..count {
                for side in 0..widths[m] {
                    let mix = &self.model.mixes[m];
                    let side_name = InputMix::channel_name(side, widths[m]);
                    ui.label(egui::RichText::new(format!("{} {side_name}", names[m])).small());
                    if side >= 2 {
                        // Beyond left and right: single points.
                        for o in 0..2 * pairs {
                            let on = mix.outputs_of(side).contains(&(o as i64));
                            let tip = if on { format!("{} {side_name} plays on {} – click: off", names[m], o + 1) } else { format!("Play {} {side_name} on {}", names[m], o + 1) };
                            if widgets::matrix_cell(ui, on, None, false, cell).on_hover_text(tip).clicked() {
                                set_output = Some((m, side, o as i64, !on));
                            }
                        }
                        for t in 0..count {
                            let target = self.model.mixes[t].id;
                            let blocked = t == m || (mx::would_loop(&self.model.mixes, mix.id, target) && !mix.into_mixes.contains(&target));
                            let list = mix.targets(side, target, widths[t]);
                            for to in 0..widths[t] {
                                let on = list.contains(&to);
                                let r = widgets::matrix_cell(ui, on, None, blocked, cell);
                                let r = if t == m { r } else { r.on_hover_text(format!("{} {side_name} into {} {}", names[m], names[t], InputMix::channel_name(to, widths[t]))) };
                                if r.clicked() && !blocked {
                                    set_target = Some((m, side, t, to, !on));
                                }
                            }
                        }
                        ui.end_row();
                        continue;
                    }
                    for pair in 0..pairs {
                        let bits = mix.routes_on_pair(pair as i64);
                        for to in 0..2usize {
                            let bit = route_bit_for(side, to);
                            let on = bits & bit != 0;
                            let channel = 2 * pair + to + 1;
                            let tip = if on { format!("{} {side_name} plays on {channel} – click: off", names[m]) } else { format!("Play {} {side_name} on {channel}", names[m]) };
                            if widgets::matrix_cell(ui, on, None, false, cell).on_hover_text(tip).clicked() {
                                let new = if !linked {
                                    bits ^ bit
                                } else if bits != 0 {
                                    0
                                } else if side == to {
                                    route_bit::STRAIGHT
                                } else {
                                    route_bit::SWAPPED
                                };
                                set_pair = Some((m, pair, new));
                            }
                        }
                    }
                    for t in 0..count {
                        let target = self.model.mixes[t].id;
                        let blocked = t == m || (mx::would_loop(&self.model.mixes, mix.id, target) && !mix.into_mixes.contains(&target));
                        let bits = mx::routes_into(mix, target);
                        for to in 0..2usize {
                            let bit = route_bit_for(side, to);
                            let on = bits & bit != 0;
                            let tip = if t == m {
                                String::new()
                            } else if blocked {
                                format!("{} plays into {}: that would be a loop", names[t], names[m])
                            } else if on {
                                format!("{} {side_name} plays into {} – click: off", names[m], names[t])
                            } else {
                                format!("Play {} {side_name} into {}", names[m], names[t])
                            };
                            let r = widgets::matrix_cell(ui, on, None, blocked, cell);
                            let r = if tip.is_empty() { r } else { r.on_hover_text(tip) };
                            if r.clicked() && !blocked {
                                let new = if !linked {
                                    bits ^ bit
                                } else if bits != 0 {
                                    0
                                } else if side == to {
                                    route_bit::STRAIGHT
                                } else {
                                    route_bit::SWAPPED
                                };
                                set_into = Some((m, t, new));
                            }
                        }
                        // Its left and right onto the target's channels beyond the first two.
                        let list = mix.targets(side, target, widths[t]);
                        for to in 2..widths[t] {
                            let on = list.contains(&to);
                            let r = widgets::matrix_cell(ui, on, None, blocked, cell);
                            let r = if t == m { r } else { r.on_hover_text(format!("{} {side_name} into {} {}", names[m], names[t], InputMix::channel_name(to, widths[t]))) };
                            if r.clicked() && !blocked {
                                set_target = Some((m, side, t, to, !on));
                            }
                        }
                    }
                    ui.end_row();
                }
            }
        });
        if let Some((m, pair, bits)) = set_pair {
            self.model.mixes[m].set_routes(bits, pair as i64);
            self.edited = true;
        }
        if let Some((m, t, bits)) = set_into {
            let target = self.model.mixes[t].id;
            mx::set_routes_into(&mut self.model.mixes[m], target, bits);
            self.edited = true;
        }
        if let Some((m, channel, output, on)) = set_output {
            self.model.mixes[m].set_output(output, channel, on);
            self.edited = true;
        }
        if let Some((m, channel, t, to, on)) = set_target {
            let target = self.model.mixes[t].id;
            self.model.mixes[m].set_target(to, channel, target, widths[t], on);
            self.edited = true;
        }
        if let Some(pair) = swap {
            for mix in &mut self.model.mixes {
                let bits = mix.routes_on_pair(pair as i64);
                if bits != 0 {
                    let swapped = ((bits & route_bit::LEFT_TO_LEFT != 0) as i64 * route_bit::LEFT_TO_RIGHT)
                        | ((bits & route_bit::LEFT_TO_RIGHT != 0) as i64 * route_bit::LEFT_TO_LEFT)
                        | ((bits & route_bit::RIGHT_TO_LEFT != 0) as i64 * route_bit::RIGHT_TO_RIGHT)
                        | ((bits & route_bit::RIGHT_TO_RIGHT != 0) as i64 * route_bit::RIGHT_TO_LEFT);
                    mix.set_routes(swapped, pair as i64);
                }
            }
            self.edited = true;
        }
    }

    // MARK: Tab "Effects"

    /// The chain of the strip last touched in the Mixer tab.
    fn effects_tab(&mut self, ui: &mut egui::Ui) {
        let touched = self.mixer.touched.clone().filter(|t| t.starts_with("pair:") || self.chain_owner(t).is_some());
        match touched {
            None => {
                ui.add_space(40.0);
                ui.vertical_centered(|ui| ui.weak("Click a strip in the Mixer tab: its effect chain shows here."));
            }
            Some(t) if t.starts_with("pair:") => {
                let pair = t[5..].parse::<usize>().unwrap_or(0).min(self.model.pair_count().saturating_sub(1));
                let selected = self.chain_selection(pair);
                self.chain_body(ui, pair, selected);
            }
            Some(key) => {
                let k = self.chain_index(&key);
                let index = self.model.lend_mix_chain(&key);
                self.lent_mix = Some(k);
                let selected = self.chain_selection(index);
                self.chain_body(ui, index, selected);
                self.lent_mix = None;
                self.model.return_mix_chain();
            }
        }
    }

    // MARK: Tab "Graph"

    fn graph_tab(&mut self, ui: &mut egui::Ui) {
        ui.label(
            egui::RichText::new(
                "Drag a source onto a mix to move it there (Ctrl: add it there too), a mix onto outputs to play it there. Dragged onto \
                 each other once more, two connected nodes come apart. Right-click a node for more, double-click it for its effects.",
            )
            .small()
            .color(widgets::secondary(ui)),
        );
        #[derive(Clone, Copy, PartialEq)]
        enum Node {
            Source(usize, usize),
            Mix(usize),
            Output(usize),
        }
        let running = self.running_apps();
        // Sources: each once (its first strip), with the mixes it is in.
        let mut sources: Vec<(String, usize, usize)> = Vec::new();
        for (m, mix) in self.model.mixes.iter().enumerate() {
            for (s, source) in mix.sources.iter().enumerate() {
                if matches!(source.kind, SourceKind::Others {}) {
                    continue;
                }
                let key = source.kind.key();
                if !sources.iter().any(|(k, _, _)| *k == key) {
                    sources.push((key, m, s));
                }
            }
        }
        let node_size = egui::vec2(170.0, 46.0);
        let mut rects: Vec<(Node, egui::Rect)> = Vec::new();
        let mut drop: Option<(Node, Node, bool)> = None;
        let mut open: Option<Node> = None;
        let copy = ui.input(|i| i.modifiers.command || i.modifiers.alt);
        egui::ScrollArea::both().auto_shrink([false, false]).show(ui, |ui| {
            ui.horizontal_top(|ui| {
                ui.spacing_mut().item_spacing.x = 90.0;
                let mut column = |ui: &mut egui::Ui, title: &str, nodes: Vec<(Node, String, String, String)>, rects: &mut Vec<(Node, egui::Rect)>| {
                    ui.vertical(|ui| {
                        ui.spacing_mut().item_spacing.y = 10.0;
                        ui.label(egui::RichText::new(title).strong());
                        if nodes.is_empty() {
                            ui.weak("Nothing plays");
                        }
                        for (node, icon, name, subtitle) in nodes {
                            let (rect, response) = ui.allocate_exact_size(node_size, egui::Sense::click_and_drag());
                            let hovered_drop = response.dnd_hover_payload::<NodePayload>().is_some();
                            let fill = if hovered_drop { widgets::accent(ui).gamma_multiply(0.35) } else { ui.visuals().extreme_bg_color };
                            ui.painter().rect_filled(rect, 8.0, fill);
                            ui.painter().rect_filled(egui::Rect::from_min_size(rect.min, egui::vec2(4.0, rect.height())), 2.0, widgets::accent(ui));
                            ui.painter().text(rect.left_center() + egui::vec2(18.0, 0.0), egui::Align2::CENTER_CENTER, &icon, egui::FontId::proportional(20.0), ui.visuals().text_color());
                            ui.painter().text(rect.left_top() + egui::vec2(36.0, 8.0), egui::Align2::LEFT_TOP, &name, egui::FontId::proportional(13.0), ui.visuals().strong_text_color());
                            ui.painter().text(rect.left_top() + egui::vec2(36.0, 26.0), egui::Align2::LEFT_TOP, &subtitle, egui::FontId::proportional(11.0), widgets::secondary(ui));
                            response.dnd_set_drag_payload(NodePayload(encode(node)));
                            if let Some(payload) = response.dnd_release_payload::<NodePayload>() {
                                drop = Some((decode(payload.0), node, copy));
                            }
                            if response.double_clicked() {
                                open = Some(node);
                            }
                            rects.push((node, rect));
                        }
                    });
                };
                fn encode(node: Node) -> (u8, usize, usize) {
                    match node {
                        Node::Source(m, s) => (0, m, s),
                        Node::Mix(m) => (1, m, 0),
                        Node::Output(p) => (2, p, 0),
                    }
                }
                fn decode(v: (u8, usize, usize)) -> Node {
                    match v.0 {
                        0 => Node::Source(v.1, v.2),
                        1 => Node::Mix(v.1),
                        _ => Node::Output(v.1),
                    }
                }
                let source_nodes = sources
                    .iter()
                    .map(|(_, m, s)| {
                        let source = &self.model.mixes[*m].sources[*s];
                        let (name, icon, _) = source_label(&source.kind, &running);
                        let fx = self.model.mix_chains.get(&source.chain_key()).map_or(0, |c| c.len());
                        (Node::Source(*m, *s), icon.to_string(), name, fx_text(fx))
                    })
                    .collect();
                column(ui, "Sources", source_nodes, &mut rects);
                let mix_nodes = (0..self.model.mixes.len())
                    .map(|m| {
                        let fx = self.model.mix_chains.get(&self.model.mixes[m].chain_key()).map_or(0, |c| c.len());
                        (Node::Mix(m), look::icon::SLIDERS.to_string(), self.model.mix_name(m), fx_text(fx))
                    })
                    .collect();
                column(ui, "Mixes", mix_nodes, &mut rects);
                let output_nodes = (0..self.model.pair_count())
                    .map(|p| (Node::Output(p), look::icon::SPEAKER_HIFI.to_string(), self.model.pair_label(p), fx_text(self.model.chains[p].len())))
                    .collect();
                column(ui, "Outputs", output_nodes, &mut rects);
            });
            // The connections: sources → mixes, mixes → mixes, mixes → outputs.
            let painter = ui.painter();
            let find = |node: Node| rects.iter().find(|(n, _)| *n == node).map(|(_, r)| *r);
            let curve = |from: egui::Rect, to: egui::Rect, color: egui::Color32| {
                let (a, b) = (from.right_center(), to.left_center());
                let dx = ((b.x - a.x) * 0.5).max(30.0);
                let shape = egui::epaint::CubicBezierShape::from_points_stroke([a, a + egui::vec2(dx, 0.0), b - egui::vec2(dx, 0.0), b], false, egui::Color32::TRANSPARENT, egui::Stroke::new(2.0, color));
                painter.add(shape);
            };
            let accent = widgets::accent(ui);
            for (key, _, _) in &sources {
                for (m, mix) in self.model.mixes.iter().enumerate() {
                    if mix.sources.iter().any(|s| s.kind.key() == *key) {
                        let first = sources.iter().find(|(k, _, _)| k == key).map(|(_, a, b)| Node::Source(*a, *b));
                        if let (Some(f), Some(t)) = (first.and_then(find), find(Node::Mix(m))) {
                            curve(f, t, accent.gamma_multiply(0.8));
                        }
                    }
                }
            }
            for (m, mix) in self.model.mixes.iter().enumerate() {
                for pair in &mix.output_pairs() {
                    if let (Some(f), Some(t)) = (find(Node::Mix(m)), find(Node::Output(*pair as usize))) {
                        curve(f, t, egui::Color32::from_rgb(48, 209, 88).gamma_multiply(0.8));
                    }
                }
                for target in &mix.into_mixes {
                    if let Some(t) = self.model.mixes.iter().position(|x| x.id == *target) {
                        if let (Some(f), Some(to)) = (find(Node::Mix(m)), find(Node::Mix(t))) {
                            let (a, b) = (f.center_bottom(), to.center_top());
                            painter.line_segment([a, b], egui::Stroke::new(2.0, egui::Color32::from_rgb(255, 159, 10)));
                        }
                    }
                }
            }
        });
        // Double-click: its chain.
        match open {
            Some(Node::Output(p)) => self.open(View::Chain(p)),
            Some(Node::Mix(m)) => {
                let key = self.model.mixes[m].chain_key();
                self.open_key_chain(&key);
            }
            Some(Node::Source(m, s)) => {
                let key = self.model.mixes[m].sources[s].chain_key();
                self.open_key_chain(&key);
            }
            None => {}
        }
        // A drop: source onto mix (move or copy; again: out), mix onto output (on/off), output onto mix.
        if let Some((from, to, copy)) = drop {
            match (from, to) {
                (Node::Source(m, s), Node::Mix(t)) => {
                    let source = self.model.mixes[m].sources[s].clone();
                    let target = self.model.mixes[t].id;
                    if self.model.mixes[t].sources.iter().any(|x| x.kind.key() == source.kind.key()) {
                        self.model.mixes[t].sources.retain(|x| x.kind.key() != source.kind.key());
                    } else if copy {
                        self.model.mixes[t].add(MixSource::new(source.kind));
                    } else {
                        let from_id = self.model.mixes[m].id;
                        self.model.mixes = mx::moving_source(&self.model.mixes, source.id, from_id, target);
                    }
                }
                (Node::Mix(m), Node::Output(p)) | (Node::Output(p), Node::Mix(m)) => {
                    let on = !self.model.mixes[m].output_pairs().contains(&(p as i64));
                    self.model.mixes[m].set_playing(p as i64, on);
                }
                (Node::Mix(m), Node::Mix(t)) if m != t => {
                    let target = self.model.mixes[t].id;
                    let on = self.model.mixes[m].into_mixes.contains(&target);
                    if on || !mx::would_loop(&self.model.mixes, self.model.mixes[m].id, target) {
                        mx::set_routes_into(&mut self.model.mixes[m], target, if on { 0 } else { route_bit::STRAIGHT });
                    }
                }
                _ => return,
            }
            self.model.ensure_everything_else();
            self.edited = true;
        }
    }

    /// The applications playing now: (ID as the mixes know it, name).
    fn running_apps(&self) -> Vec<(String, String)> {
        let mut apps: Vec<(String, String)> = Vec::new();
        for stream in &self.streams {
            let p = &stream.properties;
            if ["application.name", "node.name"].iter().any(|k| p.get(*k).is_some_and(|v| v.contains("MasterChain"))) {
                continue;
            }
            let Some(id) = crate::pipewire::app_id(p) else { continue };
            let name = p.get("application.name").cloned().unwrap_or_else(|| id.clone());
            if !apps.iter().any(|(i, _)| *i == id) {
                apps.push((id, name));
            }
        }
        apps
    }
}

#[derive(Clone, Copy)]
struct NodePayload((u8, usize, usize));

/// The route bit for a mix side (0 left, 1 right) onto a side (0 left, 1 right).
fn route_bit_for(from: usize, to: usize) -> i64 {
    match (from, to) {
        (0, 0) => route_bit::LEFT_TO_LEFT,
        (0, _) => route_bit::LEFT_TO_RIGHT,
        (_, 0) => route_bit::RIGHT_TO_LEFT,
        _ => route_bit::RIGHT_TO_RIGHT,
    }
}

fn fx_text(count: usize) -> String {
    match count {
        0 => "No effects".into(),
        1 => "1 FX".into(),
        n => format!("{n} FX"),
    }
}

/// A strip's levels: peaks (held), RMS, loudness (momentary, short-term LUFS).
#[derive(Clone, Debug, Default, serde::Deserialize)]
struct Level {
    peak: [f32; 2],
    rms: [f32; 2],
    lufs: [f32; 2],
}

/// Two level meters (left, right: the peak bar, the RMS inside it), then the loudness meter.
fn meters(ui: &mut egui::Ui, levels: &Level, height: f32, muted: bool) {
    let position = |level: f32| (level.max(1e-6).log10() * 20.0 / 60.0 + 1.0).clamp(0.0, 1.0);
    for side in 0..2 {
        let (level, rms) = (levels.peak[side], levels.rms[side]);
        let (rect, response) = ui.allocate_exact_size(egui::vec2(6.0, height), egui::Sense::hover());
        ui.painter().rect_filled(rect, 2.0, ui.visuals().extreme_bg_color);
        let top = rect.bottom() - rect.height() * position(level);
        let color = if muted {
            ui.visuals().weak_text_color()
        } else if level >= 1.0 {
            egui::Color32::from_rgb(255, 69, 58)
        } else if level >= 0.5 {
            egui::Color32::from_rgb(255, 214, 10)
        } else {
            egui::Color32::from_rgb(48, 209, 88)
        };
        ui.painter().rect_filled(egui::Rect::from_min_max(egui::pos2(rect.left(), top), rect.right_bottom()), 2.0, color.gamma_multiply(0.55));
        let rms_top = rect.bottom() - rect.height() * position(rms);
        ui.painter().rect_filled(egui::Rect::from_min_max(egui::pos2(rect.left(), rms_top), rect.right_bottom()), 2.0, color);
        let db = |v: f32| if v <= 1e-6 { "−∞".to_string() } else { format!("{:.1}", 20.0 * v.log10()) };
        response.on_hover_text(format!("{}: peak {} dBFS, RMS {} dBFS", if side == 0 { "Left" } else { "Right" }, db(level), db(rms)));
    }
    ui.add_space(1.0);
    widgets::loudness_meter(ui, levels.lufs[0], levels.lufs[1], height);
}

/// The level set (dB) and the loudness that comes out (short-term LUFS).
fn level_text(ui: &mut egui::Ui, db: f32, levels: &Level, loudness: bool) {
    ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small().monospace());
    if !loudness {
        return;
    }
    let lufs = levels.lufs[1];
    let text = if lufs <= -69.0 { "– LUFS".to_string() } else { format!("{lufs:.1} LUFS") };
    ui.label(egui::RichText::new(text).small().monospace().color(widgets::secondary(ui)))
        .on_hover_text("Loudness of what comes out (EBU R 128, short-term 3 s)");
}

pub(super) fn source_label(kind: &SourceKind, running: &[(String, String)]) -> (String, &'static str, String) {
    match kind {
        SourceKind::App { bundle_id, name } => {
            let on = running.is_empty() || running.iter().any(|(id, _)| id == bundle_id);
            (name.clone(), look::icon::APP, if on { bundle_id.clone() } else { format!("{bundle_id} – not running") })
        }
        SourceKind::Input { channel } => (format!("Input {}", channel + 1), look::icon::MIC, "Input of the interface (mono)".into()),
        SourceKind::InputPair { first_channel } => (format!("Input {} + {}", first_channel + 1, first_channel + 2), look::icon::MIC, "Inputs of the interface (stereo)".into()),
        SourceKind::Device { name, .. } => (name.clone(), look::icon::SPEAKER, "Whatever plays to this audio device".into()),
        SourceKind::Others {} => ("Everything else".into(), look::icon::DESKTOP, "What plays in no mix of its own".into()),
    }
}

fn outputs_text(mix: &InputMix, labels: &[String], others: &[(Uuid, String, bool)]) -> String {
    let mut parts: Vec<String> = mix.output_pairs().iter().filter_map(|p| labels.get(*p as usize).cloned()).collect();
    parts.extend(others.iter().filter(|(id, _, _)| mix.into_mixes.contains(id)).map(|(_, name, _)| format!("→ {name}")));
    if parts.is_empty() {
        "No outputs".into()
    } else {
        parts.join(", ")
    }
}

impl super::App {
    /// REAPER: the mixes as tracks (a track template or a project), and tracks as mixes.
    fn reaper_menu(&mut self, ui: &mut egui::Ui) {
        if self.mixer.reaper_path.is_empty() {
            self.mixer.reaper_path = dirs::home_dir().unwrap_or_default().join("MasterChain mixer.RTrackTemplate").to_string_lossy().into();
        }
        ui.add(egui::TextEdit::singleline(&mut self.mixer.reaper_path).hint_text("File (.RTrackTemplate or .rpp)").desired_width(300.0));
        let path = self.mixer.reaper_path.trim().to_string();
        ui.checkbox(&mut self.mixer.reaper_project, "Export as a project (.rpp)");
        ui.horizontal(|ui| {
            if ui.button("Export").on_hover_text("Each mix a folder track with its sources, chains (JSFX, CLAP) and outputs").clicked() {
                let command = format!("export-mixer {path}{}", if self.mixer.reaper_project { " project" } else { "" });
                self.error = Some(self.client.request(&command).unwrap_or_else(|e| e));
                ui.close();
            }
            if ui.add_enabled(std::path::Path::new(&path).exists(), egui::Button::new("Import")).on_hover_text("Adds the tracks as mixes beside the ones there are").clicked() {
                self.error = Some(self.client.request(&format!("import-mixer {path}")).unwrap_or_else(|e| e));
                self.revision = 0;
                ui.close();
            }
        });
    }
}

impl super::App {
    /// The faders' height in a mixer this high: the usual one plus what was dragged, never more
    /// than fits.
    fn fader_height(&self, height: f32) -> f32 {
        ((height - 330.0).clamp(110.0, 460.0) + self.snapshot.prefs.fader_extra).clamp(70.0, (height - 300.0).max(70.0))
    }

    fn strip_width(&self, key: &str, usual: f32) -> f32 {
        self.snapshot.prefs.strip_widths.get(key).copied().unwrap_or(usual)
    }

    /// The strip's right edge: drag it to change its width, double-click for the usual one.
    fn width_handle(&mut self, ui: &egui::Ui, rect: egui::Rect, key: &str, usual: f32) {
        let edge = egui::Rect::from_x_y_ranges(rect.right() - 3.0..=rect.right() + 3.0, rect.y_range());
        let handle = ui
            .interact(edge, ui.make_persistent_id(("strip-width", key)), egui::Sense::click_and_drag())
            .on_hover_cursor(egui::CursorIcon::ResizeHorizontal)
            .on_hover_text("Drag to change the strip's width; double-click for its usual width");
        if handle.double_clicked() {
            self.set_prefs(|p| {
                p.strip_widths.remove(key);
            });
        } else if handle.dragged() {
            let width = (self.strip_width(key, usual) + handle.drag_delta().x).clamp(70.0, 260.0);
            self.snapshot.prefs.strip_widths.insert(key.to_string(), width);
        }
        if handle.drag_stopped() {
            self.push_prefs();
        }
    }
}

impl super::App {
    /// The applications' streams playing now: process, what plays, where it goes.
    fn process_rows(&self) -> Vec<[String; 5]> {
        let mut rows = Vec::new();
        for stream in &self.streams {
            let p = &stream.properties;
            let get = |k: &str| p.get(k).cloned().unwrap_or_default();
            let id = crate::pipewire::app_id(p);
            let mixes: Vec<String> = match &id {
                Some(id) => self
                    .model
                    .mixes
                    .iter()
                    .enumerate()
                    .filter(|(_, m)| m.sources.iter().any(|s| matches!(&s.kind, SourceKind::App { bundle_id, .. } if bundle_id == id)))
                    .map(|(i, _)| self.model.mix_name(i))
                    .collect(),
                None => Vec::new(),
            };
            let mixes = if mixes.is_empty() { "Everything else".to_string() } else { mixes.join(", ") };
            let name = p.get("application.name").cloned().or(id).unwrap_or_else(|| format!("Stream {}", stream.id));
            rows.push([name, get("application.process.binary"), get("application.process.id"), get("media.name"), mixes]);
        }
        rows.sort();
        rows
    }

    fn processes_window(&mut self, ui: &mut egui::Ui) {
        if !self.mixer.processes {
            return;
        }
        let rows = self.process_rows();
        let mut open = true;
        egui::Window::new("Audio processes").open(&mut open).default_width(620.0).collapsible(false).show(ui.ctx(), |ui| {
            ui.label(egui::RichText::new("The applications' playback streams now (PipeWire), and the mixes they play in.").small().color(widgets::secondary(ui)));
            if rows.is_empty() {
                ui.weak("Nothing plays now.");
            }
            egui::ScrollArea::vertical().max_height(360.0).show(ui, |ui| {
                egui::Grid::new("processes").striped(true).spacing([12.0, 4.0]).show(ui, |ui| {
                    for title in ["Application", "Process", "PID", "Playing", "Mixes"] {
                        ui.strong(title);
                    }
                    ui.end_row();
                    for row in &rows {
                        for cell in row {
                            ui.add(egui::Label::new(cell.as_str()).truncate());
                        }
                        ui.end_row();
                    }
                });
            });
            if ui.button("Copy as text").clicked() {
                let text: Vec<String> = rows.iter().map(|r| r.join("\t")).collect();
                ui.ctx().copy_text(format!("Application\tProcess\tPID\tPlaying\tMixes\n{}", text.join("\n")));
            }
        });
        self.mixer.processes = open;
    }
}

impl super::App {
    fn recall_safe_toggle(&mut self, ui: &mut egui::Ui, key: &str, help: &str) {
        let mut on = self.model.recall_safe.contains(key);
        if ui.checkbox(&mut on, "Recall Safe").on_hover_text(help).changed() {
            if on {
                self.model.recall_safe.insert(key.to_string());
            } else {
                self.model.recall_safe.remove(key);
            }
            self.edited = true;
        }
        ui.separator();
    }

    /// "SAFE" in the strip's top right corner while it is Recall Safe (click: off).
    fn recall_safe_badge(&mut self, ui: &mut egui::Ui, rect: egui::Rect, key: &str) {
        if !self.model.recall_safe.contains(key) {
            return;
        }
        let badge = egui::Rect::from_min_size(rect.right_top() + egui::vec2(-34.0, 3.0), egui::vec2(31.0, 13.0));
        let color = egui::Color32::from_rgb(255, 159, 10);
        ui.painter().rect_filled(badge, 3.0, color.gamma_multiply(0.25));
        ui.painter().text(badge.center(), egui::Align2::CENTER_CENTER, "SAFE", egui::FontId::proportional(8.5), color);
        let response = ui.interact(badge, ui.make_persistent_id(("recall-safe", key)), egui::Sense::click()).on_hover_text("Recall Safe: loading a scene leaves this as it is (click: off)");
        if response.clicked() {
            self.model.recall_safe.remove(key);
            self.edited = true;
        }
    }
}

impl super::App {
    /// The OSC address of a mixer track (as the Mac numbers them: each mix, then its sources).
    fn track_address(&self, mix: Uuid, source: Option<Uuid>) -> String {
        let mixer = masterchain_core::reaper::Mixer { mixes: self.model.mixes.clone(), ..Default::default() };
        let n = masterchain_core::control::tracks(&mixer).iter().position(|t| t.mix == mix && t.source == source).map_or(0, |i| i + 1);
        format!("/track/{n}")
    }

    /// Right-click on a fader: the next MIDI control moved drives it (or its mute).
    fn midi_learn_menu(&mut self, fader: &egui::Response, remote: &str) {
        let mut request = None;
        fader.context_menu(|ui| {
            if ui.button("MIDI Learn").on_hover_text("The next MIDI control moved drives this fader (MIDI goes on)").clicked() {
                request = Some(format!("remote midi learn {remote}/volume"));
                ui.close();
            }
            if ui.button("MIDI Learn for mute").on_hover_text("The next MIDI button pressed mutes this (and again: unmutes)").clicked() {
                request = Some(format!("remote midi learn {remote}/mute/toggle"));
                ui.close();
            }
            if ui.button("Forget MIDI controls").clicked() {
                let _ = self.client.request(&format!("remote midi forget {remote}/volume"));
                request = Some(format!("remote midi forget {remote}/mute/toggle"));
                ui.close();
            }
        });
        if let Some(command) = request {
            self.error = Some(self.client.request(&command).unwrap_or_else(|e| e)).filter(|m| !m.is_empty());
        }
    }
}

// MARK: Multichannel strips, marking

impl super::App {
    /// A multichannel source's channels: a strip each, with its own chain, the mix channel it
    /// plays on, its level and mute (linked as the source says).
    fn channel_strips(&mut self, ui: &mut egui::Ui, m: usize, s: usize, height: f32) {
        let accent = widgets::accent(ui);
        let mix_id = self.model.mixes[m].id;
        let channels = self.model.mixes[m].channels();
        let source = self.model.mixes[m].sources[s].clone();
        let mut changed = source.clone();
        let mut open: Option<String> = None;
        let mut moved: Option<(String, f64, Option<bool>)> = None;
        for k in 0..source.strips() {
            let key = source.strip_key(k);
            let mark = format!("strip:{mix_id}:{}:{k}", source.id);
            let marked = self.mixer.marked.contains(&mark);
            self.mixer.strip_order.push(mark.clone());
            let mut levels = self.mixer.source_levels.get(&key).cloned().unwrap_or_default();
            if !self.snapshot.prefs.source_meter_detail {
                levels.rms = [0.0; 2];
                levels.lufs = [-999.0; 2];
            }
            let muted = source.muted || source.muted_strips.contains(&k);
            let stroke = if marked { egui::Stroke::new(2.0, accent) } else { egui::Stroke::NONE };
            let width = self.strip_width(&key, STRIP * 0.8);
            let frame = egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.5)).stroke(stroke).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
                ui.set_width(width);
                ui.set_min_height(height - 12.0);
                ui.vertical_centered(|ui| {
                    ui.spacing_mut().item_spacing.y = 4.0;
                    ui.label(egui::RichText::new(format!("Ch {}", k + 1)).small().strong()).on_hover_text("A channel of the source above (click: mark it; Ctrl/Shift: more)");
                    // The mix channel it plays on.
                    let target = source.strip_target(k).min(channels.max(source.strips()) - 1);
                    egui::ComboBox::from_id_salt(("strip-target", source.id, mix_id, k))
                        .width(width - 10.0)
                        .selected_text(egui::RichText::new(format!("→ {}", InputMix::channel_name(target, channels))).small())
                        .show_ui(ui, |ui| {
                            for c in 0..channels.max(source.strips()) {
                                if ui.selectable_label(c == target, InputMix::channel_name(c, channels)).clicked() {
                                    changed.set_strip_target(k, c);
                                }
                            }
                        })
                        .response
                        .on_hover_text("The channel of the mix it plays on");
                    if self.strip_fx_list(ui, &key, None, height) {
                        open = Some(key.clone());
                    }
                    ui.horizontal(|ui| {
                        ui.add_space(4.0);
                        if widgets::letter_button(ui, "M", source.muted_strips.contains(&k), egui::Color32::from_rgb(255, 69, 58), "Mute this channel") {
                            let mute = !source.muted_strips.contains(&k);
                            changed.set_strip_muted(k, mute);
                            moved = Some((mark.clone(), 0.0, Some(mute)));
                        }
                    });
                    let mut db = source.strip_gain_db(k) as f32;
                    if self.fader_with_meters(ui, &mut db, levels, muted, accent, height, "Level of this channel (after the source's own; double-click: 0 dB)", "") {
                        changed.set_strip_gain_db(k, db as f64);
                        moved = Some((mark.clone(), db as f64 - source.strip_gain_db(k), None));
                    }
                });
            });
            self.width_handle(ui, frame.response.rect, &key, STRIP * 0.8);
            let response = frame.response.interact(egui::Sense::click());
            if response.clicked() {
                self.mixer.touched = Some(key.clone());
                let modifiers = ui.input(|i| i.modifiers);
                self.mark(&mark, modifiers);
            }
        }
        if let Some(key) = open {
            self.open_key_chain(&key);
        }
        if changed != source {
            self.model.mixes[m].sources[s] = changed;
            if let Some((mark, delta, mute)) = moved.filter(|(mark, ..)| self.mixer.marked.contains(mark) && self.mixer.marked.len() > 1) {
                self.follow_marked(&mark, |other| {
                    other.gain_db = (other.gain_db + delta).clamp(-60.0, 12.0);
                    if let Some(mute) = mute {
                        other.muted = mute;
                    }
                }, |other, k| {
                    other.set_strip_gain_db(k, (other.strip_gain_db(k) + delta).clamp(-60.0, 12.0));
                    if let Some(mute) = mute {
                        other.set_strip_muted(k, mute);
                    }
                });
            }
            self.edited = true;
        }
    }

    /// Marks a strip: alone (click), one more or less (Ctrl), or all from the one marked last (Shift).
    fn mark(&mut self, mark: &str, modifiers: egui::Modifiers) {
        let ui = &mut self.mixer;
        if modifiers.shift {
            let order = &ui.shown_order;
            if let (Some(a), Some(b)) = (ui.mark_anchor.as_ref().and_then(|a| order.iter().position(|x| x == a)), order.iter().position(|x| x == mark)) {
                let (from, to) = (a.min(b), a.max(b));
                ui.marked.extend(order[from..=to].iter().cloned());
                return;
            }
        }
        if modifiers.command {
            if !ui.marked.remove(mark) {
                ui.marked.insert(mark.to_string());
            }
        } else if ui.marked.len() == 1 && ui.marked.contains(mark) {
            // Clicked again: unmarked.
            ui.marked.clear();
        } else {
            ui.marked.clear();
            ui.marked.insert(mark.to_string());
        }
        ui.mark_anchor = Some(mark.to_string());
    }

    /// Applies a change to the other marked strips: whole sources (`source`) and channels of
    /// sources (`strip`).
    fn follow_marked(&mut self, except: &str, source: impl Fn(&mut MixSource), strip: impl Fn(&mut MixSource, usize)) {
        for mark in self.mixer.marked.clone() {
            if mark == except {
                continue;
            }
            let parts: Vec<&str> = mark.split(':').collect();
            let (Some(mix), Some(id)) = (parts.get(1).and_then(|p| p.parse::<Uuid>().ok()), parts.get(2).and_then(|p| p.parse::<Uuid>().ok())) else { continue };
            let Some(target) = self.model.mixes.iter_mut().find(|m| m.id == mix).and_then(|m| m.sources.iter_mut().find(|x| x.id == id)) else { continue };
            match (parts[0], parts.get(3).and_then(|k| k.parse::<usize>().ok())) {
                ("src", _) => source(target),
                ("strip", Some(k)) => strip(target, k),
                _ => {}
            }
        }
    }
}
