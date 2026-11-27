//! The FX window, rack and effect views.

use super::*;

impl App {
    /// Like REAPER's FX chain window: the effects on the left, the selected one on the right.
    pub(super) fn chain_view(&mut self, ui: &mut egui::Ui, pair: usize) {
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

    pub(super) fn rack(&mut self, ui: &mut egui::Ui, pair: usize) {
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
    pub(super) fn effect_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, in_rack: bool) {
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

    /// A JSFX or LV2 effect: its graphics (JSFX) or its controls.
    pub(super) fn plugin_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, fill: bool) {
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
