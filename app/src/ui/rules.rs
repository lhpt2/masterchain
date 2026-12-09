//! Rules: which applications play on which output.

use super::*;

impl App {
    pub(super) fn output_name(&self, pair: usize) -> String {
        let label = self.model.pair_label(pair);
        match self.model.outputs.get(pair) {
            Some(t) if t.is_system() => format!("{label} · System output"),
            Some(t) => format!("{label} · {} {}/{}", t.device, t.channel + 1, t.channel + 2),
            None => format!("{label} (gone)"),
        }
    }

    pub(super) fn send_rules(&mut self, rules: Vec<crate::rules::Rule>) {
        match json::to_string(&rules) {
            Ok(text) => self.command(&format!("set-rules {}", text.replace('\n', " "))),
            Err(e) => self.error = Some(e.to_string()),
        }
    }

    pub(super) fn rules_view(&mut self, ui: &mut egui::Ui) {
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
                theme::panel(ui, &self.snapshot.appearance.clone(), |ui| {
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
}
