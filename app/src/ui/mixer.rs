//! The mixer window: one group per mix – its sources' strips, "Add source", the mix strip.

use super::*;
use masterchain_core::mixer::{InputMix, MixSource, SourceKind};

const MAX_MIXES: usize = 16;
const MAX_SOURCES: usize = 32;
const STRIP_WIDTH: f32 = 86.0;

impl App {
    pub(super) fn mixer_view(&mut self, ui: &mut egui::Ui) {
        if self.streams_loaded.is_none_or(|t| t.elapsed() > Duration::from_millis(2000)) {
            self.streams_loaded = Some(std::time::Instant::now());
            if let Ok(text) = self.client.request("streams") {
                self.streams = json::from_str(&text).unwrap_or_default();
            }
        }
        ui.spacing_mut().item_spacing.y = 10.0;
        ui.horizontal(|ui| {
            let full = self.model.mixes.len() >= MAX_MIXES;
            if ui.add_enabled(!full, egui::Button::new(format!("{}  New mix", look::icon::PLUS))).clicked() {
                let name = format!("Mix {}", self.model.mixes.len() + 1);
                let mut mix = InputMix::new(&name);
                mix.output_pairs = vec![0];
                self.model.mixes.push(mix);
                self.edited = true;
            }
            if !self.snapshot.running {
                ui.colored_label(egui::Color32::from_rgb(240, 160, 60), format!("{}  MasterChain is stopped: the mixes play once it runs.", look::icon::PAUSE));
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                widgets::info_badge(
                    ui,
                    "Applications in a mix play only through it: each gets a MasterChain sink of its own, which the mix takes. \
                     Inputs come from the system's default input. A mix plays on the outputs chosen at its strip.",
                );
                if !self.snapshot.capture_device.is_empty() {
                    ui.weak(format!("{}  {}", look::icon::MIC, self.snapshot.capture_device));
                }
            });
        });
        if self.model.mixes.is_empty() {
            ui.add_space(40.0);
            ui.vertical_centered(|ui| {
                ui.weak("No mixes yet. A mix takes applications and inputs and plays them on outputs of your choice.");
            });
            self.send_edits();
            return;
        }
        let height = (ui.available_height() - 20.0).max(330.0);
        let mut remove = None;
        egui::ScrollArea::horizontal().auto_shrink([false, false]).show(ui, |ui| {
            ui.horizontal_top(|ui| {
                ui.spacing_mut().item_spacing.x = 14.0;
                for m in 0..self.model.mixes.len() {
                    if self.mix_group(ui, m, height) {
                        remove = Some(m);
                    }
                }
            });
        });
        if let Some(m) = remove {
            let mix = self.model.mixes.remove(m);
            self.model.mix_chains.remove(&mix.chain_key());
            self.edited = true;
        }
        self.send_edits();
    }

    /// One mix; true when it is to be removed.
    fn mix_group(&mut self, ui: &mut egui::Ui, m: usize, height: f32) -> bool {
        let mut removed = false;
        let fill = ui.visuals().faint_bg_color.gamma_multiply(1.6);
        egui::Frame::new().fill(fill).corner_radius(8.0).inner_margin(6.0).show(ui, |ui| {
            ui.set_min_height(height);
            ui.horizontal_top(|ui| {
                ui.spacing_mut().item_spacing.x = 4.0;
                let mut drop = None;
                for s in 0..self.model.mixes[m].sources.len() {
                    if self.source_strip(ui, m, s, height) {
                        drop = Some(s);
                    }
                }
                if let Some(s) = drop {
                    self.model.mixes[m].sources.remove(s);
                    self.edited = true;
                }
                self.add_source_strip(ui, m, height);
                removed = self.mix_strip(ui, m, height);
            });
        });
        removed
    }

    fn source_strip(&mut self, ui: &mut egui::Ui, m: usize, s: usize, height: f32) -> bool {
        let mut remove = false;
        let running = self.running_apps();
        let accent = widgets::accent(ui);
        let source = &mut self.model.mixes[m].sources[s];
        let (name, icon, tip) = source_label(&source.kind, &running);
        let stereo = !matches!(source.kind, SourceKind::Input { .. });
        let mut edited = false;
        let response = egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.7)).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
            ui.set_width(STRIP_WIDTH);
            ui.set_min_height(height - 12.0);
            ui.vertical_centered(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                ui.label(egui::RichText::new(icon).size(18.0)).on_hover_text(&tip);
                ui.add(egui::Label::new(egui::RichText::new(&name).small()).truncate()).on_hover_text(&tip);
                let mut pan = source.pan as f32;
                if widgets::pan(ui, &mut pan, stereo, STRIP_WIDTH - 6.0).changed() {
                    source.pan = pan as f64;
                    edited = true;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 3.0;
                    ui.add_space(8.0);
                    if widgets::letter_button(ui, "M", source.muted, egui::Color32::from_rgb(230, 80, 70), "Mute") {
                        source.muted = !source.muted;
                        edited = true;
                    }
                    if widgets::letter_button(ui, "S", source.solo, egui::Color32::from_rgb(240, 200, 60), "Solo in this mix: it plays only its soloed sources") {
                        source.solo = !source.solo;
                        edited = true;
                    }
                });
                let mut db = source.gain_db as f32;
                ui.add_space((ui.available_height() - (height - 190.0).max(120.0) - 40.0).max(0.0));
                let fader_height = (height - 190.0).max(120.0);
                if widgets::fader(ui, &mut db, -60.0, 12.0, accent, fader_height, "Level of this source in the mix").changed() {
                    source.gain_db = db as f64;
                    edited = true;
                }
                ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small().monospace());
            });
        });
        response.response.interact(egui::Sense::click()).context_menu(|ui| {
            if ui.button(format!("{}  Remove from the mix", look::icon::TRASH)).clicked() {
                remove = true;
                ui.close();
            }
        });
        if edited {
            self.edited = true;
        }
        remove
    }

    fn add_source_strip(&mut self, ui: &mut egui::Ui, m: usize, height: f32) {
        let full = self.model.mixes[m].sources.len() >= MAX_SOURCES;
        let (rect, response) = ui.allocate_exact_size(egui::vec2(64.0, height - 4.0), egui::Sense::click());
        let color = widgets::secondary(ui);
        let stroke = egui::Stroke::new(1.0, color);
        let r = rect.shrink(2.0);
        // Dashed outline.
        for (a, b) in [(r.left_top(), r.right_top()), (r.right_top(), r.right_bottom()), (r.right_bottom(), r.left_bottom()), (r.left_bottom(), r.left_top())] {
            ui.painter().add(egui::Shape::dashed_line(&[a, b], stroke, 5.0, 4.0));
        }
        ui.painter().text(rect.center() - egui::vec2(0.0, 10.0), egui::Align2::CENTER_CENTER, look::icon::PLUS_CIRCLE, egui::FontId::proportional(22.0), color);
        ui.painter().text(rect.center() + egui::vec2(0.0, 14.0), egui::Align2::CENTER_CENTER, "Add source", egui::FontId::proportional(11.0), color);
        let response = response.on_hover_text("Add a running application or inputs of the interface");
        if full {
            return;
        }
        let present: Vec<String> = self.model.mixes[m].sources.iter().map(|s| s.kind.key()).collect();
        let running = self.running_apps();
        let mut added = None;
        egui::Popup::menu(&response).open_memory(None).show(|ui| {
            ui.set_min_width(220.0);
            ui.label(egui::RichText::new("Applications").strong());
            let apps: Vec<_> = running.iter().filter(|(id, _)| !present.contains(&format!("app:{id}"))).collect();
            if apps.is_empty() {
                ui.weak("No other application is playing.");
            }
            for (id, name) in apps {
                if ui.button(format!("{}  {name}", look::icon::APP)).on_hover_text(id).clicked() {
                    added = Some(SourceKind::App { bundle_id: id.clone(), name: name.clone() });
                    ui.close();
                }
            }
            ui.separator();
            ui.label(egui::RichText::new("Inputs").strong());
            let inputs = [
                (SourceKind::InputPair { first_channel: 0 }, "Inputs 1/2 (stereo)"),
                (SourceKind::Input { channel: 0 }, "Input 1 (mono)"),
                (SourceKind::Input { channel: 1 }, "Input 2 (mono)"),
            ];
            for (kind, label) in inputs {
                let there = present.contains(&kind.key());
                if ui.add_enabled(!there, egui::Button::new(format!("{}  {label}", look::icon::MIC))).clicked() {
                    added = Some(kind);
                    ui.close();
                }
            }
        });
        if let Some(kind) = added {
            self.model.mixes[m].sources.push(MixSource::new(kind));
            self.edited = true;
        }
    }

    /// The mix's own strip; true when it is to be removed.
    fn mix_strip(&mut self, ui: &mut egui::Ui, m: usize, height: f32) -> bool {
        let mut remove = false;
        let pairs = self.model.pair_count();
        let labels: Vec<String> = (0..pairs).map(|p| self.model.pair_label(p)).collect();
        let accent = widgets::accent(ui);
        let key = self.model.mixes[m].chain_key();
        let effects = self.model.mix_chains.get(&key).map_or(0, |c| c.len());
        let mut open_chain = false;
        let mix = &mut self.model.mixes[m];
        let mut edited = false;
        egui::Frame::new().fill(accent.gamma_multiply(0.18)).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
            ui.set_width(STRIP_WIDTH + 20.0);
            ui.set_min_height(height - 12.0);
            ui.vertical_centered(|ui| {
                ui.spacing_mut().item_spacing.y = 4.0;
                if ui.add(egui::TextEdit::singleline(&mut mix.name).font(egui::TextStyle::Small).align(egui::Align2::CENTER_CENTER)).changed() {
                    edited = true;
                }
                // Outputs it plays on.
                ui.menu_button(egui::RichText::new(outputs_text(&mix.output_pairs, &labels)).small(), |ui| {
                    for (p, label) in labels.iter().enumerate() {
                        let mut on = mix.output_pairs.contains(&(p as i64));
                        if ui.checkbox(&mut on, format!("Output {label}")).changed() {
                            mix.output_pairs.retain(|&x| x != p as i64);
                            if on {
                                mix.output_pairs.push(p as i64);
                                mix.output_pairs.sort();
                            }
                            edited = true;
                        }
                    }
                })
                .response
                .on_hover_text("The outputs the mix plays on (before their chains)");
                let fx = if effects == 0 { "FX".to_string() } else { format!("FX ({effects})") };
                if ui.small_button(format!("{}  {fx}", look::icon::SLIDERS_H)).on_hover_text("The mix's effect chain (after its sources are summed)").clicked() {
                    open_chain = true;
                }
                let mut pan = mix.pan as f32;
                if widgets::pan(ui, &mut pan, true, STRIP_WIDTH + 14.0).changed() {
                    mix.pan = pan as f64;
                    edited = true;
                }
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 3.0;
                    ui.add_space(18.0);
                    if widgets::letter_button(ui, "M", mix.muted, egui::Color32::from_rgb(230, 80, 70), "Mute the mix") {
                        mix.muted = !mix.muted;
                        edited = true;
                    }
                    if widgets::letter_button(ui, "S", mix.solo, egui::Color32::from_rgb(240, 200, 60), "Solo: while one mix is, only the soloed mixes play") {
                        mix.solo = !mix.solo;
                        edited = true;
                    }
                });
                let mut db = mix.volume_db as f32;
                ui.add_space((ui.available_height() - (height - 190.0).max(120.0) - 40.0).max(0.0));
                let fader_height = (height - 190.0).max(120.0);
                if widgets::fader(ui, &mut db, -60.0, 12.0, accent, fader_height, "Volume of the mix").changed() {
                    mix.volume_db = db as f64;
                    edited = true;
                }
                ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small().monospace());
            });
        })
        .response
        .interact(egui::Sense::click())
        .context_menu(|ui| {
            if ui.button(format!("{}  Remove mix", look::icon::TRASH)).clicked() {
                remove = true;
                ui.close();
            }
        });
        if edited {
            self.edited = true;
        }
        if open_chain {
            self.open(View::MixChain(m));
        }
        remove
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

fn source_label(kind: &SourceKind, running: &[(String, String)]) -> (String, &'static str, String) {
    match kind {
        SourceKind::App { bundle_id, name } => {
            let on = running.iter().any(|(id, _)| id == bundle_id);
            (name.clone(), look::icon::APP, if on { bundle_id.clone() } else { format!("{bundle_id} – not running") })
        }
        SourceKind::Input { channel } => (format!("Input {}", channel + 1), look::icon::MIC, "Input of the interface (mono)".into()),
        SourceKind::InputPair { first_channel } => (format!("Inputs {}/{}", first_channel + 1, first_channel + 2), look::icon::MIC, "Inputs of the interface (stereo)".into()),
        SourceKind::Device { name, .. } => (name.clone(), look::icon::SPEAKER, "Whatever plays to this audio device".into()),
        SourceKind::Others {} => ("Everything else".into(), look::icon::SQUARES, "What plays in no mix of its own".into()),
    }
}

fn outputs_text(pairs: &[i64], labels: &[String]) -> String {
    match pairs {
        [] => "No output".into(),
        [p] => format!("→ {}", labels.get(*p as usize).cloned().unwrap_or_default()),
        _ => format!("→ {} outputs", pairs.len()),
    }
}
