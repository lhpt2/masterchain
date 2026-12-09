//! The menu bar panel (docs/ui-spec/menu-bar.md), here the main window: 470 pt wide.

use crate::app::{App, Window};
use crate::model::{ChainKey, MenuEffects, MixerTab, STRAIGHT, SWAPPED};
use crate::widgets::{self, rgb, secondary};
use eframe::egui::{self, Color32, RichText, Vec2};

pub fn panel(app: &mut App, ui: &mut egui::Ui) {
    ui.set_max_width(442.0);
    ui.spacing_mut().item_spacing.y = 10.0;
    if !app.launched {
        ui.horizontal(|ui| {
            ui.heading("MasterChain");
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| { ui.spinner(); });
        });
        ui.label(RichText::new("Waiting for Core Audio (the audio system of macOS) – right after login this can take a moment.").color(secondary(ui)));
        ui.separator();
        ui.horizontal(|ui| ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| { let _ = ui.button("Quit"); }));
        return;
    }
    let now = app.now();
    // header
    ui.horizontal(|ui| {
        ui.heading("MasterChain");
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let mut on = app.model.running || app.model.starting_until.is_some();
            if ui.add(egui::Checkbox::new(&mut on, "")).changed() {
                if on { app.model.start(now) } else { app.model.stop() }
            }
            if app.model.starting_until.is_some() {
                ui.label(RichText::new("Starting…").small().color(secondary(ui)));
                ui.spinner();
            }
        });
    });
    scenes_menu(app, ui);
    ui.horizontal(|ui| {
        ui.label("Redirect from");
        egui::ComboBox::from_id_salt("capture").selected_text(app.model.capture.clone()).show_ui(ui, |ui| {
            let mut choices = vec!["System output".to_string(), "All interfaces (every app, wherever it plays)".to_string()];
            choices.extend(app.model.devices.clone());
            for c in choices {
                ui.selectable_value(&mut app.model.capture, c.clone(), c);
            }
        }).response.on_hover_text("Where new applications come from: the apps playing to the system output (follows System Settings → Sound), the apps on every interface, or those playing to one device – e.g. BlackHole, so only they go through MasterChain");
    });
    ui.horizontal(|ui| {
        ui.label(format!("Outputs: {} channels", app.model.channels));
        ui.label(RichText::new(app.model.interfaces.join(" + ")).color(secondary(ui)));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if ui.button("Interfaces…").clicked() {
                app.settings_category = 1;
                app.show(Window::Settings);
            }
        });
    });
    outputs(app, ui, now);
    ui.checkbox(&mut app.model.volume_keys, "Control with volume keys");
    ui.separator();
    effects_summary(app, ui);
    if app.model.pairs.iter().any(|p| p.safety_muted) {
        let pairs: Vec<String> = (0..app.model.pairs.len()).filter(|p| app.model.pairs[*p].safety_muted).map(|p| app.model.pair_label(p)).collect();
        widgets::banner(ui, Color32::RED, &format!("Outputs {} muted for safety (over {:+.0} dBFS).", pairs.join(", "), app.model.safety_limit_db));
        if ui.small_button("Let play again").clicked() {
            for p in &mut app.model.pairs { p.safety_muted = false; }
        }
    }
    if let Some(error) = app.model.error.clone() {
        ui.horizontal(|ui| {
            widgets::banner(ui, Color32::RED, &error);
            if ui.small_button("\u{e4f6}").on_hover_text("Close the message").clicked() { app.model.error = None; }
        });
    }
    ui.separator();
    ui.horizontal(|ui| {
        ui.checkbox(&mut app.model.launch_at_login, "Launch at login");
        let _ = ui.button("Refresh devices");
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let _ = ui.button("Quit");
            if ui.button("About").clicked() { app.show(Window::About); }
        });
    });
    // test aids (not in the real menu): trigger states the spec describes
    ui.collapsing(RichText::new("Prototype: simulate").small(), |ui| {
        ui.horizontal_wrapped(|ui| {
            if ui.small_button("Safety mute 1/2").clicked() { app.model.pairs[0].safety_muted = true; }
            if ui.small_button("Error message").clicked() { app.model.error = Some("The scene “Live” could not be loaded: the file is damaged.".into()); }
            if ui.small_button("Clip").clicked() { app.model.clips.push("out-0".into()); }
        });
    });
}

fn scenes_menu(app: &mut App, ui: &mut egui::Ui) {
    let label = match &app.model.current_scene { Some(s) => format!("Scene: {s}"), None => "Scene: –".into() };
    ui.menu_button(label, |ui| {
        let _ = ui.button("Save scene…");
        ui.separator();
        ui.label(RichText::new("Load").small().color(secondary(ui)));
        for s in app.model.scenes.clone() {
            if ui.button(&s).clicked() { app.model.current_scene = Some(s.clone()); ui.close(); }
        }
        ui.menu_button("Load parts", |ui| {
            for s in app.model.scenes.clone() {
                ui.menu_button(s.clone(), |ui| {
                    for part in ["Outputs", "Chains", "Mixer", "Capture", "Display", "Windows", "Overview", "Channel names", "Other settings"] {
                        let mut on = !matches!(part, "Display" | "Windows" | "Other settings");
                        ui.checkbox(&mut on, part);
                    }
                    ui.separator();
                    let mut no_restart = false;
                    ui.checkbox(&mut no_restart, "Without audio restart").on_hover_text("Leaves out what would set audio up anew: another capture, outputs on other interfaces, the other settings");
                    if ui.button("Load").clicked() { app.model.current_scene = Some(s.clone()); ui.close(); }
                });
            }
        });
        ui.menu_button("Load without audio restart", |ui| {
            for s in app.model.scenes.clone() { if ui.button(&s).clicked() { app.model.current_scene = Some(s.clone()); ui.close(); } }
        });
        ui.menu_button("Delete", |ui| { for s in app.model.scenes.clone() { let _ = ui.button(s); } });
        ui.separator();
        ui.menu_button("At launch: last state", |ui| { let _ = ui.button("✓ Last state"); for s in app.model.scenes.clone() { let _ = ui.button(s); } });
        ui.separator();
        let _ = ui.button("Show scenes folder");
    }).response.on_hover_text("MasterChain scenes: the whole setup in one preset – load, save, choose one for launch");
}

/// The outputs: the mixes' names once, then a line per pair with a cell per mix and its volume.
fn outputs(app: &mut App, ui: &mut egui::Ui, now: f64) {
    ui.horizontal(|ui| {
        ui.label(RichText::new("Outputs").color(secondary(ui)));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.menu_button("Everything else", |ui| {
                for t in ["On all pairs (1/2, 3/4, …)", "Only on 1/2", "Mono (L+R) on all"] { let _ = ui.button(t); }
                ui.separator();
                let _ = ui.button("Off all outputs");
            });
            let link = if app.model.unlinked { "\u{e2e4} Link stereo pairs" } else { "\u{e2e2} Unlink stereo pairs" };
            if ui.small_button(link).clicked() { app.model.unlinked = !app.model.unlinked; }
            if ui.small_button("\u{e296} Matrix").on_hover_text("The routing as a matrix: sources down, output channels across").clicked() {
                app.show_mixer(MixerTab::Matrix);
            }
        });
    });
    let mixes: Vec<_> = app.model.mixes.iter().take(6).map(|m| m.id).collect();
    let label_w = 44.0;
    let column = if app.model.unlinked { 44.0 } else { ((442.0 - 22.0 - label_w - 158.0) / mixes.len().max(1) as f32).clamp(48.0, 96.0) };
    // header
    // laid out exactly like the rows below (same margin, color bar, label width), each column's
    // dot and name painted centered over its cells
    egui::Frame::new().inner_margin(4.0).show(ui, |ui| {
        ui.horizontal(|ui| {
            if app.model.color_by_pair { ui.allocate_exact_size(Vec2::new(4.0, 30.0), egui::Sense::hover()); }
            ui.spacing_mut().item_spacing.x = 0.0;
            ui.allocate_exact_size(Vec2::new(label_w, 30.0), egui::Sense::hover());
            for id in &mixes {
                let (rect, response) = ui.allocate_exact_size(Vec2::new(column, 30.0), egui::Sense::hover());
                let painter = ui.painter();
                let c = rect.center_top();
                let new_apps = app.model.new_app_mixes.contains(id);
                let dot = if new_apps { c.x - 7.0 } else { c.x };
                painter.circle_filled(egui::pos2(dot, rect.top() + 7.0), 4.0, rgb(app.model.mix_color(*id)).unwrap_or(secondary(ui)));
                if new_apps {
                    painter.text(egui::pos2(c.x + 4.0, rect.top() + 7.0), egui::Align2::LEFT_CENTER, "\u{e010}", egui::FontId::proportional(11.0), ui.visuals().text_color());
                }
                let name = app.model.mix_name(*id);
                let galley = painter.layout(name.clone(), egui::FontId::proportional(11.0), ui.visuals().strong_text_color(), column - 4.0);
                let galley = if galley.rows.len() > 1 { painter.layout_no_wrap(name.chars().take(9).collect::<String>() + "…", egui::FontId::proportional(11.0), ui.visuals().strong_text_color()) } else { galley };
                painter.galley(egui::pos2(c.x - galley.size().x / 2.0, rect.top() + 14.0), galley, Color32::WHITE);
                response.on_hover_text(name);
            }
        });
    });
    let pairs = if app.model.show_all_outputs { app.model.pair_count() } else { app.model.pair_count().min(3) };
    for pair in 0..pairs {
        let off = app.model.mixes_on_pair(pair).is_empty();
        let _ = off;
        crate::theme::glass(ui, 10.0, 4.0, |ui| {
            ui.horizontal(|ui| {
                if app.model.color_by_pair {
                    let (r, _) = ui.allocate_exact_size(Vec2::new(4.0, 22.0), egui::Sense::hover());
                    ui.painter().rect_filled(r, 2.0, rgb(app.model.pair_color(pair)).unwrap_or(Color32::GRAY));
                }
                ui.spacing_mut().item_spacing.x = 0.0;
                ui.add_sized([label_w, 22.0], egui::Label::new(RichText::new(app.model.pair_label(pair)).strong()));
                for id in &mixes {
                    let bits = app.model.mixes.iter().find(|m| m.id == *id).and_then(|m| m.routes.get(&pair).copied()).unwrap_or(0);
                    let color = rgb(app.model.mix_color(*id));
                    let r = widgets::matrix_cell(ui, bits != 0, color, false, Vec2::new(column, 22.0));
                    if bits == SWAPPED { ui.painter().text(r.rect.center(), egui::Align2::CENTER_CENTER, "\u{e0a0}", egui::FontId::proportional(10.0), Color32::WHITE); }
                    let name = app.model.mix_name(*id);
                    let label = app.model.pair_label(pair);
                    if r.on_hover_text(if bits != 0 { format!("{name} plays on {label} – click: off") } else { format!("Play {name} on {label}") }).clicked() {
                        app.model.set_mix_routes(*id, pair, if bits != 0 { 0 } else { STRAIGHT });
                    }
                }
                ui.spacing_mut().item_spacing.x = 6.0;
                ui.add_space(6.0);
                let p = &mut app.model.pairs[pair];
                if ui.add(egui::Button::new(if p.muted { "\u{e45a}" } else { "\u{e44a}" }).frame(false)).on_hover_text(if p.muted { "Unmute" } else { "Mute" }).clicked() { p.muted = !p.muted; }
                ui.add_enabled(!p.muted, egui::Slider::new(&mut p.level, 0.0..=1.0).show_value(false));
                ui.label(RichText::new(format!("{}%", (p.level * 100.0).round())).small().color(secondary(ui)));
                if app.model.volume_keys { ui.toggle_value(&mut p.follows_keys, "\u{e2d8}").on_hover_text("Control this pair with the volume keys"); }
                let _ = now;
            });
        }).response.on_hover_text(app.model.pair_title(pair));
    }
    if app.model.pair_count() > 3 {
        let text = if app.model.show_all_outputs { "\u{e13c} Show fewer outputs".to_string() } else { format!("\u{e136} Show all outputs ({})", app.model.channels) };
        if ui.small_button(text).clicked() { app.model.show_all_outputs = !app.model.show_all_outputs; }
    }
}

fn effects_summary(app: &mut App, ui: &mut egui::Ui) {
    ui.horizontal(|ui| {
        ui.label(RichText::new("Effects").color(secondary(ui)));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.menu_button("\u{e1fe}", |ui| {
                if ui.button("Settings…").clicked() { app.show(Window::Settings); ui.close(); }
                if ui.button("Rules/Defaults…").clicked() { app.show_mixer(MixerTab::Rules); ui.close(); }
                ui.separator();
                for (i, t) in ["Pre-fader chains", "Post-fader chains", "Both"].iter().enumerate() {
                    if ui.radio(app.model.menu_chains == i as u8, *t).clicked() { app.model.menu_chains = i as u8; }
                }
                ui.separator();
                let pos = app.model.history_pos;
                let undo_name = app.model.history.get(pos).map(|h| h.0.clone()).filter(|_| pos > 0);
                let redo_name = app.model.history.get(pos + 1).map(|h| h.0.clone());
                if ui.add_enabled(undo_name.is_some(), egui::Button::new(format!("Undo {}", undo_name.unwrap_or_default()))).clicked() { app.model.undo(); }
                if ui.add_enabled(redo_name.is_some(), egui::Button::new(format!("Redo {}", redo_name.unwrap_or_default()))).clicked() { app.model.redo(); }
                ui.menu_button("History", |ui| {
                    // newest on top; a click goes back (or forward) to that step
                    let steps: Vec<(usize, String)> = app.model.history.iter().enumerate().map(|(i, h)| (i, h.0.clone())).rev().collect();
                    for (i, name) in steps {
                        let label = if i == app.model.history_pos { format!("● {name}") } else if i > app.model.history_pos { format!("   {name} (undone)") } else { format!("   {name}") };
                        if ui.selectable_label(i == app.model.history_pos, label).clicked() { app.model.jump_to(i); }
                    }
                });
                ui.separator();
                ui.checkbox(&mut app.model.color_by_pair, "Color by output pair");
                ui.checkbox(&mut app.model.distinct_colors, "Distinct colors automatically");
                ui.separator();
                ui.checkbox(&mut app.model.glass, "Glass windows");
                ui.checkbox(&mut app.model.reduce_graphics, "Reduce graphics load");
                ui.checkbox(&mut app.model.minimal_titles, "Minimal title bars");
            });
            if ui.small_button("\u{e546}").on_hover_text("Overview: columns of plugins with their graphics, the mixer below").clicked() { app.show(Window::Overview); }
            if ui.small_button("\u{eb58}").on_hover_text("Audio graph: sources → mixes → outputs; drag to reroute").clicked() { app.show_mixer(MixerTab::Graph); }
            if ui.small_button("\u{e228}").on_hover_text("Input mixer: mixes of applications and inputs, each with its own effect chain").clicked() { app.show_mixer(MixerTab::Mixer); }
            if ui.small_button("\u{e434}").on_hover_text("Effects window").clicked() { app.show_effects(ChainKey::Pair(0), None); }
            if ui.selectable_value(&mut app.model.menu_effects, MenuEffects::Single, "\u{e464}").on_hover_text("One plugin (for all outputs)").clicked() { app.model.menu_view_per_pair.clear(); }
            if ui.selectable_value(&mut app.model.menu_effects, MenuEffects::List, "\u{e2f2}").on_hover_text("List (for all outputs)").clicked() { app.model.menu_view_per_pair.clear(); }
            if ui.selectable_value(&mut app.model.menu_effects, MenuEffects::Compact, "\u{e482}").on_hover_text("Compact (for all outputs)").clicked() { app.model.menu_view_per_pair.clear(); }
        });
    });
    let pairs = if app.model.show_all_outputs { app.model.pair_count() } else { app.model.pair_count().min(3) };
    let keys: Vec<(usize, ChainKey)> = (0..pairs)
        .flat_map(|p| match app.model.menu_chains { 0 => vec![(p, ChainKey::Pair(p))], 1 => vec![(p, ChainKey::PairPost(p))], _ => vec![(p, ChainKey::Pair(p)), (p, ChainKey::PairPost(p))] })
        .collect();
    for (pair, key) in keys {
        let view = app.model.menu_view_per_pair.get(&pair).cloned().unwrap_or(app.model.menu_effects.clone());
        ui.horizontal(|ui| {
            let bypassed = *app.model.chain_bypassed.get(&key).unwrap_or(&false);
            if widgets::power(ui, !bypassed, if bypassed { "Effects of this pair are bypassed. Click to turn them on." } else { "Click to bypass all effects of this pair." }) {
                app.model.chain_bypassed.insert(key, !bypassed);
            }
            let names: Vec<String> = app.model.chain(key).iter().map(|s| s.name()).collect();
            let text = format!("{}   {}", app.model.pair_label(pair), if names.is_empty() { "No effects".into() } else { names.join(", ") });
            let text = if matches!(key, ChainKey::PairPost(_)) { format!("{text}  (post)") } else { text };
            if ui.add(egui::Button::new(text).frame(false)).clicked() { app.show_effects(key, None); }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.menu_button(match view { MenuEffects::Single => "\u{e464}", MenuEffects::List => "\u{e2f2}", MenuEffects::Compact => "\u{e482}" }, |ui| {
                    for (v, t) in [(MenuEffects::Compact, "Compact"), (MenuEffects::List, "List"), (MenuEffects::Single, "One plugin")] {
                        if ui.selectable_label(view == v, t).clicked() { app.model.menu_view_per_pair.insert(pair, v); ui.close(); }
                    }
                }).response.on_hover_text("This output's view");
            });
        });
        if view == MenuEffects::List {
            let slots: Vec<(u64, String, bool)> = app.model.chain(key).iter().map(|s| (s.id, s.name(), s.bypassed)).collect();
            for (i, (id, name, bypassed)) in slots.into_iter().enumerate() {
                ui.horizontal(|ui| {
                    ui.add_space(20.0);
                    if widgets::power(ui, !bypassed, "Click to bypass this effect.") {
                        if let Some(s) = app.model.slot_mut(key, id) { s.bypassed = !s.bypassed; }
                    }
                    ui.label(format!("{}. {name}", i + 1));
                    if ui.small_button("\u{e434}").on_hover_text("Show this effect in the effects window").clicked() { app.show_effects(key, Some(id)); }
                });
            }
        }
    }
}
