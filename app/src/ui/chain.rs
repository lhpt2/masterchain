//! The FX window, rack and effect views.

use super::*;

impl App {
    /// The effects window, laid out like the Mac's: a heading with the outputs, then the
    /// output's fader, its chain and the selected effect.
    pub(super) fn chain_view(&mut self, ui: &mut egui::Ui, pair: usize) {
        // Keep a valid selection: the chosen effect, else the first one.
        let chain = &self.model.chains[pair];
        let selected = self.selected.get(&pair).copied().filter(|id| chain.iter().any(|s| s.id == *id)).or(chain.first().map(|s| s.id));
        match selected {
            Some(id) => self.selected.insert(pair, id),
            None => self.selected.remove(&pair),
        };
        let appearance = self.snapshot.appearance;
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &appearance);
            theme::panel(ui, &appearance, |ui| {
                ui.set_width(ui.available_width());
                ui.horizontal(|ui| {
                    ui.label(egui::RichText::new(look::icon::SPEAKER_HIFI).size(22.0));
                    ui.vertical(|ui| {
                        ui.spacing_mut().item_spacing.y = 0.0;
                        ui.label(egui::RichText::new("Effect chain of an output pair").small().color(widgets::secondary(ui)));
                        ui.heading(format!("Outputs {}", self.model.pair_label(pair)));
                    });
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        for p in (0..self.model.pair_count()).rev() {
                            if ui.selectable_label(p == pair, self.model.pair_label(p)).on_hover_text("This output's effects").clicked() && p != pair {
                                self.open(View::Chain(p));
                            }
                        }
                    });
                });
            });
            ui.add_space(6.0);
            let height = ui.available_height();
            ui.horizontal_top(|ui| {
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(60.0);
                    ui.set_height(height - 16.0);
                    ui.vertical_centered(|ui| self.owner_fader(ui, pair, height - 120.0));
                });
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(240.0);
                    ui.set_height(height - 16.0);
                    ui.vertical(|ui| self.chain_sidebar(ui, pair, selected));
                });
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(ui.available_width());
                    ui.set_height(height - 16.0);
                    ui.vertical(|ui| self.effect_detail(ui, pair, selected));
                });
            });
        });
    }

    /// The output's own fader in dB (as on the Mac: beside its chain), mute, its level.
    fn owner_fader(&mut self, ui: &mut egui::Ui, pair: usize, height: f32) {
        let accent = widgets::accent(ui);
        let volume = &mut self.model.volumes[pair];
        let gain = gain_for_level(volume.level);
        let mut db = if gain <= 0.0 { -60.0 } else { (20.0 * gain.log10()).max(-60.0) };
        if widgets::fader(ui, &mut db, -60.0, 0.0, accent, height.max(100.0), "Volume of this output.").changed() {
            volume.level = if db <= -60.0 { 0.0 } else { 10f64.powf(db as f64 / 20.0).sqrt() };
            self.edited = true;
        }
        if widgets::letter_button(ui, "M", volume.muted, egui::Color32::from_rgb(255, 159, 10), "Mute") {
            volume.muted = !volume.muted;
            self.edited = true;
        }
        ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small());
    }

    /// The chain: on/off, chain presets, rack; the effect presets; the effects.
    fn chain_sidebar(&mut self, ui: &mut egui::Ui, pair: usize, selected: Option<Uuid>) {
        ui.horizontal(|ui| {
            let on = !self.model.chain_bypassed[pair];
            if widgets::power(ui, on, "Effect chain on/off") {
                self.model.chain_bypassed[pair] = on;
                self.edited = true;
            }
            ui.label(egui::RichText::new("Chain").color(widgets::secondary(ui)));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                self.chain_menu(ui, pair);
                if ui.small_button(look::icon::COLUMNS).on_hover_text("Rack: all effects side by side").clicked() {
                    self.open(View::Rack(pair));
                }
            });
        });
        self.preset_bar(ui, pair);
        ui.separator();
        let width = ui.available_width();
        let action = egui::ScrollArea::vertical().id_salt(("chain", pair)).auto_shrink(false).max_height(ui.available_height() - 40.0).show(ui, |ui| self.slot_list(ui, pair, width, selected)).inner;
        match action {
            Some(FxAction::Open(id)) => {
                self.selected.insert(pair, id);
            }
            other => self.apply_fx_action(pair, other),
        }
        ui.add(egui::Label::new(egui::RichText::new("Signal flow: routing → effects (top to bottom) → volume").small().color(widgets::secondary(ui))).wrap());
    }

    /// The selected effect: name, on/off, presets, own window, own process; its controls.
    fn effect_detail(&mut self, ui: &mut egui::Ui, pair: usize, selected: Option<Uuid>) {
        let Some(index) = selected.and_then(|id| self.model.chains[pair].iter().position(|s| s.id == id)) else {
            ui.centered_and_justified(|ui| ui.weak("No effects yet – add one with + on the left."));
            return;
        };
        let slot = self.model.chains[pair][index].clone();
        ui.horizontal(|ui| {
            ui.heading(slot_title(&slot));
            if let Some(plugin) = self.plugin(slot.id).filter(|p| !p.author.is_empty()) {
                ui.label(egui::RichText::new(&plugin.author).color(widgets::secondary(ui)));
            }
            ui.add_space(8.0);
            self.effect_presets(ui, pair, index);
        });
        ui.horizontal(|ui| {
            if widgets::power(ui, !slot.bypassed, if slot.bypassed { "Bypassed – click to turn on" } else { "Click to bypass this effect" }) {
                self.model.chains[pair][index].bypassed = !slot.bypassed;
                self.edited = true;
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                self.plugin_window_button(ui, pair, index);
                self.process_toggle(ui, pair, index);
            });
        });
        ui.separator();
        egui::ScrollArea::both().id_salt(("effect", pair)).auto_shrink(false).show(ui, |ui| self.effect_panel(ui, pair, index, false));
    }

    pub(super) fn rack(&mut self, ui: &mut egui::Ui, pair: usize) {
        ui.horizontal_top(|ui| {
            if self.model.chains[pair].is_empty() {
                ui.label("No effects on this output.");
            }
            for index in 0..self.model.chains[pair].len() {
                theme::panel(ui, &self.snapshot.appearance.clone(), |ui| {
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
