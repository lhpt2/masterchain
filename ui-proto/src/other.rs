//! The overview, the settings and About (docs/ui-spec/overview.md, settings.md, other.md).

use crate::app::App;
use crate::model::{ChainKey, MenuEffects};
use crate::widgets::{self, rgb, secondary};
use eframe::egui::{self, RichText, Vec2};

// ---- Overview ------------------------------------------------------------------------------

pub fn overview(app: &mut App, ui: &mut egui::Ui) {
    egui::Panel::top("ov-bar").show(ui, |ui| {
        ui.add_space(4.0);
        ui.horizontal(|ui| {
            ui.heading("Plugins");
            ui.label(RichText::new("Drag effects here (from the mixer, the effects window or another column), or add them with a column's menu.").small().color(secondary(ui)));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.menu_button("\u{e5da} Windows", |ui| {
                    if ui.button("Effects window").clicked() { app.show_effects(ChainKey::Pair(0), None); }
                    if ui.button("Input mixer").clicked() { app.show_mixer(crate::model::MixerTab::Mixer); }
                    ui.separator();
                    if ui.button("Routing matrix").clicked() { app.show_mixer(crate::model::MixerTab::Matrix); }
                    if ui.button("Audio graph").clicked() { app.show_mixer(crate::model::MixerTab::Graph); }
                    if ui.button("Rules for applications").clicked() { app.show_mixer(crate::model::MixerTab::Rules); }
                    ui.separator();
                    if ui.button("Settings…").clicked() { app.show(crate::app::Window::Settings); }
                });
                ui.menu_button("\u{e466} Views", |ui| {
                    for v in ["All mixes", "All outputs", "All outputs as rows", "All mixes as rows"] { let _ = ui.button(v); }
                    ui.menu_button("Single Channel Strip", |ui| { for p in 0..app.model.pair_count() { let _ = ui.button(format!("Outputs {}", app.model.pair_label(p))); } });
                    ui.separator();
                    let _ = ui.button("Save current view…");
                });
                let _ = ui.button("Add row");
                let _ = ui.button("Add column");
            });
        });
        ui.add_space(4.0);
    });
    egui::Panel::bottom("ov-mixer").resizable(true).default_size(320.0).show(ui, |ui| {
        ui.label(RichText::new("Mixer (embedded) – see the mixer window for the full version").small().color(secondary(ui)));
        crate::mixer::window(app, ui);
    });
    egui::CentralPanel::default().show(ui, |ui| {
        egui::ScrollArea::horizontal().show(ui, |ui| {
            ui.horizontal_top(|ui| {
                for key in [ChainKey::Pair(0), ChainKey::Pair(1)].into_iter().chain(app.model.mixes.iter().map(|m| ChainKey::Mix(m.id))).collect::<Vec<_>>() {
                    let color = match key { ChainKey::Pair(p) => app.model.pair_color(p), ChainKey::Mix(m) => app.model.mix_color(m), _ => None };
                    crate::theme::glass(ui, 16.0, 10.0, |ui| {
                        ui.set_width(260.0);
                        ui.horizontal(|ui| {
                            widgets::color_dot(ui, rgb(color));
                            ui.label(RichText::new(app.model.chain_title(key)).strong());
                            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                let _ = ui.small_button("\u{e4a6}").on_hover_text("Remove the column (the effects stay in their chains)");
                                let _ = ui.small_button("＋").on_hover_text("Add an effect to this column");
                            });
                        });
                        let slots: Vec<(u64, String, bool)> = app.model.chain(key).iter().map(|s| (s.id, s.name(), s.bypassed)).collect();
                        if slots.is_empty() { ui.label(RichText::new("Drop effects here").color(secondary(ui))); }
                        for (id, name, bypassed) in slots {
                            ui.horizontal(|ui| {
                                if widgets::power(ui, !bypassed, "Click to bypass this effect.") { if let Some(s) = app.model.slot_mut(key, id) { s.bypassed = !s.bypassed; } }
                                ui.add(egui::Label::new(&name).truncate());
                                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                                    if ui.small_button("\u{e434}").on_hover_text("Edit it in the effects window").clicked() { app.show_effects(key, Some(id)); }
                                });
                            });
                            let (r, _) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 90.0), egui::Sense::hover());
                            crate::mixer::plugin_preview(ui, r, id, bypassed);
                        }
                    });
                }
            });
        });
    });
}

// ---- Settings ------------------------------------------------------------------------------

const CATEGORIES: [&str; 9] = ["General", "Audio", "Routing & colors", "Mixer", "Effects & plugins", "Chains & presets", "Windows", "Scenes", "Advanced"];

pub fn settings(app: &mut App, ui: &mut egui::Ui) {
    egui::Panel::left("settings-side").exact_size(210.0).show_separator_line(false).show(ui, |ui| {
        crate::theme::glass(ui, 16.0, 10.0, |ui| {
        ui.set_min_height(ui.available_height() - 22.0);
        ui.add(egui::TextEdit::singleline(&mut app.settings_search).hint_text("Search settings"));
        ui.separator();
        let query = app.settings_search.trim().to_lowercase();
        if !query.is_empty() {
            ui.label(RichText::new("Found").small().color(secondary(ui)));
            for (cat, title) in [(0, "Launch at login"), (0, "Volume keys control MasterChain"), (1, "Sample rate"), (1, "Real-time mode"), (1, "Mute outputs that go far too loud"), (3, "New applications go to"), (3, "Fader height"), (6, "Glass windows")] {
                if title.to_lowercase().contains(&query) && ui.button(format!("{title}  ·  {}", CATEGORIES[cat])).clicked() {
                    app.settings_category = cat;
                    app.settings_search.clear();
                }
            }
        } else {
            for (i, c) in CATEGORIES.iter().enumerate() {
                ui.selectable_value(&mut app.settings_category, i, *c);
            }
        }
    });
    });
    egui::CentralPanel::default().show(ui, |ui| crate::theme::glass_window(ui, 16.0, 14.0, |ui| {
        ui.set_min_size(ui.available_size() - egui::Vec2::splat(30.0));
        egui::ScrollArea::vertical().show(ui, |ui| {
            let m = &mut app.model;
            ui.heading(CATEGORIES[app.settings_category]);
            ui.add_space(6.0);
            match app.settings_category {
                0 => {
                    ui.checkbox(&mut m.launch_at_login, "Launch at login");
                    ui.checkbox(&mut m.volume_keys, "Volume keys control MasterChain");
                    egui::ComboBox::from_label("Effects in the menu").selected_text(format!("{:?}", m.menu_effects)).show_ui(ui, |ui| {
                        ui.selectable_value(&mut m.menu_effects, MenuEffects::Compact, "Compact");
                        ui.selectable_value(&mut m.menu_effects, MenuEffects::List, "List");
                        ui.selectable_value(&mut m.menu_effects, MenuEffects::Single, "One plugin");
                    });
                    ui.label(RichText::new("At launch – this interface starts with: Last state").color(secondary(ui)));
                }
                1 => {
                    egui::ComboBox::from_label(format!("Sample rate (clock: {})", m.interfaces[0])).selected_text(format!("{} kHz", m.sample_rate as f32 / 1000.0)).show_ui(ui, |ui| {
                        for r in [44_100, 48_000, 96_000] { ui.selectable_value(&mut m.sample_rate, r, format!("{} kHz", r as f32 / 1000.0)); }
                    });
                    ui.horizontal(|ui| {
                        ui.label(if m.running { "MasterChain plays" } else { "MasterChain is stopped" });
                        if ui.button(if m.running { "Stop" } else { "Start" }).clicked() { if m.running { m.stop() } else { m.running = true } }
                    });
                    ui.separator();
                    ui.checkbox(&mut m.realtime, "Real-time mode");
                    if m.realtime {
                        egui::ComboBox::from_label("Buffer").selected_text(format!("{} – {:.1} ms", m.buffer, m.buffer as f32 / 48.0)).show_ui(ui, |ui| {
                            for b in [64, 128, 256, 512] { ui.selectable_value(&mut m.buffer, b, format!("{b} – {:.1} ms", b as f32 / 48.0)); }
                        });
                    }
                    ui.separator();
                    ui.label(RichText::new("Combined interfaces").strong());
                    ui.label(RichText::new("Clock priority: the first one there gives the clock").small().color(secondary(ui)));
                    let mut swap = None;
                    let count = m.interfaces.len();
                    for (i, name) in m.interfaces.iter().enumerate() {
                        ui.horizontal(|ui| {
                            ui.label(format!("{}. {name}", i + 1));
                            if ui.add_enabled(i > 0, egui::Button::new("▲").small()).clicked() { swap = Some(i - 1); }
                            if ui.add_enabled(i + 1 < count, egui::Button::new("▼").small()).clicked() { swap = Some(i); }
                        });
                    }
                    if let Some(i) = swap { m.interfaces.swap(i, i + 1); }
                    ui.horizontal(|ui| {
                        ui.menu_button("Add an interface", |ui| { for d in m.devices.clone() { let _ = ui.button(d); } });
                        egui::ComboBox::from_label("Then add").selected_text(["Nothing", "Its outputs", "Its inputs", "Both"][m.then_add as usize]).show_ui(ui, |ui| {
                            for (i, t) in ["Nothing", "Its outputs", "Its inputs", "Both"].iter().enumerate() { ui.selectable_value(&mut m.then_add, i as u8, *t); }
                        });
                    });
                    ui.separator();
                    ui.label(RichText::new("Delay compensation").strong());
                    ui.label(RichText::new("The interfaces marked Align are aligned to the slowest; extra delay per interface").small().color(secondary(ui)));
                    let names = m.interfaces.clone();
                    if m.delays.len() < names.len() { m.delays.resize(names.len(), (true, 0.0)); }
                    for (i, name) in names.iter().enumerate() {
                        ui.horizontal(|ui| {
                            ui.checkbox(&mut m.delays[i].0, "Align");
                            ui.add_sized([180.0, 20.0], egui::Label::new(name));
                            ui.add(egui::DragValue::new(&mut m.delays[i].1).range(0.0..=500.0).suffix(" ms").speed(0.1));
                        });
                    }
                    ui.separator();
                    ui.label(RichText::new("Operating safety").strong());
                    ui.checkbox(&mut m.safety_mute, "Mute outputs that go far too loud");
                    ui.add(egui::Slider::new(&mut m.safety_limit_db, 0.0..=12.0).text("Limit (dBFS)"));
                    ui.checkbox(&mut m.silence_while_starting, "Silence applications while audio starts");
                    ui.checkbox(&mut m.own_output_volume, "Always use MasterChain's own output volume").on_hover_text("Off: an output's fader sets the interface's own level where it has one");
                    ui.checkbox(&mut m.limit_after_post, "Limiter after the post-fader chain (last)");
                }
                2 => {
                    ui.checkbox(&mut m.color_by_pair, "Color by output pair");
                    ui.checkbox(&mut m.distinct_colors, "Distinct colors automatically");
                    ui.checkbox(&mut m.show_all_outputs, "Show all outputs (not only the first 3 pairs)");
                }
                3 => {
                    let names: Vec<String> = m.new_app_mixes.iter().map(|id| m.mix_name(*id)).collect();
                    ui.label(format!("New applications go to: {}", names.join(", ")));
                    ui.checkbox(&mut m.mixer_shows_loudness, "Show the loudness (LUFS) of mixes and outputs");
                    ui.add(egui::Slider::new(&mut m.fader_share, 0.3..=0.85).text("Fader height"));
                }
                4 => {
                    ui.checkbox(&mut m.show_gain_staging, "Show gain staging (input/output gain and meters per effect)");
                }
                6 => {
                    ui.checkbox(&mut m.glass, "Glass windows");
                    ui.checkbox(&mut m.minimal_titles, "Minimal title bars");
                    ui.checkbox(&mut m.reduce_graphics, "Reduce graphics load");
                }
                7 => {
                    egui::ComboBox::from_label("Crossfade when a scene is loaded")
                        .selected_text(if m.scene_crossfade == 0.0 { "Off".to_string() } else { format!("{} s", m.scene_crossfade) })
                        .show_ui(ui, |ui| {
                            for s in [0.0f32, 0.5, 1.0, 2.0, 5.0] {
                                ui.selectable_value(&mut m.scene_crossfade, s, if s == 0.0 { "Off".to_string() } else { format!("{s} s") });
                            }
                        });
                    ui.label(RichText::new("Levels move to the scene's; chains and routing switch under a short dip of the outputs. A fader touched during the fade stops it.").small().color(secondary(ui)));
                }
                _ => { ui.label(RichText::new("(not rebuilt in the prototype yet – see docs/ui-spec/settings.md)").color(secondary(ui))); }
            }
            ui.add_space(12.0);
            let _ = ui.button("Reset these settings").on_hover_text("Back to the defaults (saved chains, scenes and presets stay)");
        });
    }));
}

// ---- About ---------------------------------------------------------------------------------

pub fn about(_app: &mut App, ui: &mut egui::Ui) {
    egui::CentralPanel::default().show(ui, |ui| {
        ui.vertical_centered(|ui| {
            ui.heading("MasterChain");
            ui.label(RichText::new("Version 1.8 – UI prototype (egui)").color(secondary(ui)));
            ui.label("Plays your Mac's sound on several outputs of an audio interface at the same time – in mixes, with an effect chain and volume per output pair.");
            ui.label("Free software under the GNU General Public License v3");
            ui.hyperlink("https://github.com/lhpt2/masterchain");
        });
    });
}
