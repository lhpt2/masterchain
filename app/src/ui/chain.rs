//! The FX window, rack and effect views.

use super::*;

impl App {
    /// The effects window (docs/ui-spec/effects-window.md): a heading with whose chain it is
    /// and the outputs, then the output's fader, its chain and the selected effect.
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
            self.chain_body(ui, pair, selected);
        });
    }

    /// The effects window's content: heading, fader, chain, the selected effect.
    pub(super) fn chain_body(&mut self, ui: &mut egui::Ui, pair: usize, selected: Option<Uuid>) {
        let appearance = self.snapshot.appearance;
        {
            theme::panel(ui, &appearance, |ui| {
                ui.set_width(ui.available_width());
                self.chain_heading(ui, pair);
            });
            ui.add_space(6.0);
            let height = ui.available_height();
            ui.horizontal_top(|ui| {
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(64.0);
                    ui.set_height(height - 16.0);
                    ui.vertical_centered(|ui| self.owner_fader(ui, pair, height - 110.0));
                });
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(260.0);
                    ui.set_height(height - 16.0);
                    ui.vertical(|ui| self.chain_sidebar(ui, pair, selected));
                });
                theme::panel(ui, &appearance, |ui| {
                    ui.set_width(ui.available_width());
                    ui.set_height(height - 16.0);
                    ui.vertical(|ui| self.effect_detail(ui, pair, selected));
                });
            });
        }
    }

    /// The selected effect of a chain (kept valid: the chosen one, else the first).
    pub(super) fn chain_selection(&mut self, pair: usize) -> Option<Uuid> {
        let chain = &self.model.chains[pair];
        let selected = self.selected.get(&pair).copied().filter(|id| chain.iter().any(|s| s.id == *id)).or(chain.first().map(|s| s.id));
        match selected {
            Some(id) => self.selected.insert(pair, id),
            None => self.selected.remove(&pair),
        };
        selected
    }

    /// Whose chain it is, and the chains to switch to (as on the Mac): the output pairs'
    /// chains, and a menu of the mixes', the sources' and the post-fader chains.
    fn chain_heading(&mut self, ui: &mut egui::Ui, pair: usize) {
        let owner = self.lent_mix.and_then(|k| self.chain_owner(&self.chain_keys[k]));
        let (icon, what, name) = match owner {
            Some(mixer::Owner::Mix(m)) => (look::icon::STACK.to_string(), "Effect chain of a mix (on the sum of its sources, before its pan and fader)".to_string(), self.model.mix_name(m)),
            Some(mixer::Owner::MixPost(m)) => (look::icon::STACK.to_string(), "Post-fader chain of a mix (after its volume, on what it plays out)".to_string(), format!("{} post-fader", self.model.mix_name(m))),
            Some(mixer::Owner::PairPost(p)) => (look::icon::SPEAKER_HIFI.to_string(), format!("Post-fader chain of an output pair · Outputs {}", self.model.pair_label(p)), format!("{} post-fader", self.model.pair_label(p))),
            Some(mixer::Owner::Source(m, s)) => {
                let source = &self.model.mixes[m].sources[s];
                let (name, icon, _) = mixer::source_label(&source.kind, &[]);
                let key = source.chain_key();
                if matches!(source.kind, masterchain_core::mixer::SourceKind::Others {}) {
                    (icon.to_string(), "Effect chain of everything else (what plays in no mix of its own)".to_string(), name)
                } else {
                    let mixes: Vec<String> = self.model.mixes.iter().enumerate().filter(|(_, x)| x.sources.iter().any(|y| y.chain_key() == key)).map(|(i, _)| self.model.mix_name(i)).collect();
                    (icon.to_string(), format!("Effect chain of a mixer source · in {}", mixes.join(", ")), name)
                }
            }
            None => (look::icon::SPEAKER_HIFI.to_string(), format!("Effect chain of an output pair · Outputs {}", self.model.pair_label(pair)), format!("Outputs {}", self.model.pair_label(pair))),
        };
        let shown_pair = if self.lent_mix.is_none() { Some(pair) } else { None };
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 12.0;
            ui.label(egui::RichText::new(icon).size(26.0).color(widgets::secondary(ui)));
            ui.vertical(|ui| {
                ui.spacing_mut().item_spacing.y = 1.0;
                ui.label(egui::RichText::new(what).small().color(widgets::secondary(ui)));
                ui.add(egui::Label::new(egui::RichText::new(&name).size(18.0).strong()).truncate());
            });
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                self.chains_menu(ui);
                egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.5)).corner_radius(7.0).inner_margin(2.0).show(ui, |ui| {
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 2.0;
                        for p in (0..self.model.pair_count()).rev() {
                            let button = egui::Button::selectable(shown_pair == Some(p), self.model.pair_label(p)).min_size(egui::vec2(52.0, 22.0));
                            if ui.add(button).on_hover_text(format!("Outputs {}", self.model.pair_label(p))).clicked() && shown_pair != Some(p) {
                                self.open(View::Chain(p));
                            }
                        }
                    });
                })
                .response
                .on_hover_text("The output pairs' chains");
                ui.label(egui::RichText::new("Outputs").color(widgets::secondary(ui)));
                let ms = self.chain_latency_ms(&self.model.chains[pair]);
                latency_badge(ui, ms);
            });
        });
    }

    /// "Mixes, sources & post-fader": every other chain to show in this window.
    fn chains_menu(&mut self, ui: &mut egui::Ui) {
        let current = self.lent_mix.map(|k| self.chain_keys[k].clone());
        let mixes: Vec<(String, String)> = self.model.mixes.iter().enumerate().map(|(m, x)| (x.chain_key(), self.model.mix_name(m))).collect();
        let mut sources: Vec<(String, String)> = Vec::new();
        let mut others = None;
        for mix in &self.model.mixes {
            for source in &mix.sources {
                let key = source.chain_key();
                if matches!(source.kind, masterchain_core::mixer::SourceKind::Others {}) {
                    others = Some(key);
                } else if !sources.iter().any(|(k, _)| *k == key) {
                    sources.push((key, mixer::source_label(&source.kind, &[]).0));
                }
            }
        }
        let posts: Vec<(String, String)> = (0..self.model.pair_count())
            .map(|p| (format!("post:{p}"), format!("{} post-fader", self.model.pair_label(p))))
            .chain(self.model.mixes.iter().enumerate().map(|(m, x)| (x.post_chain_key(), format!("{} post-fader", self.model.mix_name(m)))))
            .collect();
        let mut chosen = None;
        ui.menu_button(egui::RichText::new(look::icon::STACK).size(16.0), |ui| {
            for (title, list) in [("Mixes (on the sum of their sources)", &mixes), ("Mixer sources", &sources), ("Post-fader (after the volume)", &posts)] {
                if list.is_empty() {
                    continue;
                }
                ui.label(egui::RichText::new(title).small().strong());
                for (key, name) in list {
                    if ui.selectable_label(current.as_deref() == Some(key.as_str()), name).clicked() {
                        chosen = Some(key.clone());
                        ui.close();
                    }
                }
                ui.separator();
            }
            if let Some(key) = &others {
                if ui.selectable_label(current.as_deref() == Some(key.as_str()), "Everything else").on_hover_text("What plays in no mix of its own").clicked() {
                    chosen = Some(key.clone());
                    ui.close();
                }
            }
        })
        .response
        .on_hover_text("Show a mix's effect chain, a mixer source's or an output's post-fader chain");
        if let Some(key) = chosen {
            self.open_key_chain(&key);
        }
    }

    /// Pre | Post: the chain before the fader and the one after it, of the same output or mix.
    fn pre_post_toggle(&mut self, ui: &mut egui::Ui, pair: usize) {
        let owner = self.lent_mix.and_then(|k| self.chain_owner(&self.chain_keys[k]));
        let (pre, post, is_post): (View, String, bool) = match owner {
            None => (View::Chain(pair), format!("post:{pair}"), false),
            Some(mixer::Owner::PairPost(p)) => (View::Chain(p), String::new(), true),
            Some(mixer::Owner::Mix(m)) => (View::Effects, self.model.mixes[m].post_chain_key(), false),
            Some(mixer::Owner::MixPost(m)) => (View::Effects, self.model.mixes[m].chain_key(), true),
            Some(mixer::Owner::Source(..)) => return,
        };
        let mut go_pre = false;
        let mut go_post = false;
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 0.0;
            go_post = ui.add(egui::Button::selectable(is_post, egui::RichText::new("Post").small())).clicked() && !is_post;
            go_pre = ui.add(egui::Button::selectable(!is_post, egui::RichText::new("Pre").small())).clicked() && is_post;
        })
        .response
        .on_hover_text("The chain before the fader (Pre) or after it (Post: a meter, say)");
        if go_post {
            self.open_key_chain(&post);
        } else if go_pre {
            match pre {
                View::Chain(p) => self.open(View::Chain(p)),
                _ => self.open_key_chain(&post),
            }
        }
    }

    /// The output's own fader in dB with its meters (as on the Mac: beside its chain), mute,
    /// its level.
    fn owner_fader(&mut self, ui: &mut egui::Ui, pair: usize, height: f32) {
        let accent = widgets::accent(ui);
        if let Some(owner) = self.lent_mix.and_then(|k| self.chain_owner(&self.chain_keys[k])) {
            if let mixer::Owner::PairPost(p) = owner {
                // The output's own fader.
                let lent = self.lent_mix.take();
                self.owner_fader(ui, p, height);
                self.lent_mix = lent;
                return;
            }
            let (mixer::Owner::Mix(m) | mixer::Owner::MixPost(m)) = owner else {
                // A source: its input gain (before the chain).
                let key = self.chain_keys[self.lent_mix.unwrap_or(0)].clone();
                let mut db = self.model.input_gains.get(&key).copied().unwrap_or(0.0) as f32;
                if widgets::fader(ui, &mut db, -24.0, 24.0, accent, height.max(100.0), "Input gain of the source, before its chain.").changed() {
                    self.model.input_gains.insert(key, db as f64);
                    self.edited = true;
                }
                ui.label(egui::RichText::new(format!("{db:+.1} dB")).small().monospace().color(widgets::secondary(ui)));
                return;
            };
            let mix = &mut self.model.mixes[m];
            let icon = egui::RichText::new(if mix.muted { look::icon::SPEAKER_OFF } else { look::icon::SPEAKER });
            let icon = if mix.muted { icon.color(egui::Color32::from_rgb(255, 69, 58)) } else { icon };
            if ui.add(egui::Button::new(icon).frame(false)).on_hover_text(if mix.muted { "Unmute" } else { "Mute" }).clicked() {
                mix.muted = !mix.muted;
                self.edited = true;
            }
            let mut db = mix.volume_db as f32;
            if widgets::fader(ui, &mut db, -60.0, 12.0, accent, height.max(100.0), "Volume of the mix.").changed() {
                mix.volume_db = db as f64;
                self.edited = true;
            }
            ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small().monospace().color(widgets::secondary(ui)));
            let _ = pair;
            return;
        }
        let levels = [self.meters.get(2 * pair).copied().unwrap_or(0.0), self.meters.get(2 * pair + 1).copied().unwrap_or(0.0)];
        let volume = &mut self.model.volumes[pair];
        let icon = egui::RichText::new(if volume.muted { look::icon::SPEAKER_OFF } else { look::icon::SPEAKER });
        let icon = if volume.muted { icon.color(egui::Color32::from_rgb(255, 69, 58)) } else { icon };
        if ui.add(egui::Button::new(icon).frame(false)).on_hover_text(if volume.muted { "Unmute" } else { "Mute" }).clicked() {
            volume.muted = !volume.muted;
            self.edited = true;
        }
        let gain = gain_for_level(volume.level);
        let mut db = if gain <= 0.0 { -60.0 } else { (20.0 * gain.log10()).max(-60.0) };
        let height = height.max(100.0);
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 3.0;
            if widgets::fader(ui, &mut db, -60.0, 0.0, accent, height, "Volume of this output.").changed() {
                volume.level = if db <= -60.0 { 0.0 } else { 10f64.powf(db as f64 / 20.0).sqrt() };
                self.edited = true;
            }
            for level in levels {
                let (rect, _) = ui.allocate_exact_size(egui::vec2(4.0, height), egui::Sense::hover());
                ui.painter().rect_filled(rect, 2.0, ui.visuals().extreme_bg_color);
                let fill = (level.max(1e-6).log10() * 20.0 / 60.0 + 1.0).clamp(0.0, 1.0);
                let top = rect.bottom() - rect.height() * fill;
                let color = if volume.muted { ui.visuals().weak_text_color() } else { egui::Color32::from_rgb(48, 209, 88) };
                ui.painter().rect_filled(egui::Rect::from_min_max(egui::pos2(rect.left(), top), rect.right_bottom()), 2.0, color);
            }
        });
        ui.label(egui::RichText::new(widgets::db_text(db, -60.0)).small().monospace().color(widgets::secondary(ui)));
    }

    /// The chain: on/off, gain staging, chain presets; the effects; add, remove, move.
    fn chain_sidebar(&mut self, ui: &mut egui::Ui, pair: usize, selected: Option<Uuid>) {
        ui.spacing_mut().item_spacing.y = 8.0;
        ui.horizontal(|ui| {
            let on = !self.model.chain_bypassed[pair];
            let empty = self.model.chains[pair].is_empty();
            if ui.add_enabled_ui(!empty, |ui| widgets::power(ui, on, if on { "Click to bypass all effects of this pair." } else { "Effects of this pair are bypassed. Click to turn them on." })).inner {
                self.model.chain_bypassed[pair] = on;
                self.edited = true;
            }
            if on {
                ui.label(egui::RichText::new("Chain").color(widgets::secondary(ui)));
            } else {
                ui.label(egui::RichText::new("Bypassed").strong().color(egui::Color32::from_rgb(255, 69, 58))).on_hover_text("The whole chain is bypassed");
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                self.chain_menu(ui, pair);
                self.pre_post_toggle(ui, pair);
                ui.toggle_value(&mut self.gain_staging, look::icon::FADERS).on_hover_text("Show input/output gain and dry/wet for each effect");
                if ui.small_button(look::icon::COLUMNS).on_hover_text("Rack: all effects side by side").clicked() {
                    self.open(View::Rack(pair));
                }
            });
        });
        self.preset_bar(ui, pair);
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        let mut add = false;
        let list_height = ui.available_height() - 74.0;
        egui::ScrollArea::vertical().id_salt(("chain", pair)).auto_shrink(false).max_height(list_height).show(ui, |ui| {
            ui.spacing_mut().item_spacing.y = 2.0;
            if self.model.chains[pair].is_empty() {
                ui.add_space(20.0);
                ui.vertical_centered(|ui| {
                    ui.label("No effects in this chain yet.");
                    ui.label(egui::RichText::new("Add one with ＋ (the plugin browser).").small().color(widgets::secondary(ui)));
                });
            }
            for (index, slot) in self.model.chains[pair].iter().enumerate() {
                let failed = self.snapshot.plugins.iter().any(|p| p.slot == slot.id && p.error.is_some()) || !slot_available(slot);
                let is_selected = selected == Some(slot.id);
                let frame = egui::Frame::new()
                    .fill(if is_selected { widgets::accent(ui).gamma_multiply(0.55) } else { egui::Color32::TRANSPARENT })
                    .corner_radius(6.0)
                    .inner_margin(egui::Margin::symmetric(6, 3));
                let row = frame
                    .show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        ui.horizontal(|ui| {
                            if widgets::power(ui, !slot.bypassed, if slot.bypassed { "Click to turn this effect on." } else { "Click to bypass this effect." }) {
                                action = Some(FxAction::Bypass(index));
                            }
                            let icon = if failed {
                                egui::RichText::new(look::icon::WARNING).color(egui::Color32::from_rgb(255, 159, 10))
                            } else if matches!(slot.kind, EffectKind::Eq { .. }) {
                                egui::RichText::new(look::icon::SLIDERS)
                            } else {
                                egui::RichText::new(look::icon::SQUARES)
                            };
                            ui.label(icon);
                            let mut text = egui::RichText::new(slot_title(slot));
                            if slot.bypassed || chain_off {
                                text = text.color(widgets::secondary(ui));
                            }
                            if slot.bypassed {
                                text = text.strikethrough();
                            }
                            ui.add(egui::Label::new(text).truncate());
                        });
                    })
                    .response
                    .interact(egui::Sense::click());
                if row.clicked() {
                    action = Some(FxAction::Open(slot.id));
                }
                row.context_menu(|ui| {
                    if index > 0 && ui.button("Move up").clicked() {
                        action = Some(FxAction::Swap(index - 1));
                    }
                    if index + 1 < self.model.chains[pair].len() && ui.button("Move down").clicked() {
                        action = Some(FxAction::Swap(index));
                    }
                    ui.separator();
                    if ui.button("Replace…").clicked() {
                        action = Some(FxAction::Replace(index));
                    }
                    ui.separator();
                    if ui.button("Remove from chain").clicked() {
                        action = Some(FxAction::Remove(index));
                    }
                });
            }
            if self.model.chains[pair].len() < masterchain_core::effects::MAX_SLOTS_PER_PAIR {
                ui.add_space(6.0);
                let accent = widgets::accent(ui);
                let button = egui::Button::new(egui::RichText::new(format!("{}  Add an effect (or double-click here)", look::icon::PLUS_CIRCLE)).color(accent)).fill(accent.gamma_multiply(0.15));
                if ui.add(button).clicked() {
                    add = true;
                }
            }
            // The empty area below: double-click adds, right-click offers the add menu.
            let rest = ui.allocate_response(egui::vec2(ui.available_width(), ui.available_height().max(20.0)), egui::Sense::click());
            if rest.double_clicked() {
                add = true;
            }
            rest.on_hover_text("Double-click the empty space to add an effect").context_menu(|ui| {
                if ui.button("Add effect…").clicked() {
                    add = true;
                    ui.close();
                }
                if ui.button("Add 10-band EQ").clicked() {
                    if let Some(id) = self.model.add_eq(pair) {
                        self.edited = true;
                        self.selected.insert(pair, id);
                    }
                    ui.close();
                }
            });
        });
        ui.label(egui::RichText::new("Signal flow: routing → effects (top to bottom) → volume").small().color(widgets::secondary(ui)));
        ui.separator();
        let index = selected.and_then(|id| self.model.chains[pair].iter().position(|s| s.id == id));
        let count = self.model.chains[pair].len();
        ui.horizontal(|ui| {
            if ui.button(format!("{} Add", look::icon::PLUS)).on_hover_text("Add effect").clicked() {
                add = true;
            }
            if ui.add_enabled(index.is_some(), egui::Button::new(look::icon::MINUS)).on_hover_text("Remove from chain").clicked() {
                action = index.map(FxAction::Remove);
            }
            if ui.add_enabled(index.is_some_and(|i| i > 0), egui::Button::new(look::icon::CARET_UP)).on_hover_text("Move up").clicked() {
                action = index.map(|i| FxAction::Swap(i - 1));
            }
            if ui.add_enabled(index.is_some_and(|i| i + 1 < count), egui::Button::new(look::icon::CARET_DOWN)).on_hover_text("Move down").clicked() {
                action = index.map(FxAction::Swap);
            }
        });
        if add {
            self.open_browser(pair);
        }
        match action {
            Some(FxAction::Open(id)) => {
                self.selected.insert(pair, id);
            }
            other => self.apply_fx_action(pair, other),
        }
    }

    /// The selected effect: header (name, presets, mode tabs, own window, folder), gain
    /// staging if shown, then its interface and/or controls.
    fn effect_detail(&mut self, ui: &mut egui::Ui, pair: usize, selected: Option<Uuid>) {
        let Some(index) = selected.and_then(|id| self.model.chains[pair].iter().position(|s| s.id == id)) else {
            ui.centered_and_justified(|ui| ui.weak("Select an effect to edit it."));
            return;
        };
        let slot = self.model.chains[pair][index].clone();
        let plugin = self.plugin(slot.id).cloned();
        let is_eq = matches!(slot.kind, EffectKind::Eq { .. });
        let has_both = is_eq || plugin.as_ref().is_some_and(|p| p.gfx.is_some() && !p.sliders.is_empty());
        ui.horizontal(|ui| {
            ui.label(egui::RichText::new(if is_eq { "10-band EQ".to_string() } else { slot_title(&slot) }).size(16.0).strong());
            if let Some(author) = plugin.as_ref().map(|p| p.author.clone()).filter(|a| !a.is_empty()) {
                ui.label(egui::RichText::new(author).color(widgets::secondary(ui)));
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if let EffectKind::Jsfx { path, .. } = &slot.kind {
                    if ui.small_button(look::icon::FOLDER).on_hover_text("Show the plugin's file in the file manager").clicked() {
                        let folder = std::path::Path::new(path).parent().map(|p| p.to_path_buf()).unwrap_or_default();
                        let _ = std::process::Command::new("xdg-open").arg(folder).spawn();
                    }
                }
                self.plugin_window_button(ui, pair, index);
                self.process_toggle(ui, pair, index);
                if has_both {
                    egui::Frame::new().fill(ui.visuals().extreme_bg_color.gamma_multiply(0.5)).corner_radius(7.0).inner_margin(2.0).show(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 2.0;
                            for (mode, label) in [(2u8, "Both"), (1, "Controls"), (0, "Interface")] {
                                ui.selectable_value(&mut self.detail_mode, mode, label);
                            }
                        });
                    })
                    .response
                    .on_hover_text("The plugin's own interface, its controls, or both (the interface above, the controls below)");
                }
                self.effect_presets(ui, pair, index);
                self.ab_button(ui, pair, index);
            });
        });
        if let EffectKind::Jsfx { path, .. } = &slot.kind {
            ui.add(egui::Label::new(egui::RichText::new(path).small().color(widgets::secondary(ui))).truncate().selectable(true));
        }
        if self.gain_staging {
            ui.separator();
            self.gain_staging_strip(ui, pair, index);
        }
        ui.separator();
        let mode = if has_both { self.detail_mode } else { 2 };
        egui::ScrollArea::vertical().id_salt(("effect", pair)).auto_shrink(false).show(ui, |ui| {
            if is_eq {
                let EffectKind::Eq { profile_id } = slot.kind else { return };
                let Some(profile) = self.model.profiles.get_mut(&profile_id) else { return };
                if mode != 1 {
                    let height = if mode == 0 { ui.available_height().max(110.0) } else { 160.0 };
                    eq_curve(ui, profile, height);
                }
                if mode != 0 {
                    ui.add_space(8.0);
                    self.edited |= eq_editor(ui, profile);
                }
            } else {
                self.plugin_panel_mode(ui, pair, index, mode);
            }
        });
    }

    /// In, Dry/Wet and Out of the selected effect as knobs.
    fn gain_staging_strip(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = &mut self.model.chains[pair][index];
        ui.horizontal(|ui| {
            ui.spacing_mut().item_spacing.x = 18.0;
            let knob = |ui: &mut egui::Ui, label: &str, value: &mut f32, min: f32, max: f32, default: f32, text: String, help: &str| -> bool {
                ui.vertical_centered(|ui| {
                    ui.set_width(56.0);
                    ui.label(egui::RichText::new(label).small().color(widgets::secondary(ui)));
                    let changed = widgets::knob(ui, value, min, max, default, 34.0).on_hover_text(help).changed();
                    ui.label(egui::RichText::new(text).small().monospace());
                    changed
                })
                .inner
            };
            let mut input = slot.input_gain as f32;
            if knob(ui, "In", &mut input, -24.0, 24.0, 0.0, format!("{:+.1} dB", slot.input_gain), "Gain in dB before the effect. Drag up or down or scroll, double-click for 0 dB.") {
                slot.input_gain = (input as f64 * 2.0).round() / 2.0;
                self.edited = true;
            }
            let mut wet = slot.wet.unwrap_or(1.0) as f32;
            let wet_text = format!("{:.0}%", wet * 100.0);
            if knob(ui, "Dry/Wet", &mut wet, 0.0, 1.0, 1.0, wet_text, "How much of the effect is heard (double-click: 100 %)") {
                slot.wet = Some(wet as f64);
                self.edited = true;
            }
            let mut output = slot.output_gain as f32;
            if knob(ui, "Out", &mut output, -24.0, 24.0, 0.0, format!("{:+.1} dB", slot.output_gain), "Gain in dB after the effect. Drag up or down or scroll, double-click for 0 dB.") {
                slot.output_gain = (output as f64 * 2.0).round() / 2.0;
                self.edited = true;
            }
        });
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
    /// The effects window: the plugin's interface (0), controls (1) or both (2).
    fn plugin_panel_mode(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, mode: u8) {
        self.plugin_panel_inner(ui, pair, index, true, Some(mode));
    }

    pub(super) fn plugin_panel(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, fill: bool) {
        self.plugin_panel_inner(ui, pair, index, fill, None);
    }

    fn plugin_panel_inner(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, fill: bool, mode: Option<u8>) {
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
        if let (Some(size), Some(mode)) = (plugin.gfx, mode) {
            if mode != 1 {
                self.gfx_view(ui, id, size, mode == 0 || plugin.sliders.is_empty());
                if mode == 0 || plugin.sliders.is_empty() {
                    return;
                }
                ui.add_space(8.0);
                ui.label(egui::RichText::new("Controls").strong());
            }
        } else if let Some(size) = plugin.gfx {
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
        if mode.is_none() && !plugin.author.is_empty() {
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
            ui.weak("This plugin has no adjustable controls.");
        }
    }
}

impl App {
    /// What the effects that run delay the sound by (their declared latencies), in ms.
    pub(super) fn chain_latency_ms(&self, slots: &[EffectSlot]) -> f64 {
        let frames: u32 = slots.iter().filter(|s| !s.bypassed).filter_map(|s| self.plugin(s.id)).map(|p| p.latency).sum();
        let rate = if self.snapshot.sample_rate > 0.0 { self.snapshot.sample_rate } else { 48_000.0 };
        frames as f64 / rate * 1000.0
    }
}

/// "Latency 5.3 ms" while the chain delays the sound noticeably (0.5 ms or more).
pub(super) fn latency_badge(ui: &mut egui::Ui, ms: f64) {
    if ms < 0.5 {
        return;
    }
    let color = if ms >= 20.0 { egui::Color32::from_rgb(255, 159, 10) } else { widgets::secondary(ui) };
    ui.label(egui::RichText::new(format!("{}  Latency {ms:.1} ms", look::icon::HOURGLASS)).small().color(color))
        .on_hover_text("The effects of this chain delay the sound by this much (the latency they declare; bypassed ones not counted)");
}

impl App {
    /// A/B: two settings of an effect to compare by ear. The one shown is the one played and
    /// changed; B starts as a copy of A.
    pub(super) fn ab_button(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let Some(slot) = self.model.chains.get(pair).and_then(|c| c.get(index)).cloned() else { return };
        let shows_b = self.ab_b.contains(&slot.id);
        let mut text = egui::text::LayoutJob::default();
        let font = egui::FontId::monospace(12.0);
        let (strong, weak) = (ui.visuals().strong_text_color(), widgets::secondary(ui));
        text.append("A", 0.0, egui::TextFormat::simple(font.clone(), if shows_b { weak } else { strong }));
        text.append("/", 0.0, egui::TextFormat::simple(font.clone(), weak));
        text.append("B", 0.0, egui::TextFormat::simple(font, if shows_b { strong } else { weak }));
        let button = ui.button(text).on_hover_text("Compare two settings of this effect: switches between A and B (changes go to the one shown; B starts as a copy of A)");
        if !button.clicked() {
            return;
        }
        let profile = |model: &crate::model::Model, kind: &EffectKind| match kind {
            EffectKind::Eq { profile_id } => model.profiles.get(profile_id).cloned(),
            _ => None,
        };
        let now = (slot.kind.clone(), profile(&self.model, &slot.kind));
        let (kind, eq) = self.ab_other.insert(slot.id, now.clone()).unwrap_or(now);
        if let Some(target) = self.model.chains.get_mut(pair).and_then(|c| c.get_mut(index)) {
            match (&target.kind, eq) {
                // the EQ keeps its profile; its curve comes back
                (EffectKind::Eq { profile_id }, Some(eq)) => {
                    let id = *profile_id;
                    if let Some(profile) = self.model.profiles.get_mut(&id) {
                        *profile = EqProfile { id, ..eq };
                    }
                }
                _ => target.kind = kind,
            }
        }
        if !self.ab_b.remove(&slot.id) {
            self.ab_b.insert(slot.id);
        }
        self.applied_preset.remove(&slot.id);
        self.edited = true;
    }
}
