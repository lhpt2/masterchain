//! The effects window (docs/ui-spec/effects-window.md).

use crate::app::App;
use crate::model::{ChainKey, DetailMode, EffectKind, Id};
use crate::widgets::{self, rgb, secondary};
use eframe::egui::{self, Color32, Pos2, RichText, Stroke, Vec2};

const EQ_BANDS: [&str; 10] = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"];

pub fn window(app: &mut App, ui: &mut egui::Ui) {
    let key = app.effects_chain;
    egui::Panel::top("fx-heading").show_separator_line(false).show(ui, |ui| {
        ui.add_space(8.0);
        crate::theme::glass(ui, 16.0, 10.0, |ui| heading(app, ui, key));
        ui.add_space(4.0);
    });
    // whose chain it is: its fader, as in the mixer (output volume, mix volume, source gain)
    egui::Panel::left("fx-owner").exact_size(84.0).show_separator_line(false).show(ui, |ui| {
        crate::theme::glass(ui, 16.0, 8.0, |ui| {
            // room below the fader for its buttons and the dB value
            let h = (ui.available_height() - 140.0).max(100.0);
            ui.vertical_centered(|ui| owner_fader(app, ui, key, h));
        });
    });
    egui::Panel::left("fx-chain").exact_size(270.0).show_separator_line(false).show(ui, |ui| {
        crate::theme::glass(ui, 16.0, 10.0, |ui| {
            ui.set_min_height(ui.available_height() - 24.0);
            sidebar(app, ui, key)
        });
    });
    egui::CentralPanel::default().show(ui, |ui| {
        crate::theme::glass(ui, 16.0, 12.0, |ui| {
            ui.set_min_size(ui.available_size() - Vec2::splat(26.0));
            egui::ScrollArea::vertical().show(ui, |ui| detail(app, ui, key));
        });
    });
    if app.browser_open {
        browser(app, ui, key);
    }
}

fn heading(app: &mut App, ui: &mut egui::Ui, key: ChainKey) {
    ui.horizontal(|ui| {
        let icon = match key { ChainKey::Pair(_) => "\u{e44a}", ChainKey::Mix(_) => "\u{e466}", ChainKey::Source(_) => "\u{e5da}", ChainKey::PairPost(_) | ChainKey::MixPost(_) => "\u{e3b4}" };
        ui.label(RichText::new(icon).size(24.0).color(secondary(ui)));
        ui.vertical(|ui| {
            let kind = match key {
                ChainKey::Pair(p) => format!("Effect chain of an output pair · Outputs {}", app.model.pair_label(p)),
                ChainKey::Mix(_) => "Effect chain of a mix (on the sum of its sources, before its pan and fader)".into(),
                ChainKey::Source(id) => {
                    let kind = app.model.source(id).map(|s| s.kind.clone());
                    let mixes: Vec<String> = app.model.mixes.iter().filter(|m| m.sources.iter().any(|s| Some(&s.kind) == kind.as_ref())).map(|m| app.model.mix_name(m.id)).collect();
                    format!("Effect chain of a mixer source · in {}", mixes.join(", "))
                }
                ChainKey::PairPost(p) => format!("Post-fader effects of Outputs {} (after the volume and limiter)", app.model.pair_label(p)),
                ChainKey::MixPost(_) => "Post-fader effects of a mix (after its fader, before its meters)".into(),
            };
            ui.label(RichText::new(kind).small().color(secondary(ui)));
            ui.horizontal(|ui| {
                let color = match key { ChainKey::Pair(p) => app.model.pair_color(p), ChainKey::Mix(m) | ChainKey::MixPost(m) => app.model.mix_color(m), ChainKey::PairPost(p) => app.model.pair_color(p), ChainKey::Source(_) => None };
                widgets::color_dot(ui, rgb(color));
                ui.label(RichText::new(app.model.chain_title(key)).size(18.0).strong());
            });
        });
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.menu_button("\u{e466} Mixes & sources", |ui| {
                ui.label(RichText::new("Mixes (on the sum of their sources)").small().color(secondary(ui)));
                for m in app.model.mixes.iter().map(|m| m.id).collect::<Vec<_>>() {
                    if ui.selectable_label(key == ChainKey::Mix(m), app.model.mix_name(m)).clicked() { app.show_effects(ChainKey::Mix(m), None); ui.close(); }
                }
                ui.separator();
                ui.label(RichText::new("Mixer sources").small().color(secondary(ui)));
                for k in app.model.all_chains().into_iter().filter(|k| matches!(k, ChainKey::Source(_))) {
                    if ui.selectable_label(key == k, app.model.chain_title(k)).clicked() { app.show_effects(k, None); ui.close(); }
                }
            }).response.on_hover_text("Show a mix's effect chain or a mixer source's");
            for p in (0..app.model.pair_count()).rev() {
                if ui.selectable_label(key == ChainKey::Pair(p), app.model.pair_label(p)).on_hover_text(app.model.pair_title(p)).clicked() {
                    app.show_effects(ChainKey::Pair(p), None);
                }
            }
            let mut auto = *app.model.auto_gain.get(&key).unwrap_or(&false);
            if ui.checkbox(&mut auto, "Auto gain").on_hover_text("Keeps the chain's output as loud as its input, so effects don't change the overall level").changed() {
                app.model.auto_gain.insert(key, auto);
            }
            let latency = app.model.latency(key);
            if latency >= 0.5 { ui.label(RichText::new(format!("{latency:.1} ms")).color(secondary(ui))); }
        });
    });
}

fn sidebar(app: &mut App, ui: &mut egui::Ui, key: ChainKey) {
    let bypassed = *app.model.chain_bypassed.get(&key).unwrap_or(&false);
    ui.horizontal(|ui| {
        if widgets::power(ui, !bypassed, "Click to bypass all effects of this chain.") { app.model.chain_bypassed.insert(key, !bypassed); }
        if bypassed { ui.label(RichText::new("Chain – bypassed").strong().color(Color32::RED)); } else { ui.label(RichText::new("Chain").color(secondary(ui))); }
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            ui.menu_button("Chains", |ui| {
                let _ = ui.button("Save chain…");
                ui.separator();
                ui.label(RichText::new("Load (replaces the chain)").small().color(secondary(ui)));
                for c in app.model.saved_chains.clone() { let _ = ui.button(c); }
                ui.menu_button("Append to the chain", |ui| { for c in app.model.saved_chains.clone() { let _ = ui.button(c); } });
                ui.menu_button("Delete", |ui| { for c in app.model.saved_chains.clone() { let _ = ui.button(c); } });
                ui.separator();
                let _ = ui.button("Show chains folder");
            }).response.on_hover_text("Save or load effect chains");
            ui.toggle_value(&mut app.model.show_gain_staging, "\u{e802}").on_hover_text("Show input/output gain and level meters for each effect");
        });
    });
    ui.separator();
    let slots: Vec<(Id, String, bool)> = app.model.chain(key).iter().map(|s| (s.id, s.name(), s.bypassed)).collect();
    if slots.is_empty() {
        ui.vertical_centered(|ui| {
            ui.label(RichText::new("No effects in this chain yet.").color(secondary(ui)));
            ui.label(RichText::new("Add one with ＋ (the plugin browser), or drag one here from another chain.").small().color(secondary(ui)));
        });
    }
    for (id, name, off) in slots {
        let selected = app.effects_slot == Some(id);
        egui::Frame::new().fill(if selected { widgets::accent(ui).gamma_multiply(0.35) } else { Color32::TRANSPARENT }).corner_radius(4.0).inner_margin(3.0).show(ui, |ui| {
            ui.horizontal(|ui| {
                if widgets::power(ui, !off, "Click to bypass this effect.") { if let Some(s) = app.model.slot_mut(key, id) { s.bypassed = !s.bypassed; } }
                let r = ui.add(egui::Label::new(if off { RichText::new(&name).strikethrough().color(secondary(ui)) } else { RichText::new(&name) }).truncate().sense(egui::Sense::click()));
                if r.clicked() { app.effects_slot = Some(id); }
                r.context_menu(|ui| {
                    if ui.button("Move up").clicked() { app.model.move_slot(key, id, -1); }
                    if ui.button("Move down").clicked() { app.model.move_slot(key, id, 1); }
                    ui.separator();
                    if ui.button("Replace…").clicked() { app.browser_open = true; }
                    ui.separator();
                    if ui.button("Remove from chain").clicked() { app.model.remove_slot(key, id); }
                });
            });
        });
    }
    if ui.button(RichText::new("\u{e3d6} Add an effect").color(widgets::accent(ui))).on_hover_text("Add an effect (the plugin browser)").clicked() { app.browser_open = true; }
    ui.with_layout(egui::Layout::bottom_up(egui::Align::Min), |ui| {
        ui.horizontal(|ui| {
            if ui.button("＋ Add").on_hover_text("Add effect").clicked() { app.browser_open = true; }
            if ui.button("−").on_hover_text("Remove from chain").clicked() { if let Some(id) = app.effects_slot { app.model.remove_slot(key, id); } }
            if ui.button("\u{e13c}").on_hover_text("Move up").clicked() { if let Some(id) = app.effects_slot { app.model.move_slot(key, id, -1); } }
            if ui.button("\u{e136}").on_hover_text("Move down").clicked() { if let Some(id) = app.effects_slot { app.model.move_slot(key, id, 1); } }
        });
        ui.separator();
        ui.label(RichText::new("Signal flow: routing → effects (top to bottom) → volume").small().color(secondary(ui)));
    });
}

fn mode_tabs(app: &mut App, ui: &mut egui::Ui) {
    ui.selectable_value(&mut app.model.detail_mode, DetailMode::Both, "Both");
    ui.selectable_value(&mut app.model.detail_mode, DetailMode::Controls, "Controls");
    ui.selectable_value(&mut app.model.detail_mode, DetailMode::Interface, "Interface");
}

fn detail(app: &mut App, ui: &mut egui::Ui, key: ChainKey) {
    let Some(id) = app.effects_slot.filter(|id| app.model.chain(key).iter().any(|s| s.id == *id)) else {
        ui.vertical_centered(|ui| ui.label(RichText::new("Select an effect to edit it.").color(secondary(ui))));
        return;
    };
    if app.model.show_gain_staging {
        gain_staging(app, ui, key, id);
        ui.separator();
    }
    let slot = app.model.chain(key).iter().find(|s| s.id == id).cloned().unwrap();
    let interface_height = (ui.available_height() - 60.0).max(160.0);
    // the same header for every effect: name · A/B · presets · mode tabs · open in window · reload · folder
    ui.horizontal(|ui| {
        match &slot.kind {
            EffectKind::Eq { .. } => { ui.heading("10-band EQ"); }
            EffectKind::Jsfx { name, author, .. } => { ui.heading(name); ui.label(RichText::new(author).color(secondary(ui))); }
            EffectKind::AudioUnit { name, maker, .. } => { ui.heading(name); ui.label(RichText::new(maker).color(secondary(ui))); }
        }
        ui.add_space(8.0);
        let b_shown = app.model.ab.get(&id).is_some_and(|ab| ab.1);
        let label = if app.model.ab.contains_key(&id) { if b_shown { "A / [B]" } else { "[A] / B" } } else { "A/B" };
        if ui.selectable_label(b_shown, label).on_hover_text("Compare two settings of this effect: switches between A and B (changes go to the one shown; B starts as a copy of A)").clicked() {
            app.model.toggle_ab(key, id);
        }
        ui.menu_button("Presets", |ui| {
            ui.label(RichText::new("Your presets").small().color(secondary(ui)));
            let _ = ui.button("Warm");
            ui.label(RichText::new("Factory presets").small().color(secondary(ui)));
            let _ = ui.button("Flat");
            ui.separator();
            let _ = ui.button("Save preset…");
            let _ = ui.button("Show presets folder");
        });
    });
    // second row: too little room beside a long name for everything
    ui.horizontal(|ui| {
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let _ = ui.small_button("\u{e24a}").on_hover_text(if matches!(slot.kind, EffectKind::Eq { .. }) { "Show the presets folder in Finder" } else { "Show the plugin's file in Finder" });
            if !matches!(slot.kind, EffectKind::Eq { .. }) {
                let _ = ui.small_button("\u{e036}").on_hover_text("Reload the plugin (its settings stay) – after editing its file, or when its interface is drawn wrongly");
            }
            let _ = ui.button("Open in window");
            mode_tabs(app, ui);
        });
    });
    if let EffectKind::Jsfx { path, .. } = &slot.kind { ui.label(RichText::new(path).small().color(secondary(ui))); }
    let mode = app.model.detail_mode;
    let share = if mode == DetailMode::Both && !app.model.controls_collapsed { 0.6 } else { 1.0 };
    if mode != DetailMode::Controls {
        let (rect, _) = ui.allocate_exact_size(Vec2::new(ui.available_width(), interface_height * share), egui::Sense::hover());
        match &slot.kind {
            EffectKind::Eq { gains, .. } => eq_curve(ui, rect, gains),
            _ => crate::mixer::plugin_preview(ui, rect, id, slot.bypassed),
        }
    }
    let controls = |app: &mut App, ui: &mut egui::Ui| controls(app, ui, key, id);
    match mode {
        DetailMode::Controls => controls(app, ui),
        DetailMode::Both => {
            let open = !app.model.controls_collapsed;
            if ui.add(egui::Button::new(RichText::new(format!("{} Controls", if open { "\u{e136}" } else { "\u{e13a}" })).strong().color(secondary(ui))).frame(false))
                .on_hover_text(if open { "Fold the controls away – more room for the interface" } else { "Show the controls" }).clicked() {
                app.model.controls_collapsed = open;
            }
            if open { controls(app, ui); }
        }
        DetailMode::Interface => {}
    }
}

fn controls(app: &mut App, ui: &mut egui::Ui, key: ChainKey, id: Id) {
    let Some(slot) = app.model.slot_mut(key, id) else { return };
    match &mut slot.kind {
        EffectKind::Eq { gains, qs, preamp } => {
            ui.horizontal(|ui| {
                for b in 0..10 {
                    ui.vertical(|ui| {
                        ui.label(RichText::new(format!("{:+.1}", gains[b])).small());
                        ui.add(egui::Slider::new(&mut gains[b], -12.0..=12.0).vertical().show_value(false).step_by(0.5));
                        ui.label(RichText::new(EQ_BANDS[b]).small());
                        widgets::knob(ui, &mut qs[b], 0.3, 10.0, 1.41, 22.0);
                        ui.label(RichText::new(format!("Q {:.2}", qs[b])).small().color(secondary(ui)));
                    });
                }
            });
            ui.horizontal(|ui| {
                ui.label("Preamp");
                ui.add(egui::Slider::new(preamp, -24.0..=12.0).suffix(" dB"));
                if ui.button("Reset").clicked() { *gains = [0.0; 10]; *preamp = 0.0; }
            });
        }
        EffectKind::Jsfx { sliders, .. } => {
            if sliders.is_empty() { ui.label(RichText::new("This plugin has no adjustable sliders.").color(secondary(ui))); }
            for (name, value, min, max) in sliders.iter_mut() {
                ui.horizontal(|ui| {
                    ui.add_sized([160.0, 18.0], egui::Label::new(name.as_str()).truncate());
                    ui.add(egui::Slider::new(value, *min..=*max));
                });
            }
            let _ = ui.button("Reset to defaults");
        }
        EffectKind::AudioUnit { params, .. } => {
            for (name, value) in params.iter_mut() {
                ui.horizontal(|ui| {
                    ui.add_sized([160.0, 18.0], egui::Label::new(name.as_str()));
                    ui.add(egui::Slider::new(value, 0.0..=1.0));
                });
            }
        }
    }
}

fn gain_staging(app: &mut App, ui: &mut egui::Ui, key: ChainKey, id: Id) {
    let now = app.now();
    let level = app.model.level(id, now);
    let Some(slot) = app.model.slot_mut(key, id) else { return };
    ui.horizontal(|ui| {
        ui.vertical(|ui| {
            ui.label(RichText::new("In").small());
            widgets::knob(ui, &mut slot.input_db, -24.0, 24.0, 0.0, 28.0).on_hover_text("Gain in dB. Drag up or down or scroll (⌥: fine), double-click for 0 dB.");
            ui.label(RichText::new(format!("{:+.1} dB", slot.input_db)).small());
        });
        if ui.button("Out = In").on_hover_text("Level match: sets Out once so the effect is as loud as its input (measured over the last few seconds). Auto gain, in contrast, corrects the whole chain all the time.").clicked() {
            slot.output_db = -slot.input_db;
        }
        ui.vertical(|ui| {
            ui.add(egui::ProgressBar::new(level.min(1.0)).desired_width(160.0).text(format!("In {:.1}", 20.0 * level.max(1e-6).log10())));
            ui.add(egui::ProgressBar::new((level * 0.9).min(1.0)).desired_width(160.0).text("Out"));
        });
        ui.vertical(|ui| {
            ui.label(RichText::new("Dry/Wet").small());
            let mut wet = slot.wet * 100.0;
            if widgets::knob(ui, &mut wet, 0.0, 100.0, 100.0, 28.0).changed() { slot.wet = wet / 100.0; }
            ui.label(RichText::new(format!("{} %", wet.round())).small());
        });
        ui.vertical(|ui| {
            ui.label(RichText::new("Out").small());
            widgets::knob(ui, &mut slot.output_db, -24.0, 24.0, 0.0, 28.0);
            ui.label(RichText::new(format!("{:+.1} dB", slot.output_db)).small());
        });
    });
}

fn eq_curve(ui: &egui::Ui, rect: egui::Rect, gains: &[f32; 10]) {
    let painter = ui.painter_at(rect);
    painter.rect_filled(rect, 4.0, Color32::from_gray(14));
    let y = |db: f32| rect.center().y - db / 12.0 * rect.height() * 0.45;
    for db in [-6.0, 0.0, 6.0] {
        painter.line_segment([Pos2::new(rect.left(), y(db)), Pos2::new(rect.right(), y(db))], Stroke::new(1.0, Color32::from_gray(if db == 0.0 { 70 } else { 40 })));
    }
    let points: Vec<Pos2> = (0..=100).map(|i| {
        let x = i as f32 / 100.0;
        let band = x * 9.0;
        let (a, b) = (band.floor() as usize, (band.ceil() as usize).min(9));
        let t = band - band.floor();
        let db = gains[a] * (1.0 - t) + gains[b] * t;
        Pos2::new(rect.left() + x * rect.width(), y(db))
    }).collect();
    painter.add(egui::Shape::line(points, Stroke::new(2.0, Color32::from_rgb(110, 200, 120))));
}

fn browser(app: &mut App, ui: &mut egui::Ui, key: ChainKey) {
    let mut open = true;
    let mut chosen = None;
    egui::Window::new("Add effect").open(&mut open).collapsible(false).default_size([760.0, 480.0]).show(ui.ctx(), |ui| {
        ui.horizontal(|ui| {
            ui.add(egui::TextEdit::singleline(&mut app.browser_query).hint_text("Search by name, manufacturer, folder or tag").desired_width(400.0));
            let _ = ui.small_button("\u{e036}").on_hover_text("Look for plugins again (JSFX folders, Audio Units – e.g. after installing one)");
        });
        ui.horizontal_top(|ui| {
            ui.vertical(|ui| {
                ui.set_width(170.0);
                for c in ["\u{e46a} Favorites (2)", "All plugins", "Built-in", "JS", "  All JS (128)", "  Analysis (12)", "  EQ (20)", "AU", "  All AU (34)", "  Softube (6)"] {
                    let _ = ui.selectable_label(c == "All plugins", c);
                }
            });
            ui.separator();
            ui.vertical(|ui| {
                let plugins: [(&str, &str, &str); 6] = [("Built-in", "10-band EQ", "MasterChain"), ("JS", "ReEQ – Parametric Graphic Equalizer", "Geraint Luff"), ("JS", "Lexikan 2 (Tukan)", "Tukan Studios"),
                    ("JS", "Loudness Meter", "Geraint Luff"), ("AU", "BritChannel", "Softube"), ("AU", "AUDelay", "Apple")];
                let q = app.browser_query.to_lowercase();
                for (format, name, maker) in plugins.iter().filter(|p| q.is_empty() || p.1.to_lowercase().contains(&q) || p.2.to_lowercase().contains(&q)) {
                    ui.horizontal(|ui| {
                        ui.label(RichText::new(*format).small().color(secondary(ui)));
                        if ui.selectable_label(false, *name).double_clicked() { chosen = Some((*format, *name, *maker)); }
                        let _ = ui.small_button("\u{e46a}").on_hover_text("Add to favorites");
                        ui.label(RichText::new(*maker).small().color(secondary(ui)));
                    });
                }
            });
        });
        ui.separator();
        ui.horizontal(|ui| {
            let _ = ui.checkbox(&mut true.clone(), "Hide Apple's Audio Units");
            let _ = ui.checkbox(&mut false.clone(), "Only audio effects");
        });
        ui.label(RichText::new("Double-click a plugin to add it.").small().color(secondary(ui)));
    });
    if let Some((format, name, maker)) = chosen {
        let kind = match format {
            "Built-in" => EffectKind::Eq { gains: [0.0; 10], qs: [1.41; 10], preamp: 0.0 },
            "AU" => EffectKind::AudioUnit { name: name.into(), maker: maker.into(), params: vec![("Mix".into(), 0.5)] },
            _ => EffectKind::Jsfx { name: name.into(), author: maker.into(), path: format!("~/Effects/{name}.jsfx"), sliders: vec![("Amount".into(), 0.5, 0.0, 1.0)], graphics: true },
        };
        let id = app.model.add_effect(key, kind);
        app.effects_slot = Some(id);
        open = false;
    }
    app.browser_open = open;
}

/// The fader of whose chain it is (left of the chain list), as in the mixer.
fn owner_fader(app: &mut App, ui: &mut egui::Ui, key: ChainKey, height: f32) {
    let red = Color32::from_rgb(220, 70, 60);
    match key {
        ChainKey::Pair(p) | ChainKey::PairPost(p) => {
            let level = app.model.pairs[p].level;
            let mut db = if level <= 0.0 { -60.0 } else { (20.0 * level.log10()).max(-60.0) };
            if widgets::fader(ui, &mut db, -60.0, 0.0, red, height, "Volume of the outputs").changed() {
                app.model.pairs[p].level = if db <= -60.0 { 0.0 } else { 10f32.powf(db / 20.0) };
            }
            let pair = &mut app.model.pairs[p];
            if widgets::letter_button(ui, "M", pair.muted, Color32::from_rgb(230, 120, 60), "Mute") { pair.muted = !pair.muted; }
            ui.toggle_value(&mut pair.mono, "Mono");
            ui.label(RichText::new(widgets::db_text(db, -60.0)).small());
        }
        ChainKey::Mix(id) | ChainKey::MixPost(id) => {
            if let Some(m) = app.model.mix_mut(id) {
                let mut db = m.volume_db;
                widgets::fader(ui, &mut db, -60.0, 12.0, red, height, "Volume of the mix");
                m.volume_db = db;
                if widgets::letter_button(ui, "M", m.muted, Color32::from_rgb(230, 120, 60), "Mute") { m.muted = !m.muted; }
                if widgets::letter_button(ui, "S", m.solo, Color32::from_rgb(230, 210, 60), "Solo") { m.solo = !m.solo; }
                ui.label(RichText::new(widgets::db_text(db, -60.0)).small());
            }
        }
        ChainKey::Source(id) => {
            let mut gain = *app.model.source_input_gain.get(&id).unwrap_or(&0.0);
            widgets::fader(ui, &mut gain, -60.0, 12.0, red, height, "The source's input gain");
            app.model.source_input_gain.insert(id, gain);
            ui.label(RichText::new(widgets::db_text(gain, -60.0)).small());
        }
    }
}
