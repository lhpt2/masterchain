//! The mixer window and its tabs (docs/ui-spec/mixer-window.md).

use crate::app::App;
use crate::model::{ChainKey, Id, MixerTab, SourceKind, STRAIGHT, SWAPPED, LL, LR, RL, RR};
use crate::widgets::{self, rgb, secondary};
use eframe::egui::{self, Color32, Pos2, RichText, Stroke, Vec2};

const EVERYTHING_ELSE_HELP: &str = "Everything else: what plays in no mix of its own – system sounds and alerts, background processes, applications without a strip in any mix (not the ones a rule leaves out of MasterChain). It plays in every mix it is routed to (input matrix), as it is.";

pub fn window(app: &mut App, ui: &mut egui::Ui) {
    egui::Panel::top("mixer-tabs").show(ui, |ui| {
        ui.add_space(6.0);
        widgets::centered_row(ui, |ui| {
            ui.horizontal(|ui| {
                for (tab, label) in [(MixerTab::Mixer, "\u{e228} Mixer"), (MixerTab::Matrix, "\u{e296} Matrix"), (MixerTab::Effects, "\u{e434} Effects"), (MixerTab::Graph, "\u{eb58} Graph"), (MixerTab::Rules, "\u{e434} Rules")] {
                    ui.selectable_value(&mut app.mixer_tab, tab, label);
                }
            }).response.on_hover_text("The mixer, the routing as a matrix or a graph, the rules for applications");
        });
        ui.add_space(4.0);
    });
    egui::CentralPanel::default().show(ui, |ui| match app.mixer_tab {
        MixerTab::Mixer => mixer(app, ui),
        MixerTab::Matrix => egui::ScrollArea::both().show(ui, |ui| matrix(app, ui)).inner,
        MixerTab::Effects => crate::effects::window(app, ui),
        MixerTab::Graph => graph(app, ui),
        MixerTab::Rules => rules(app, ui),
    });
}

// ---- Mixer tab -----------------------------------------------------------------------------

fn mixer(app: &mut App, ui: &mut egui::Ui) {
    let now = app.now();
    ui.horizontal(|ui| {
        ui.label(RichText::new("Layout").color(secondary(ui)));
        egui::ComboBox::from_id_salt("layout").selected_text(app.layout).show_ui(ui, |ui| {
            for name in LAYOUTS {
                if ui.selectable_label(app.layout == name, name).clicked() { apply_layout(app, name); }
            }
            ui.separator();
            let _ = ui.button("Save current layout…");
            let _ = ui.button("As overlay (over everything)");
        }).response.on_hover_text("Layouts of the workspace: which strips are unfolded into their plugin column (the overview's views)");
        ui.separator();
        if ui.button("＋ New mix").clicked() { app.model.add_mix(); }
        ui.menu_button(format!("\u{e44a} MasterChain devices: 4 of 4"), |ui| {
            for d in 1..=4 { let _ = ui.button(format!("Rename “MasterChain Tab {d}”…")); }
            ui.separator();
            let _ = ui.button("Add a MasterChain device");
            ui.separator();
            let _ = ui.button("Make all MasterChain devices anew");
        });
        if !app.model.running { ui.label(RichText::new("\u{e39e} MasterChain is stopped: the mixes play once it runs.").color(Color32::ORANGE)); }
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.menu_button("\u{e1fe}", |ui| {
                ui.checkbox(&mut app.model.mixer_shows_outputs, "Show the outputs as strips");
                ui.checkbox(&mut app.model.shows_idle_sources, "Show idle sources").on_hover_text("Applications in a mix that play nothing now: shown, or their strips hidden until they play");
                ui.separator();
                if ui.button("Hide all sources (mixes folded)").clicked() { app.model.collapsed = app.model.mixes.iter().map(|m| m.id).collect(); ui.close(); }
                if ui.button("Show all sources").clicked() { app.model.collapsed.clear(); ui.close(); }
                ui.separator();
                if ui.button("Graph…").clicked() { app.mixer_tab = MixerTab::Graph; }
                if ui.button("Rules/Defaults…").clicked() { app.mixer_tab = MixerTab::Rules; }
            });
            widgets::info_badge(ui, "Applications in a mix play only through it. What plays in no mix of its own (“Everything else”) plays in the mixes it is routed to (input matrix, a screen marks them). Applications that start playing without a rule arrive in the mixes chosen for them (a tray marks them). A source's effect chain is shared by its mixes (it runs once), unless a mix gives it one of its own. The pin on a mix docks it on the left.");
        });
    });
    let height = ui.available_height();
    ui.horizontal_top(|ui| {
        if let Some(docked) = app.model.docked_mix.filter(|d| app.model.mixes.iter().any(|m| m.id == *d)) {
            mix_group(app, ui, docked, height, now);
        }
        egui::ScrollArea::horizontal().show(ui, |ui| {
            ui.horizontal_top(|ui| {
                let ids: Vec<Id> = app.model.mixes.iter().map(|m| m.id).filter(|id| Some(*id) != app.model.docked_mix).collect();
                for id in ids { mix_group(app, ui, id, height, now); }
                if app.model.mixer_shows_outputs {
                    ui.separator();
                    for pair in 0..app.model.pair_count() { output_strip(app, ui, pair, height, now); }
                }
            });
        });
    });
}

fn strip_frame(ui: &mut egui::Ui, tint: Option<Color32>, width: f32, height: f32, add: impl FnOnce(&mut egui::Ui)) {
    crate::theme::glass_tinted(ui, 14.0, 6.0, tint, |ui| {
        ui.set_width(width);
        ui.set_height(height - 16.0);
        // the strip's color: a line at its top, over the wash
        if let Some(c) = tint {
            let r = ui.max_rect();
            ui.painter().line_segment([egui::pos2(r.left() + 12.0, r.top() - 4.0), egui::pos2(r.right() - 12.0, r.top() - 4.0)], Stroke::new(3.0, c));
        }
        ui.vertical_centered(add);
    });
}

fn mix_group(app: &mut App, ui: &mut egui::Ui, id: Id, height: f32, now: f64) {
    let tint = rgb(app.model.mix_color(id));
    egui::Frame::new().stroke(Stroke::new(1.0, Color32::from_white_alpha(40))).corner_radius(18.0).inner_margin(5.0).show(ui, |ui| {
        ui.horizontal_top(|ui| {
            let sources: Vec<(Id, SourceKind)> = app.model.mixes.iter().find(|m| m.id == id).map(|m| m.sources.iter().filter(|s| s.kind != SourceKind::EverythingElse).map(|s| (s.id, s.kind.clone())).collect()).unwrap_or_default();
            if !app.model.collapsed.contains(&id) {
                for (sid, kind) in &sources { source_strip(app, ui, id, *sid, kind, tint, height, now); }
                add_source_strip(app, ui, id, sources.is_empty(), height);
            }
            mix_strip(app, ui, id, tint, height, now);
        });
    });
}

/// The layouts of the one workspace (the overview's views become these).
pub const LAYOUTS: [&str; 4] = ["Mixer", "All mixes open", "Vocal channel open", "Outputs open"];

pub fn apply_layout(app: &mut App, name: &'static str) {
    app.layout = name;
    app.expanded.clear();
    match name {
        "All mixes open" => { for m in &app.model.mixes { app.expanded.insert(m.id); } }
        "Vocal channel open" => {
            if let Some(s) = app.model.mixes.iter().flat_map(|m| &m.sources).find(|s| s.kind == SourceKind::Input(0)) { app.expanded.insert(s.id); }
            if let Some(m) = app.model.mixes.iter().find(|m| m.name == "Recording") { app.expanded.insert(m.id); app.model.docked_mix = Some(m.id); }
        }
        "Outputs open" => { app.model.mixer_shows_outputs = true; for p in 0..2 { app.expanded.insert(crate::app::PAIR_KEY + p); } }
        _ => {}
    }
}

/// The strip's unfold button: its effects as a plugin column (wider), or back.
fn unfold_button(app: &mut App, ui: &mut egui::Ui, strip: u64) {
    let open = app.expanded.contains(&strip);
    if ui.add(egui::Button::new(RichText::new(if open { "\u{e546} Fold" } else { "\u{e546} Unfold" }).small()).corner_radius(10.0))
        .on_hover_text(if open { "Fold the plugin column back into the strip" } else { "Unfold the strip into its plugin column: the effects' interfaces, here in the strip" })
        .clicked()
    {
        if open { app.expanded.remove(&strip); } else { app.expanded.insert(strip); }
        app.layout = "Custom";
    }
}

fn fx_list(app: &mut App, ui: &mut egui::Ui, key: ChainKey, width: f32) {
    let bypassed = *app.model.chain_bypassed.get(&key).unwrap_or(&false);
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 2.0;
        if widgets::power(ui, !bypassed, "Click to bypass all effects of this chain.") { app.model.chain_bypassed.insert(key, !bypassed); }
        ui.label(RichText::new("FX").small().strong().color(secondary(ui)));
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if width >= 150.0 {
                if ui.small_button("＋").on_hover_text("Add an effect (plugin browser)").clicked() { app.show_effects(key, None); app.browser_open = true; }
                if ui.small_button("\u{e434}").on_hover_text("The chain in the effects window").clicked() { app.show_effects(key, None); }
                let _ = ui.small_button("\u{e0f8}").on_hover_text("The chain in a window of its own (single view)");
                let latency = app.model.latency(key);
                if latency >= 0.5 && width >= 180.0 {
                    ui.label(RichText::new(format!("{latency:.1} ms")).small().color(if latency >= 20.0 { Color32::ORANGE } else { secondary(ui) }));
                }
            } else {
                ui.menu_button("\u{e1fe}", |ui| {
                    if ui.button("Add an effect…").clicked() { app.show_effects(key, None); app.browser_open = true; }
                    if ui.button("Effects window…").clicked() { app.show_effects(key, None); }
                    let _ = ui.button("Single view…");
                });
            }
        });
    });
    let slots: Vec<(Id, String, bool, bool, bool)> = app.model.chain(key).iter().map(|s| (s.id, s.name(), s.bypassed, s.has_interface(), s.shows_view)).collect();
    if width > 300.0 {
        // unfolded: the plugin column – each effect with its interface, side by side
        ui.horizontal_wrapped(|ui| {
            let card = (width - 18.0) / 2.0;
            for (sid, name, bypassed, _, _) in &slots {
                crate::theme::glass(ui, 10.0, 5.0, |ui| {
                    ui.set_width(card - 10.0);
                    ui.horizontal(|ui| {
                        if widgets::power(ui, !*bypassed, "Click to bypass this effect.") { if let Some(s) = app.model.slot_mut(key, *sid) { s.bypassed = !s.bypassed; } }
                        if ui.add(egui::Label::new(RichText::new(name).strong()).truncate().sense(egui::Sense::click())).clicked() { app.show_effects(key, Some(*sid)); }
                    });
                    let (r, _) = ui.allocate_exact_size(Vec2::new(card - 10.0, 120.0), egui::Sense::hover());
                    plugin_preview(ui, r, *sid, *bypassed);
                    ui.horizontal(|ui| {
                        ui.label(RichText::new("In 0.0").small().color(secondary(ui)));
                        ui.label(RichText::new("Wet 100 %").small().color(secondary(ui)));
                        ui.label(RichText::new("Out 0.0").small().color(secondary(ui)));
                    });
                });
            }
            if ui.add(egui::Button::new(RichText::new("\u{e3d6}\nAdd an effect").color(secondary(ui))).min_size(Vec2::new(card - 6.0, 150.0)).corner_radius(10.0)).clicked() {
                app.show_effects(key, None);
                app.browser_open = true;
            }
        });
        return;
    }
    for (sid, name, bypassed, has_view, shows) in slots {
        egui::Frame::new().fill(ui.visuals().widgets.inactive.bg_fill).corner_radius(4.0).inner_margin(2.0).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 2.0;
                if widgets::power(ui, !bypassed, "Click to bypass this effect.") { if let Some(s) = app.model.slot_mut(key, sid) { s.bypassed = !s.bypassed; } }
                let text = if bypassed { RichText::new(&name).strikethrough().color(secondary(ui)) } else { RichText::new(&name) };
                let r = ui.add(egui::Label::new(text).truncate().sense(egui::Sense::click())).on_hover_text("Click to open, drag to move (⌘: duplicate)");
                if r.clicked() { app.show_effects(key, Some(sid)); }
                r.context_menu(|ui| {
                    if ui.button("Open").clicked() { app.show_effects(key, Some(sid)); }
                    if ui.button(if bypassed { "Turn on" } else { "Bypass" }).clicked() { if let Some(s) = app.model.slot_mut(key, sid) { s.bypassed = !s.bypassed; } }
                    let _ = ui.button("Replace…");
                    ui.separator();
                    if ui.button("Remove").clicked() { app.model.remove_slot(key, sid); }
                });
                if has_view {
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        if ui.add(egui::Button::new(if shows { "\u{e220}" } else { "\u{e224}" }).frame(false)).on_hover_text("Show/hide the plugin view in this strip").clicked() {
                            if let Some(s) = app.model.slot_mut(key, sid) { s.shows_view = !s.shows_view; }
                        }
                    });
                }
            });
            if has_view && (shows || width > 300.0) {
                // unfolded: the plugin's interface large (the overview's column, in the strip)
                let height = if width > 300.0 { 150.0 } else { 36.0 };
                let (r, _) = ui.allocate_exact_size(Vec2::new(ui.available_width(), height), egui::Sense::hover());
                plugin_preview(ui, r, sid, bypassed);
            }
        });
    }
    if app.model.chain(key).is_empty() {
        ui.label(RichText::new("No effects – double-click or ＋").small().weak());
    }
}

/// A stand-in for a plugin's interface: a drawn curve.
pub fn plugin_preview(ui: &egui::Ui, rect: egui::Rect, seed: Id, dim: bool) {
    let painter = ui.painter_at(rect);
    painter.rect_filled(rect, 3.0, Color32::from_gray(12));
    let color = Color32::from_rgb(110, 170, 230).gamma_multiply(if dim { 0.4 } else { 1.0 });
    let points: Vec<Pos2> = (0..=40).map(|i| {
        let x = i as f32 / 40.0;
        let y = 0.5 + 0.25 * ((x * 6.0 + seed as f32).sin() * (x * 2.3).cos());
        Pos2::new(rect.left() + x * rect.width(), rect.top() + y * rect.height())
    }).collect();
    painter.add(egui::Shape::line(points, Stroke::new(1.5, color)));
}

fn source_strip(app: &mut App, ui: &mut egui::Ui, mix: Id, sid: Id, kind: &SourceKind, tint: Option<Color32>, height: f32, now: f64) {
    let width = if app.expanded.contains(&sid) { 430.0 } else { 170.0 };
    let name = app.model.source_name(kind);
    let chain = app.model.source_chain(sid);
    strip_frame(ui, tint, width, height, |ui| {
        let icon = match kind { SourceKind::App { .. } => "\u{e5da}", SourceKind::Input(_) | SourceKind::InputPair(_) => "\u{e326}", SourceKind::Device { .. } => "\u{e44a}", SourceKind::EverythingElse => "\u{e1fe}" };
        ui.label(RichText::new(icon).size(24.0));
        ui.label(RichText::new(&name).strong()).context_menu(|ui| {
            if ui.button("Effects…").clicked() { app.show_effects(chain, None); }
            let _ = ui.button("Single view…");
            ui.menu_button("Also in mix", |ui| {
                for (other, oname) in app.model.mixes.iter().filter(|m| m.id != mix).map(|m| (m.id, app.model.mix_name(m.id))).collect::<Vec<_>>() {
                    if ui.button(oname).clicked() { app.model.add_source(other, kind.clone()); }
                }
            });
            ui.separator();
            if ui.button("Remove from the mix").clicked() { app.model.remove_source(mix, kind); }
        });
        // input gain and polarity
        let mut gain = *app.model.source_input_gain.get(&sid).unwrap_or(&0.0);
        widgets::centered_row(ui, |ui| {
            ui.label(RichText::new("Gain").small().strong().color(secondary(ui)));
            ui.label(RichText::new(format!("{gain:+.1} dB")).small());
            if widgets::knob(ui, &mut gain, -24.0, 24.0, 0.0, 22.0).on_hover_text("Input gain before the effect chain (double-click the knob: 0 dB)").changed() {
                app.model.source_input_gain.insert(sid, gain);
            }
            let mut inv = app.model.inverted.contains(&sid);
            if ui.toggle_value(&mut inv, "Ø").on_hover_text("Invert the polarity (phase) of this source").changed() {
                if inv { app.model.inverted.push(sid) } else { app.model.inverted.retain(|i| *i != sid) }
            }
        });
        unfold_button(app, ui, sid);
        let fx_height = (height - 12.0) * (1.0 - app.model.fader_share);
        ui.allocate_ui(Vec2::new(width, (fx_height - 115.0).max(30.0)), |ui| {
            egui::ScrollArea::vertical().id_salt(("src-fx", mix, sid)).show(ui, |ui| fx_list(app, ui, chain, width));
        });
        let (l, r) = (app.model.level(sid, now), app.model.level(sid + 7, now));
        let src = app.model.mixes.iter_mut().find(|m| m.id == mix).and_then(|m| m.sources.iter_mut().find(|s| s.id == sid));
        if let Some(src) = src {
            widgets::pan(ui, &mut src.pan, kind.is_stereo(), width - 20.0);
            widgets::centered_row(ui, |ui| {
                if widgets::letter_button(ui, "M", src.muted, Color32::from_rgb(230, 120, 60), if src.muted { "Muted – click to hear it" } else { "Mute" }) { src.muted = !src.muted; }
                if widgets::letter_button(ui, "S", src.solo, Color32::from_rgb(230, 210, 60), "Solo in this mix: it plays only its soloed sources") { src.solo = !src.solo; }
                ui.toggle_value(&mut src.linked, "\u{e2e2}").on_hover_text("Link the fader with this source's linked faders in the other mixes");
            });
            let fader_h = ((height - 12.0) * app.model.fader_share - 40.0).max(80.0);
            widgets::centered_row(ui, |ui| {
                widgets::fader(ui, &mut src.gain_db, -60.0, 12.0, tint.unwrap_or(Color32::RED), fader_h, "Level in the mix (double-click: 0 dB)");
                let holds = &mut app.model.peak_hold;
                widgets::level_meter(ui, &format!("s{sid}l"), l, None, 5.0, fader_h - 24.0, holds, now);
                widgets::level_meter(ui, &format!("s{sid}r"), r, None, 5.0, fader_h - 24.0, holds, now);
            });
            ui.label(RichText::new(widgets::db_text(src.gain_db, -60.0)).small());
        }
    });
}

fn add_source_strip(app: &mut App, ui: &mut egui::Ui, mix: Id, empty: bool, height: f32) {
    egui::Frame::new().stroke(Stroke::new(1.0, secondary(ui).gamma_multiply(0.5))).corner_radius(6.0).inner_margin(4.0).show(ui, |ui| {
        ui.set_width(64.0);
        ui.set_height(height - 12.0);
        ui.vertical_centered(|ui| {
            ui.add_space(height / 3.0);
            ui.menu_button(RichText::new("\u{e3d6}\nAdd\nsource").color(secondary(ui)), |ui| {
                ui.label(RichText::new("Running applications").small().color(secondary(ui)));
                for a in app.model.running_apps.clone() { if ui.button(&a).clicked() { app.model.add_source(mix, SourceKind::App { name: a }); ui.close(); } }
                ui.separator();
                ui.label(RichText::new("Inputs of the interface (mono)").small().color(secondary(ui)));
                for c in 0..app.model.input_names.len() { if ui.button(app.model.source_name(&SourceKind::Input(c))).clicked() { app.model.add_source(mix, SourceKind::Input(c)); ui.close(); } }
                ui.separator();
                ui.label(RichText::new("Input pairs (stereo)").small().color(secondary(ui)));
                for c in (0..app.model.input_names.len()).step_by(2) { if ui.button(app.model.source_name(&SourceKind::InputPair(c))).clicked() { app.model.add_source(mix, SourceKind::InputPair(c)); ui.close(); } }
                ui.separator();
                ui.label(RichText::new("MasterChain devices (for browser tabs, apps' output settings)").small().color(secondary(ui)));
                for d in 1..=4 { let name = format!("MasterChain Tab {d}"); if ui.button(&name).clicked() { app.model.add_source(mix, SourceKind::Device { name }); ui.close(); } }
            }).response.on_hover_text("Add a running application or inputs of the interface");
            if empty {
                widgets::info_badge(ui, if app.model.new_app_mixes.contains(&mix) {
                    "Applications without a rule of their own arrive here when they play. Click to add a source, or drag one here."
                } else {
                    "No sources yet. Click to add an application, inputs or a MasterChain device – or drag one here from another mix."
                });
            }
        });
    });
}

fn mix_strip(app: &mut App, ui: &mut egui::Ui, id: Id, tint: Option<Color32>, height: f32, now: f64) {
    let width = if app.expanded.contains(&id) { 430.0 } else { 170.0 };
    let key = ChainKey::Mix(id);
    let plays_else = app.model.plays_everything_else(id);
    let arrives = app.model.new_app_mixes.contains(&id);
    strip_frame(ui, tint, width, height, |ui| {
        ui.label(RichText::new(if plays_else { "\u{e560}" } else { "\u{e228}" }).size(24.0)).on_hover_text("Drag onto another mix to put it there");
        let name_resp = widgets::centered_row(ui, |ui| {
            widgets::color_dot(ui, tint);
            if let Some(m) = app.model.mix_mut(id) {
                ui.add(egui::TextEdit::singleline(&mut m.name).hint_text("Mix").desired_width(110.0));
            }
        }).response;
        name_resp.context_menu(|ui| mix_menu(app, ui, id));
        widgets::centered_row(ui, |ui| {
            let collapsed = app.model.collapsed.contains(&id);
            if ui.add(egui::Button::new(if collapsed { "\u{e13a}" } else { "\u{e138}" }).frame(false))
                .on_hover_text(if collapsed { "Show the sources' strips" } else { "Hide the sources' strips: only the mix's own" }).clicked() {
                if collapsed { app.model.collapsed.remove(&id); } else { app.model.collapsed.insert(id); }
            }
            if app.model.recall_safe.contains(&format!("mix-{id}")) { ui.label("\u{e2fa}").on_hover_text("Recall Safe: loading a scene leaves this mix as it is"); }
            if app.model.fader_links.iter().any(|(_, m)| m.contains(&id)) { ui.label("\u{e2e2}").on_hover_text("Its fader is linked"); }
            if arrives { ui.label("\u{e010}").on_hover_text("Applications that start playing without a rule arrive here"); }
            if plays_else { ui.label("\u{e560}").on_hover_text(EVERYTHING_ELSE_HELP); }
            let docked = app.model.docked_mix == Some(id);
            if ui.add(egui::Button::new(if docked { "\u{e3e2}" } else { "\u{e3e2}" }).frame(false))
                .on_hover_text(if docked { "Docked on the mixer's left (click: among the other mixes)" } else { "Dock on the mixer's left: it stays in view while the others scroll" }).clicked() {
                app.model.docked_mix = if docked { None } else { Some(id) };
            }
            ui.menu_button("\u{e1fe}", |ui| mix_menu(app, ui, id));
            if ui.small_button("Post").on_hover_text("Post-fader effects: after its fader, before its meters").clicked() { app.show_effects(ChainKey::MixPost(id), None); }
        });
        unfold_button(app, ui, id);
        let fx_height = (height - 12.0) * (1.0 - app.model.fader_share);
        ui.allocate_ui(Vec2::new(width, (fx_height - 95.0).max(30.0)), |ui| {
            egui::ScrollArea::vertical().id_salt(("mix-fx", id)).show(ui, |ui| fx_list(app, ui, key, width));
        });
        let show_loud = app.model.mixer_shows_loudness;
        if let Some(m) = app.model.mixes.iter_mut().find(|m| m.id == id) {
            widgets::pan(ui, &mut m.pan, true, width - 20.0);
            widgets::centered_row(ui, |ui| {
                if widgets::letter_button(ui, "M", m.muted, Color32::from_rgb(230, 120, 60), "Mute") { m.muted = !m.muted; }
                if widgets::letter_button(ui, "S", m.solo, Color32::from_rgb(230, 210, 60), "Solo: only the soloed mixes play") { m.solo = !m.solo; }
            });
            // mute groups: a button per group that mutes all its mixes
            let groups: Vec<(usize, String)> = app.model.mute_groups.iter().enumerate().filter(|(_, (_, ms))| ms.contains(&id)).map(|(i, (n, _))| (i, n.clone())).collect();
            if !groups.is_empty() {
                widgets::centered_row(ui, |ui| {
                    for (i, name) in groups {
                        if ui.small_button(&name).on_hover_text("Mute group: mutes all of its mixes").clicked() {
                            let members = app.model.mute_groups[i].1.clone();
                            let on = !members.iter().all(|m| app.model.mixes.iter().any(|x| x.id == *m && x.muted));
                            for mix in app.model.mixes.iter_mut().filter(|x| members.contains(&x.id)) { mix.muted = on; }
                        }
                    }
                });
            }
            let Some(m) = app.model.mixes.iter_mut().find(|m| m.id == id) else { return };
            let fader_h = ((height - 12.0) * app.model.fader_share - 70.0).max(80.0);
            let mut vol = m.volume_db;
            widgets::centered_row(ui, |ui| {
                widgets::fader(ui, &mut vol, -60.0, 12.0, tint.unwrap_or(Color32::RED), fader_h, "Volume of the mix (double-click: 0 dB)");
                ui.vertical(|ui| {
                    let l = app.model.level(id, now);
                    let r = app.model.level(id + 3, now);
                    widgets::peak_readout(ui, &format!("mix-{id}"), l.max(r), &mut app.model.clips, &mut app.model.peak_hold);
                    ui.horizontal(|ui| {
                        let holds = &mut app.model.peak_hold;
                        widgets::level_meter(ui, &format!("m{id}l"), l, Some(l * 0.7), 6.0, fader_h - 30.0, holds, now);
                        widgets::level_meter(ui, &format!("m{id}r"), r, Some(r * 0.7), 6.0, fader_h - 30.0, holds, now);
                        if show_loud { widgets::loudness_meter(ui, -16.0 + (now.sin() as f32) * 3.0, -18.0, fader_h - 30.0); }
                    });
                });
            });
            // linked faders move together
            let linked: Vec<Id> = app.model.fader_links.iter().filter(|(_, ms)| ms.contains(&id)).flat_map(|(_, ms)| ms.clone()).collect();
            for mix in app.model.mixes.iter_mut().filter(|x| x.id == id || linked.contains(&x.id)) { mix.volume_db = vol; }
            let db_label = ui.label(RichText::new(widgets::db_text(vol, -60.0)).small()).on_hover_text("Right-click: MIDI learn");
            midi_learn_menu(app, &db_label, format!("{} – volume", app.model.mix_name(id)));
            if show_loud { ui.label(RichText::new("-18 LUFS").small().color(secondary(ui))); }
        }
        ui.label(RichText::new("Outputs").small().strong().color(secondary(ui)));
        let on: Vec<usize> = app.model.mixes.iter().find(|m| m.id == id).map(|m| m.routes.keys().copied().collect()).unwrap_or_default();
        let title = if on.is_empty() { "No outputs".to_string() } else { on.iter().map(|p| app.model.pairs[*p].name.clone().unwrap_or(app.model.pair_label(*p))).collect::<Vec<_>>().join(", ") };
        let into = app.model.mix_into.get(&id).cloned().unwrap_or_default();
        let title = if into.is_empty() { title } else { format!("{title} · into {}", into.iter().map(|m| app.model.mix_name(*m)).collect::<Vec<_>>().join(", ")) };
        ui.menu_button(title, |ui| {
            for p in 0..app.model.pair_count() {
                let mut playing = on.contains(&p);
                if ui.checkbox(&mut playing, app.model.pair_title(p)).changed() { app.model.set_mix_routes(id, p, if playing { STRAIGHT } else { 0 }); }
            }
            ui.separator();
            ui.label(RichText::new("Into mixes").small().strong()).on_hover_text("Like a bus: after its fader, before their chains");
            let others: Vec<(Id, String)> = app.model.mixes.iter().filter(|m| m.id != id).map(|m| (m.id, app.model.mix_name(m.id))).collect();
            for (other, name) in others {
                let mut plays = into.contains(&other);
                // no circles: a mix that plays into this one can't be chosen
                let possible = !app.model.plays_into(other, id);
                if ui.add_enabled(possible || plays, egui::Checkbox::new(&mut plays, name)).changed() {
                    let list = app.model.mix_into.entry(id).or_default();
                    if plays { list.push(other); } else { list.retain(|m| *m != other); }
                }
            }
        }).response.on_hover_text("Output pairs the mix plays on – through their effect chains");
    });
}

fn mix_menu(app: &mut App, ui: &mut egui::Ui, id: Id) {
    let collapsed = app.model.collapsed.contains(&id);
    if ui.button(if collapsed { "Show its sources" } else { "Hide its sources" }).clicked() {
        if collapsed { app.model.collapsed.remove(&id); } else { app.model.collapsed.insert(id); }
        ui.close();
    }
    if ui.button("Effects…").clicked() { app.show_effects(ChainKey::Mix(id), None); ui.close(); }
    if ui.button("Post-fader effects…").clicked() { app.show_effects(ChainKey::MixPost(id), None); ui.close(); }
    let key = format!("mix-{id}");
    let mut safe = app.model.recall_safe.contains(&key);
    if ui.checkbox(&mut safe, "Recall Safe").on_hover_text("Loading a scene leaves this mix as it is: its sources, levels and chains").changed() {
        if safe { app.model.recall_safe.insert(key); } else { app.model.recall_safe.remove(&key); }
    }
    ui.menu_button("Groups", |ui| {
        for (label, links) in [("Mute groups", false), ("Fader links", true)] {
            ui.label(RichText::new(label).small().strong());
            let list = if links { &mut app.model.fader_links } else { &mut app.model.mute_groups };
            for (name, members) in list.iter_mut() {
                let mut on = members.contains(&id);
                if ui.checkbox(&mut on, name.as_str()).changed() {
                    if on { members.push(id); } else { members.retain(|m| *m != id); }
                }
            }
            if ui.button(if links { "New fader link" } else { "New mute group" }).clicked() {
                let n = list.len() + 1;
                list.push((format!("{} {n}", if links { "Link" } else { "Group" }), vec![id]));
            }
            ui.separator();
        }
    });
    ui.separator();
    if ui.button("Move left").clicked() { app.model.move_mix(id, -1); }
    if ui.button("Move right").clicked() { app.model.move_mix(id, 1); }
    ui.separator();
    let mut arrives = app.model.new_app_mixes.contains(&id);
    if ui.add_enabled(!(arrives && app.model.new_app_mixes.len() <= 1), egui::Checkbox::new(&mut arrives, "New applications come here")).changed() {
        app.model.set_new_app_mix(id, arrives);
    }
    let mut plays = app.model.plays_everything_else(id);
    if ui.add_enabled(!(plays && app.model.everything_else_mixes() <= 1), egui::Checkbox::new(&mut plays, "Everything else plays here")).changed() {
        app.model.set_plays_everything_else(id, plays);
    }
    ui.separator();
    if ui.add_enabled(app.model.mixes.len() > 1, egui::Button::new(RichText::new("Delete the mix").color(Color32::RED))).clicked() {
        app.model.remove_mix(id);
        ui.close();
    }
}

fn output_strip(app: &mut App, ui: &mut egui::Ui, pair: usize, height: f32, now: f64) {
    let width = if app.expanded.contains(&(crate::app::PAIR_KEY + pair as u64)) { 430.0 } else { 150.0 };
    let tint = rgb(app.model.pair_color(pair));
    let key = ChainKey::Pair(pair);
    strip_frame(ui, tint, width, height, |ui| {
        ui.label(RichText::new("\u{e44a}").size(24.0));
        let safe_key = format!("pair-{pair}");
        let title = widgets::centered_row(ui, |ui| {
            widgets::color_dot(ui, tint);
            if app.model.recall_safe.contains(&safe_key) { ui.label("\u{e2fa}").on_hover_text("Recall Safe: loading a scene leaves these outputs as they are"); }
            ui.label(RichText::new(app.model.pair_title(pair)).strong());
        }).response.on_hover_text(format!("Outputs {}", app.model.pair_label(pair)));
        title.context_menu(|ui| {
            if ui.button("Effects…").clicked() { app.show_effects(ChainKey::Pair(pair), None); ui.close(); }
            if ui.button("Post-fader effects…").clicked() { app.show_effects(ChainKey::PairPost(pair), None); ui.close(); }
            let mut safe = app.model.recall_safe.contains(&safe_key);
            if ui.checkbox(&mut safe, "Recall Safe").changed() {
                if safe { app.model.recall_safe.insert(safe_key.clone()); } else { app.model.recall_safe.remove(&safe_key); }
            }
        });
        let plays: Vec<String> = app.model.mixes_on_pair(pair).iter().map(|m| app.model.mix_name(*m)).collect();
        ui.label(RichText::new(if plays.is_empty() { "Nothing".into() } else { plays.join(", ") }).small().color(secondary(ui)));
        unfold_button(app, ui, crate::app::PAIR_KEY + pair as u64);
        let fx_height = (height - 12.0) * (1.0 - app.model.fader_share);
        ui.allocate_ui(Vec2::new(width, (fx_height - 85.0).max(30.0)), |ui| {
            egui::ScrollArea::vertical().id_salt(("out-fx", pair)).show(ui, |ui| fx_list(app, ui, key, width));
        });
        let p = &mut app.model.pairs[pair];
        if p.safety_muted && ui.button(RichText::new("\u{e3de} Safety mute").color(Color32::RED)).on_hover_text("Muted for safety: the level went far too high. Click to let these outputs play again.").clicked() {
            p.safety_muted = false;
        }
        widgets::centered_row(ui, |ui| {
            if widgets::letter_button(ui, "M", p.muted, Color32::from_rgb(230, 120, 60), "Mute") { p.muted = !p.muted; }
            ui.toggle_value(&mut p.mono, "Mono").on_hover_text("Hear these outputs in mono ((L + R) / 2 on both), to check the mix – the routing stays as it is");
            let lim = p.limit_db;
            ui.menu_button(if lim.is_some() { RichText::new("Lim").strong() } else { RichText::new("Lim") }, |ui| {
                if ui.selectable_label(lim.is_none(), "Off").clicked() { p.limit_db = None; ui.close(); }
                for c in [0.0f32, -0.3, -1.0, -3.0, -6.0, -12.0] {
                    if ui.selectable_label(lim == Some(c), format!("{c:.1} dBFS")).clicked() { p.limit_db = Some(c); ui.close(); }
                }
            }).response.on_hover_text("Brickwall limiter: no sample goes over the ceiling (after the volume)");
        });
        let fader_h = ((height - 12.0) * app.model.fader_share - 70.0).max(80.0);
        let mut db = if p.level <= 0.0 { -60.0 } else { (20.0 * p.level.log10()).max(-60.0) };
        widgets::centered_row(ui, |ui| {
            if widgets::fader(ui, &mut db, -60.0, 0.0, tint.unwrap_or(Color32::RED), fader_h, "Volume of the outputs (as the volume keys set it; double-click: 0 dB)").changed() {
                app.model.pairs[pair].level = if db <= -60.0 { 0.0 } else { 10f32.powf(db / 20.0) };
            }
            ui.vertical(|ui| {
                let l = app.model.level(1000 + pair as u64, now) * app.model.pairs[pair].level;
                let r = app.model.level(2000 + pair as u64, now) * app.model.pairs[pair].level;
                widgets::peak_readout(ui, &format!("out-{pair}"), l.max(r), &mut app.model.clips, &mut app.model.peak_hold);
                ui.horizontal(|ui| {
                    let holds = &mut app.model.peak_hold;
                    widgets::level_meter(ui, &format!("o{pair}l"), l, Some(l * 0.7), 6.0, fader_h - 30.0, holds, now);
                    widgets::level_meter(ui, &format!("o{pair}r"), r, Some(r * 0.7), 6.0, fader_h - 30.0, holds, now);
                });
            });
        });
        if ui.small_button("Post").on_hover_text("Post-fader effects: after the volume").clicked() { app.show_effects(ChainKey::PairPost(pair), None); }
        ui.checkbox(&mut app.model.pairs[pair].follows_keys, "Volume keys").on_hover_text("The keyboard's volume keys change these outputs");
    });
}

// ---- Matrix tab ----------------------------------------------------------------------------

fn matrix(app: &mut App, ui: &mut egui::Ui) {
    ui.heading("Input routing");
    ui.label(RichText::new("Applications, inputs and MasterChain devices into the mixes. “New applications”: the mixes applications without a rule arrive in (several; the tray marks them). “Everything else”: what plays in no mix of its own – system sounds, applications without a strip.").small().color(secondary(ui)));
    let label_w = 170.0;
    let col = 70.0;
    let mixes: Vec<Id> = app.model.mixes.iter().map(|m| m.id).collect();
    ui.horizontal(|ui| {
        ui.add_space(label_w);
        ui.spacing_mut().item_spacing.x = 0.0;
        for id in &mixes {
            let (rect, _) = ui.allocate_exact_size(Vec2::new(col, 18.0), egui::Sense::hover());
            let tray = if app.model.new_app_mixes.contains(id) { "\u{e010} " } else { "" };
            ui.put(rect, egui::Label::new(RichText::new(format!("● {tray}{}", app.model.mix_name(*id))).small().strong()
                .color(rgb(app.model.mix_color(*id)).unwrap_or(secondary(ui)))).truncate());
        }
    });
    let cell = Vec2::new(col, 24.0);
    // New applications
    ui.horizontal(|ui| {
        ui.spacing_mut().item_spacing.x = 0.0;
        left_label(ui, label_w, RichText::new("\u{e010} New applications").italics().color(secondary(ui)))
            .on_hover_text("Applications that start playing without a rule of their own arrive in the marked mixes – a strip in each, the same chain");
        for id in &mixes {
            let on = app.model.new_app_mixes.contains(id);
            let last = on && app.model.new_app_mixes.len() <= 1;
            let r = widgets::matrix_cell(ui, on, rgb(app.model.mix_color(*id)), last, cell);
            let name = app.model.mix_name(*id);
            if r.on_hover_text(if last { "New applications arrive in one mix at least – mark another mix first".to_string() } else if on { format!("New applications arrive in {name} – click: not any more") } else { format!("New applications arrive in {name} as well") }).clicked() {
                app.model.set_new_app_mix(*id, !on);
            }
        }
    });
    // sources: everything else first, then apps by name, inputs, devices
    let mut rows: Vec<SourceKind> = vec![SourceKind::EverythingElse];
    let mut apps: Vec<String> = app.model.mixes.iter().flat_map(|m| &m.sources).filter_map(|s| if let SourceKind::App { name } = &s.kind { Some(name.clone()) } else { None }).collect();
    apps.extend(app.model.running_apps.iter().take(2).cloned());
    apps.sort();
    apps.dedup();
    rows.extend(apps.into_iter().map(|name| SourceKind::App { name }));
    rows.extend((0..app.model.input_names.len()).map(SourceKind::Input));
    rows.extend((1..=4).map(|d| SourceKind::Device { name: format!("MasterChain Tab {d}") }));
    for kind in rows {
        let other = kind == SourceKind::EverythingElse;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 0.0;
            let label = left_label(ui, label_w, app.model.source_name(&kind));
            if other { label.on_hover_text(EVERYTHING_ELSE_HELP); }
            for id in &mixes {
                let on = app.model.mixes.iter().find(|m| m.id == *id).is_some_and(|m| m.sources.iter().any(|s| s.kind == kind));
                let last = other && on && app.model.everything_else_mixes() <= 1;
                let name = app.model.mix_name(*id);
                let r = widgets::matrix_cell(ui, on, rgb(app.model.mix_color(*id)), last, cell);
                let help = if last { "Everything else plays in one mix at least – route it into another mix first".to_string() } else if on { format!("In {name} – click: out") } else { format!("Into {name}") };
                if r.on_hover_text(help).clicked() {
                    if on { app.model.remove_source(*id, &kind) } else { app.model.add_source(*id, kind.clone()) }
                }
            }
        });
        if other { ui.separator(); }
    }
    ui.separator();
    ui.horizontal(|ui| {
        ui.heading("Output routing");
        let link = if app.model.unlinked { "\u{e2e4} Link stereo pairs" } else { "\u{e2e2} Unlink stereo pairs" };
        if ui.button(link).clicked() { app.model.unlinked = !app.model.unlinked; }
    });
    ui.label(RichText::new("The mixes onto the outputs, through the outputs' chains. A click routes left and right together (as they are or swapped; again: off); with “Unlink stereo pairs”, only this point. \u{e0a0} swaps a pair's left and right.").small().color(secondary(ui)));
    let cw = 24.0;
    ui.horizontal(|ui| {
        ui.add_space(150.0);
        ui.spacing_mut().item_spacing.x = 0.0;
        for pair in 0..app.model.pair_count() {
            ui.allocate_ui(Vec2::new(cw * 2.0, 18.0), |ui| {
                ui.horizontal(|ui| {
                    widgets::color_dot(ui, rgb(app.model.pair_color(pair)));
                    ui.label(RichText::new(app.model.pair_label(pair)).small().strong());
                    if ui.small_button("\u{e0a0}").on_hover_text(format!("Swap left and right of {}", app.model.pair_label(pair))).clicked() {
                        for m in &mut app.model.mixes { if let Some(b) = m.routes.get_mut(&pair) { *b = if *b == STRAIGHT { SWAPPED } else if *b == SWAPPED { STRAIGHT } else { *b }; } }
                    }
                });
            });
        }
    });
    for id in &mixes {
        for right in [false, true] {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 0.0;
                left_label(ui, 150.0, format!("{} {}", app.model.mix_name(*id), if right { "R" } else { "L" }));
                for channel in 0..app.model.channels {
                    let pair = channel / 2;
                    let to_right = channel % 2 == 1;
                    let point = match (right, to_right) { (false, false) => LL, (false, true) => LR, (true, false) => RL, (true, true) => RR };
                    let bits = app.model.mixes.iter().find(|m| m.id == *id).and_then(|m| m.routes.get(&pair).copied()).unwrap_or(0);
                    let on = bits & point != 0;
                    if widgets::matrix_cell(ui, on, rgb(app.model.mix_color(*id)), false, Vec2::splat(cw)).on_hover_text(format!("{} {} → {}", app.model.mix_name(*id), if right { "R" } else { "L" }, channel + 1)).clicked() {
                        let new = if app.model.unlinked { bits ^ point } else {
                            let wanted = if right == to_right { STRAIGHT } else { SWAPPED };
                            if bits == wanted { 0 } else { wanted }
                        };
                        app.model.set_mix_routes(*id, pair, new);
                    }
                }
            });
        }
    }
}

/// A label in a fixed-width column, left-aligned (as the matrices' row names).
fn left_label(ui: &mut egui::Ui, width: f32, text: impl Into<egui::WidgetText>) -> egui::Response {
    ui.allocate_ui_with_layout(Vec2::new(width, 24.0), egui::Layout::left_to_right(egui::Align::Center), |ui| {
        ui.set_min_size(Vec2::new(width, 24.0));
        ui.add(egui::Label::new(text).truncate())
    }).inner
}

// ---- Graph tab -----------------------------------------------------------------------------

fn graph(app: &mut App, ui: &mut egui::Ui) {
    ui.label(RichText::new("Drag a source onto a mix to move it there, a mix onto outputs to play it there. Dragged onto each other once more, two connected nodes come apart. Right-click a node to take connections away, double-click it for its effects.").small().color(secondary(ui)));
    let mut rects: std::collections::HashMap<String, egui::Rect> = Default::default();
    let mut edges: Vec<(String, String, Option<Color32>)> = Vec::new();
    egui::ScrollArea::both().show(ui, |ui| {
        ui.horizontal_top(|ui| {
            ui.spacing_mut().item_spacing.x = 120.0;
            ui.vertical(|ui| {
                ui.label(RichText::new("Sources").strong().color(secondary(ui)));
                let mut seen = Vec::new();
                for m in &app.model.mixes {
                    for s in &m.sources {
                        if s.kind == SourceKind::EverythingElse { continue; }
                        let key = app.model.source_name(&s.kind);
                        edges.push((format!("s:{key}"), format!("m:{}", m.id), rgb(m.color)));
                        if seen.contains(&key) { continue; }
                        seen.push(key.clone());
                        let r = node(ui, &key, &format!("{} FX", app.model.chain(app.model.source_chain(s.id)).len()), None, false);
                        rects.insert(format!("s:{key}"), r.rect);
                    }
                }
            });
            ui.vertical(|ui| {
                ui.label(RichText::new("Mixes").strong().color(secondary(ui)));
                for m in app.model.mixes.clone() {
                    let r = node(ui, &app.model.mix_name(m.id), &format!("{} FX", app.model.chain(ChainKey::Mix(m.id)).len()), rgb(m.color), app.model.new_app_mixes.contains(&m.id));
                    if r.double_clicked() { app.show_effects(ChainKey::Mix(m.id), None); }
                    rects.insert(format!("m:{}", m.id), r.rect);
                    for p in m.routes.keys() { edges.push((format!("m:{}", m.id), format!("p:{p}"), rgb(app.model.pair_color(*p)))); }
                }
                if ui.button("＋ New mix").clicked() { app.model.add_mix(); }
            });
            ui.vertical(|ui| {
                ui.label(RichText::new("Outputs").strong().color(secondary(ui)));
                for p in 0..app.model.pair_count() {
                    let r = node(ui, &app.model.pair_title(p), &format!("{} FX", app.model.chain(ChainKey::Pair(p)).len()), rgb(app.model.pair_color(p)), false);
                    if r.double_clicked() { app.show_effects(ChainKey::Pair(p), None); }
                    rects.insert(format!("p:{p}"), r.rect);
                }
            });
        });
        let painter = ui.painter();
        for (from, to, color) in &edges {
            if let (Some(a), Some(b)) = (rects.get(from), rects.get(to)) {
                let p0 = a.right_center();
                let p3 = b.left_center();
                let dx = (p3.x - p0.x) * 0.5;
                let curve = egui::epaint::CubicBezierShape::from_points_stroke([p0, p0 + Vec2::new(dx, 0.0), p3 - Vec2::new(dx, 0.0), p3], false, Color32::TRANSPARENT, Stroke::new(2.0, color.unwrap_or(widgets::accent(ui))));
                painter.add(curve);
            }
        }
    });
}

fn node(ui: &mut egui::Ui, title: &str, subtitle: &str, color: Option<Color32>, new_apps: bool) -> egui::Response {
    let _ = new_apps;
    let response = crate::theme::glass(ui, 12.0, 8.0, |ui| {
            ui.set_width(180.0);
            ui.horizontal(|ui| {
                ui.vertical(|ui| {
                    ui.label(RichText::new(title).strong());
                    ui.label(RichText::new(subtitle).small().color(secondary(ui)));
                });
                if new_apps { ui.label("\u{e010}"); }
            });
        })
        .response;
    // its color: a bar along its left edge
    if let Some(c) = color {
        let r = response.rect;
        ui.painter().line_segment([egui::pos2(r.left() + 3.0, r.top() + 8.0), egui::pos2(r.left() + 3.0, r.bottom() - 8.0)], Stroke::new(3.0, c));
    }
    response.interact(egui::Sense::click())
}

// ---- Rules tab -----------------------------------------------------------------------------

fn rules(app: &mut App, ui: &mut egui::Ui) {
    ui.label(RichText::new("What MasterChain does with an application on its own: leave it out of MasterChain (it plays as without it), or put it into a mix as soon as it plays – with a saved chain, if you like. A rule acts once each time the application starts, so taking it out of the mix by hand sticks. Applications without a rule go to the mixes chosen for them below.").color(secondary(ui)));
    egui::Frame::new().fill(ui.visuals().faint_bg_color).corner_radius(6.0).inner_margin(8.0).show(ui, |ui| {
        ui.horizontal(|ui| {
            ui.label("\u{e010}");
            ui.add_sized([180.0, 20.0], egui::Label::new(RichText::new("All other applications").strong()));
            let names: Vec<String> = app.model.new_app_mixes.iter().map(|m| app.model.mix_name(*m)).collect();
            ui.menu_button(format!("Into {}", names.join(", ")), |ui| {
                for (id, name) in app.model.mixes.iter().map(|m| (m.id, app.model.mix_name(m.id))).collect::<Vec<_>>() {
                    let mut on = app.model.new_app_mixes.contains(&id);
                    if ui.add_enabled(!(on && app.model.new_app_mixes.len() <= 1), egui::Checkbox::new(&mut on, name)).changed() { app.model.set_new_app_mix(id, on); }
                }
            });
        });
    });
    ui.add_space(6.0);
    ui.label(RichText::new("Defaults for new …").strong());
    let chains: Vec<String> = app.model.saved_chains.clone();
    let chain_pick = |ui: &mut egui::Ui, id: &str, label: &str, value: &mut Option<String>| {
        ui.horizontal(|ui| {
            ui.add_sized([180.0, 20.0], egui::Label::new(label));
            egui::ComboBox::from_id_salt(id).selected_text(value.clone().unwrap_or("No chain".into())).show_ui(ui, |ui| {
                ui.selectable_value(value, None, "No chain");
                for c in &chains { ui.selectable_value(value, Some(c.clone()), c); }
            });
        });
    };
    chain_pick(ui, "def-mix", "Mixes: their chain", &mut app.model.default_mix_chain);
    chain_pick(ui, "def-out", "Outputs: their chain", &mut app.model.default_output_chain);
    chain_pick(ui, "def-post", "Outputs: post-fader chain", &mut app.model.default_output_post_chain);
    ui.horizontal(|ui| {
        ui.add_sized([180.0, 20.0], egui::Label::new("Outputs: limiter"));
        let lim = app.model.default_output_limit;
        egui::ComboBox::from_id_salt("def-lim").selected_text(lim.map_or("Off".into(), |c| format!("{c:.1} dBFS"))).show_ui(ui, |ui| {
            ui.selectable_value(&mut app.model.default_output_limit, None, "Off");
            for c in [0.0f32, -0.3, -1.0, -3.0] { ui.selectable_value(&mut app.model.default_output_limit, Some(c), format!("{c:.1} dBFS")); }
        });
    });
    ui.add_space(6.0);
    ui.label(RichText::new("Rules for applications").strong());
    if app.model.rules.is_empty() { ui.label(RichText::new("No rules yet.").color(secondary(ui))); }
    let mixes: Vec<(Id, String)> = app.model.mixes.iter().map(|m| (m.id, app.model.mix_name(m.id))).collect();
    let mut remove = None;
    for (i, rule) in app.model.rules.iter_mut().enumerate() {
        ui.horizontal(|ui| {
            ui.checkbox(&mut rule.enabled, "").on_hover_text("Rule on or off");
            ui.add_sized([160.0, 20.0], egui::Label::new(&rule.app));
            let text = match rule.into { None => "Leave out of MasterChain".to_string(), Some(id) => format!("Into “{}”", mixes.iter().find(|m| m.0 == id).map(|m| m.1.clone()).unwrap_or("– mix deleted –".into())) };
            egui::ComboBox::from_id_salt(("rule", i)).selected_text(text).show_ui(ui, |ui| {
                ui.selectable_value(&mut rule.into, None, "Leave out of MasterChain");
                for (id, name) in &mixes { ui.selectable_value(&mut rule.into, Some(*id), format!("Into “{name}”")); }
            });
            if rule.into.is_some() {
                egui::ComboBox::from_id_salt(("rule-chain", i)).selected_text(rule.chain.clone().unwrap_or("Its own chain".into())).show_ui(ui, |ui| {
                    ui.selectable_value(&mut rule.chain, None, "Its own chain");
                    for c in ["Vocal", "Master warm", "Podcast voice"] { ui.selectable_value(&mut rule.chain, Some(c.to_string()), c); }
                }).response.on_hover_text("A saved chain the application gets in the mix (when its chain is still empty)");
            }
            if ui.small_button("\u{e4a6}").on_hover_text("Delete the rule").clicked() { remove = Some(i); }
        });
    }
    if let Some(i) = remove { app.model.rules.remove(i); }
    ui.menu_button("＋ Add a rule", |ui| {
        for a in app.model.running_apps.clone() {
            if !app.model.rules.iter().any(|r| r.app == a) && ui.button(&a).clicked() {
                let into = app.model.mixes.first().map(|m| m.id);
                app.model.rules.push(crate::model::Rule { app: a, enabled: true, into, chain: None });
                ui.close();
            }
        }
        ui.separator();
        let _ = ui.button("Other application…");
    });
}

/// MIDI learn on a control (its context menu): the next MIDI control moved is bound to it.
fn midi_learn_menu(app: &mut App, response: &egui::Response, target: String) {
    response.context_menu(|ui| {
        let bound: Vec<String> = app.model.midi_learned.iter().filter(|(_, t)| *t == target).map(|(c, _)| c.clone()).collect();
        if app.model.midi_learning.as_ref() == Some(&target) {
            ui.label(RichText::new("Move a MIDI control…").italics());
            if ui.button("Cancel").clicked() { app.model.midi_learning = None; ui.close(); }
            // the prototype has no MIDI: pretend one arrived
            if ui.button("(simulate: CC 1 ch 1)").clicked() {
                app.model.midi_learned.push(("CC 1 ch 1".into(), target.clone()));
                app.model.midi_learning = None;
                ui.close();
            }
        } else if ui.button("MIDI learn").clicked() {
            app.model.midi_learning = Some(target.clone());
        }
        for c in bound {
            if ui.button(format!("Forget {c}")).clicked() { app.model.midi_learned.retain(|(x, t)| !(x == &c && t == &target)); ui.close(); }
        }
    });
}
