//! The main window: toolbar and a row per output (target, routing, FX chain, fader, meters).

use super::*;

impl App {
    pub(super) fn main_view(&mut self, ui: &mut egui::Ui) {
        egui::Panel::top("toolbar").show(ui, |ui| {
            ui.add_space(4.0);
            self.toolbar(ui);
            ui.add_space(2.0);
        });
        egui::Panel::bottom("status").show(ui, |ui| {
            ui.horizontal(|ui| {
                let message = self.error.clone().or(self.snapshot.message.clone());
                match message {
                    Some(message) => {
                        ui.colored_label(ui.visuals().warn_fg_color, message);
                        if ui.small_button("✕").clicked() {
                            self.error = None;
                            self.command("clear-message");
                        }
                    }
                    None => {
                        let state = if self.snapshot.running { "Running" } else { "Stopped" };
                        let scene = if self.model.scene_name.is_empty() { String::new() } else { format!(" · Scene “{}”", self.model.scene_name) };
                        let n = self.model.pair_count();
                        ui.weak(format!("{state} · {n} output{}{scene}", if n == 1 { "" } else { "s" }));
                    }
                }
            });
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                for pair in 0..self.model.pair_count() {
                    self.output_row(ui, pair);
                    ui.add_space(4.0);
                }
                if ui.add(egui::Button::new("＋  Add output").min_size(egui::vec2(170.0, 30.0))).on_hover_text("Another pair of outputs, with its own effect chain").clicked() {
                    self.command("add-output");
                }
            });
        });
    }

    pub(super) fn toolbar(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let running = self.snapshot.running;
            if ui.add(egui::Button::new(if running { "⏹" } else { "▶" }).selected(running)).on_hover_text(if running { "Stop" } else { "Start" }).clicked() {
                self.command(if running { "stop" } else { "start" });
            }
            let mut make_default = self.snapshot.make_default;
            if ui
                .toggle_value(&mut make_default, "Default output")
                .on_hover_text("Make MasterChain the system's default output, so every application plays through it")
                .changed()
            {
                self.command(if make_default { "default on" } else { "default off" });
            }
            ui.separator();

            let mut load = None;
            egui::ComboBox::from_id_salt("scenes")
                .width(140.0)
                .selected_text(if self.model.scene_name.is_empty() { "Scene…".to_string() } else { self.model.scene_name.clone() })
                .show_ui(ui, |ui| {
                    if self.lists.scenes.is_empty() {
                        ui.weak("No saved scenes");
                    }
                    for name in &self.lists.scenes {
                        if ui.selectable_label(*name == self.model.scene_name, name).clicked() {
                            load = Some(name.clone());
                        }
                    }
                });
            if let Some(name) = load {
                self.command(&format!("scene {name}"));
                self.scene_name = name;
            }
            form_menu(ui, "Save…", |ui| {
                ui.add(egui::TextEdit::singleline(&mut self.scene_name).hint_text("Scene name").desired_width(160.0));
                let name = self.scene_name.trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save scene")).clicked() {
                    self.command(&format!("save-scene {name}"));
                    ui.close();
                }
            });
            self.backup_menu(ui);
            ui.separator();
            self.outputs_menu(ui);
            if ui.button("Rules").on_hover_text("Which applications play on which output").clicked() {
                self.open(View::Rules);
            }
            ui.menu_button("Routing", |ui| {
                for (preset, label) in [
                    (RoutingPreset::StereoAllPairs, "Stereo on all pairs"),
                    (RoutingPreset::FirstPairOnly, "First pair only"),
                    (RoutingPreset::MonoAll, "Mono everywhere"),
                ] {
                    if ui.button(label).clicked() {
                        self.model.routes = preset.routes(self.model.channels());
                        self.edited = true;
                        ui.close();
                    }
                }
            });
            self.view_menu(ui);
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Quit").on_hover_text("Stop MasterChain completely (closing the window keeps it running)").clicked() {
                    let _ = self.client.request("quit");
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
            });
        });
    }

    /// Backup: everything in one file (settings, scenes, chains, presets, the JSFX and CLAP
    /// effects they use), and putting one in place.
    pub(super) fn backup_menu(&mut self, ui: &mut egui::Ui) {
        form_menu(ui, "Backup…", |ui| {
            ui.add(egui::TextEdit::singleline(&mut self.backup_path).hint_text("File (.tar.xz)").desired_width(260.0));
            let path = std::path::PathBuf::from(self.backup_path.trim());
            ui.horizontal(|ui| {
                if ui.button("Back up everything").on_hover_text("Settings, scenes, chains, presets and the JSFX and CLAP effects they use").clicked() {
                    self.error = Some(match crate::backup::create(&path, &self.folders) {
                        Ok(m) if m.missing.is_empty() => format!("Backed up to {}.", path.display()),
                        Ok(m) => format!("Backed up to {}. Not in it: {}", path.display(), m.missing.join("; ")),
                        Err(e) => format!("The backup failed: {e}"),
                    });
                    ui.close();
                }
                if ui.add_enabled(path.exists(), egui::Button::new("Restore…")).on_hover_text("Puts the backup in place (yours is kept beside it) and restarts").clicked() {
                    match crate::backup::restore(&path, &self.folders) {
                        Ok((_, notes)) => {
                            self.command("restart");
                            self.error = Some(format!("Restored. {}", notes.join(" ")));
                        }
                        Err(e) => self.error = Some(format!("The restore failed: {e}")),
                    }
                    ui.close();
                }
            });
        });
    }

    /// Outputs: add one, and how they are set up by default.
    pub(super) fn outputs_menu(&mut self, ui: &mut egui::Ui) {
        let defaults = self.snapshot.output_defaults.clone();
        let devices = self.snapshot.devices.clone();
        let mut command = None;
        form_menu(ui, "Outputs", |ui| {
            if ui.button("＋ Add output").clicked() {
                command = Some("add-output".to_string());
            }
            ui.separator();
            ui.weak("Default outputs");
            if ui.radio(!defaults.only_main, "Every output of the interface").on_hover_text("A pair for each channel pair of the main output's sound card – its sinks in order").clicked() {
                command = Some("output-defaults all".into());
            }
            if ui.radio(defaults.only_main, "Only the main output").clicked() {
                command = Some("output-defaults main-only".into());
            }
            ui.add_space(4.0);
            ui.weak("Main output (1/2)");
            if ui.radio(defaults.main.is_none(), "System output").on_hover_text("The default output of the system (where sound plays without MasterChain)").clicked() {
                command = Some("output-defaults main system".into());
            }
            let fixed = defaults.main.as_ref().map(|t| format!("{} · {}/{}", t.device, t.channel + 1, t.channel + 2));
            ui.menu_button(fixed.clone().map_or("A device…".to_string(), |f| format!("◉ {f}")), |ui| {
                for device in &devices {
                    ui.menu_button(&device.name, |ui| {
                        for c in (0..device.channels).step_by(2) {
                            let chosen = defaults.main.as_ref().is_some_and(|t| t.device == device.name && t.channel == c);
                            if ui.selectable_label(chosen, format!("{}/{}", c + 1, c + 2)).clicked() {
                                command = Some(format!("output-defaults main {c} {}", device.name));
                            }
                        }
                    });
                }
            });
            ui.separator();
            if ui
                .button("Set up outputs from defaults")
                .on_hover_text("Replaces the outputs with the defaults above (outputs beyond them are removed with their chains)")
                .clicked()
            {
                command = Some("default-outputs".into());
            }
            if command.is_some() {
                ui.close();
            }
        });
        if let Some(command) = command {
            self.command(&command);
        }
    }

    pub(super) fn view_menu(&mut self, ui: &mut egui::Ui) {
        let appearance = self.snapshot.appearance;
        form_menu(ui, "View", |ui| {
            if ui.radio(appearance.glass, "Glass").clicked() {
                self.command("appearance glass");
            }
            if ui.radio(!appearance.glass, "Classic").clicked() {
                self.command("appearance classic");
            }
            ui.separator();
            let mut transparent = appearance.transparent;
            if ui.checkbox(&mut transparent, "Transparent windows").on_hover_text("The desktop shows through (needs a compositor)").changed() {
                self.command(if transparent { "appearance transparent on" } else { "appearance transparent off" });
            }
            let mut opacity = appearance.opacity;
            let slider = ui.add_enabled(appearance.transparent, egui::Slider::new(&mut opacity, 0.15..=1.0).text("Opacity").show_value(false));
            if slider.changed() {
                self.snapshot.appearance.opacity = opacity; // live, sent when let go
            }
            if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
                self.command(&format!("appearance opacity {opacity:.2}"));
            }
        });
    }

    /// An output: where it plays, routing, its chain, fader and meters.
    pub(super) fn output_row(&mut self, ui: &mut egui::Ui, pair: usize) {
        theme::card(ui).show(ui, |ui| {
            ui.set_width(ui.available_width());
            // Left: what and where; right: volume. Short of room, the left side gives way.
            let mut removed = false;
            // Both sides change the app; Sides runs them one after the other.
            let this = std::cell::RefCell::new(&mut *self);
            egui::Sides::new().shrink_left().show(
                ui,
                |ui| {
                    let mut this = this.borrow_mut();
                    if pair > 0 {
                        if ui.small_button("✕").on_hover_text("Remove this output (with its chain)").clicked() {
                            removed = true;
                        }
                    } else {
                        ui.add_space(22.0);
                    }
                    ui.label(egui::RichText::new(this.model.pair_label(pair)).size(16.0).strong());
                    this.target_menu(ui, pair);
                    ui.separator();
                    this.routing(ui, pair);
                },
                |ui| this.borrow_mut().fader(ui, pair),
            );
            if removed {
                self.command(&format!("remove-output {}", self.model.pair_label(pair)));
                return;
            }
            ui.horizontal_wrapped(|ui| self.fx_chips(ui, pair));
        });
    }

    /// Where a pair plays: the system output or a device's channel pair (menu).
    pub(super) fn target_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        let target = self.model.outputs.get(pair).cloned().unwrap_or_default();
        let found = self.snapshot.outputs_found.get(pair).copied().unwrap_or(true);
        let system = &self.snapshot.system_device;
        let mut text = if target.is_system() {
            let channels = if target.channel > 0 { format!(" · {}/{}", target.channel + 1, target.channel + 2) } else { String::new() };
            egui::RichText::new(format!("🔈 System output · {}{channels}", if system.is_empty() { "none" } else { system }))
        } else {
            egui::RichText::new(format!("🔈 {} · {}/{}", target.device, target.channel + 1, target.channel + 2))
        };
        if !found {
            text = text.color(ui.visuals().warn_fg_color);
        }
        let label = self.model.pair_label(pair);
        let mut command = None;
        let response = form_menu(ui, text, |ui| {
            if ui.selectable_label(target.is_system(), format!("System output ({})", if system.is_empty() { "none" } else { system })).clicked() {
                command = Some(format!("output {label} system"));
            }
            ui.separator();
            ui.weak("Device");
            for device in &self.snapshot.devices {
                ui.menu_button(format!("{} ({} ch)", device.name, device.channels), |ui| {
                    for c in (0..device.channels).step_by(2) {
                        let ports = match (device.ports.get(c), device.ports.get(c + 1)) {
                            (Some(l), Some(r)) => format!("{l} · {r}"),
                            (Some(l), None) => l.clone(),
                            _ => String::new(),
                        };
                        let chosen = !target.is_system() && target.device == device.name && target.channel == c;
                        let text = if c + 1 < device.channels { format!("{}/{}   {ports}", c + 1, c + 2) } else { format!("{}   {ports}", c + 1) };
                        if ui.selectable_label(chosen, text).clicked() {
                            command = Some(format!("output {label} {c} {}", device.name));
                        }
                    }
                });
            }
            if self.snapshot.devices.is_empty() {
                ui.weak("No devices found");
            }
            ui.separator();
            if ui.button("Look for devices again").clicked() {
                command = Some("rescan".into());
            }
            if pair > 0 && ui.button("Remove output").clicked() {
                command = Some(format!("remove-output {label}"));
            }
            if command.is_some() {
                ui.close();
            }
        });
        if !found {
            response.on_hover_text("This device isn't connected – the pair plays nowhere until it is.");
        }
        if let Some(command) = command {
            self.command(&command);
        }
    }

    /// The chain as small chips: click opens the effect, right-click more; then add, chain
    /// presets, rack.
    pub(super) fn fx_chips(&mut self, ui: &mut egui::Ui, pair: usize) {
        let mut on = !self.model.chain_bypassed[pair];
        if ui.toggle_value(&mut on, "FX").on_hover_text("Effect chain on/off").changed() {
            self.model.chain_bypassed[pair] = !on;
            self.edited = true;
        }
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        let count = self.model.chains[pair].len();
        for (index, slot) in self.model.chains[pair].iter().enumerate() {
            let available = slot_available(slot);
            let mut text = egui::RichText::new(slot_title(slot)).small();
            if slot.bypassed || chain_off || !available {
                text = text.weak();
            }
            if slot.bypassed {
                text = text.strikethrough();
            }
            let chip = ui
                .add(egui::Button::new(text))
                .on_hover_text(if available { "Click: open · middle-click: bypass · right-click: more" } else { "Not available on Linux – audio passes through" });
            if chip.clicked() {
                action = Some(FxAction::Open(slot.id));
            }
            if chip.middle_clicked() {
                action = Some(FxAction::Bypass(index));
            }
            chip.context_menu(|ui| {
                if ui.button(if slot.bypassed { "Turn on" } else { "Bypass" }).clicked() {
                    action = Some(FxAction::Bypass(index));
                }
                if index > 0 && ui.button("Move left").clicked() {
                    action = Some(FxAction::Swap(index - 1));
                }
                if index + 1 < count && ui.button("Move right").clicked() {
                    action = Some(FxAction::Swap(index));
                }
                ui.separator();
                if ui.button("Replace…").clicked() {
                    action = Some(FxAction::Replace(index));
                }
                if ui.button("Remove").clicked() {
                    action = Some(FxAction::Remove(index));
                }
            });
        }
        self.add_menu(ui, pair);
        self.chain_menu(ui, pair);
        if ui.small_button("▤").on_hover_text("Rack: all effects in one window").clicked() {
            self.open(View::Rack(pair));
        }
        self.apply_fx_action(pair, action);
    }

    /// The effects of a chain as rows (click: open/select, middle-click: bypass, right-click:
    /// menu), then "+".
    pub(super) fn slot_list(&mut self, ui: &mut egui::Ui, pair: usize, width: f32, selected: Option<Uuid>) -> Option<FxAction> {
        let chain_off = self.model.chain_bypassed[pair];
        let mut action = None;
        for (index, slot) in self.model.chains[pair].iter().enumerate() {
            let available = slot_available(slot);
            let mut text = egui::RichText::new(slot_title(slot));
            if slot.bypassed || chain_off || !available {
                text = text.weak();
            }
            if slot.bypassed {
                text = text.strikethrough();
            }
            let button = egui::Button::selectable(selected == Some(slot.id), text).truncate().min_size(egui::vec2(width, 22.0));
            let row = ui
                .with_layout(egui::Layout::top_down_justified(egui::Align::Min), |ui| ui.add(button))
                .inner
                .on_hover_text(if available { "Click: show · middle-click: bypass · right-click: more" } else { "Not available on Linux – audio passes through" });
            if row.clicked() {
                action = Some(FxAction::Open(slot.id));
            }
            if row.middle_clicked() {
                action = Some(FxAction::Bypass(index));
            }
            row.context_menu(|ui| {
                if ui.button(if slot.bypassed { "Turn on" } else { "Bypass" }).clicked() {
                    action = Some(FxAction::Bypass(index));
                }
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
                if ui.button("Remove").clicked() {
                    action = Some(FxAction::Remove(index));
                }
            });
        }
        self.add_menu(ui, pair);
        action
    }

    pub(super) fn apply_fx_action(&mut self, pair: usize, action: Option<FxAction>) {
        match action {
            Some(FxAction::Open(id)) => self.open_effect(pair, id),
            Some(FxAction::Bypass(i)) => {
                let slot = &mut self.model.chains[pair][i];
                slot.bypassed = !slot.bypassed;
                self.edited = true;
            }
            Some(FxAction::Swap(i)) => {
                self.model.chains[pair].swap(i, i + 1);
                self.edited = true;
            }
            Some(FxAction::Remove(i)) => {
                self.model.remove_slot(pair, i);
                self.edited = true;
            }
            Some(FxAction::Replace(i)) => {
                if let Some(slot) = self.model.chains[pair].get(i) {
                    self.browser.target = pair;
                    self.browser.replace = Some((pair, slot.id));
                    self.open(View::Browser);
                }
            }
            None => {}
        }
    }

    /// "+": the built-in EQ and the JSFX effects found (with a filter).
    pub(super) fn add_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        if self.model.chains[pair].len() >= masterchain_core::effects::MAX_SLOTS_PER_PAIR {
            return;
        }
        let label = self.model.pair_label(pair);
        form_menu(ui, "+", |ui| {
            if ui.button("Browse effects…").clicked() {
                self.open_browser(pair);
                ui.close();
            }
            ui.separator();
            if ui.button("10-band EQ").clicked() {
                if let Some(id) = self.model.add_eq(pair) {
                    self.edited = true;
                    self.open_effect(pair, id);
                }
                ui.close();
            }
            ui.separator();
            // The JSFX folders are scanned when the menu opens, not on every frame.
            if self.lists.jsfx_loaded.is_none_or(|t| t.elapsed() > Duration::from_secs(10)) {
                let files = self.client.request("list jsfx").unwrap_or_default();
                self.lists.jsfx = files.lines().filter_map(|l| l.split_once('\t')).map(|(n, p)| (n.to_string(), p.to_string())).collect();
                self.lists.jsfx_loaded = Some(std::time::Instant::now());
            }
            if self.lists.jsfx.is_empty() {
                ui.weak("No JSFX effects found.\nPut them in ~/.local/share/masterchain/jsfx\n(REAPER's Effects folder is searched too).");
                return;
            }
            ui.add(egui::TextEdit::singleline(&mut self.lists.filter).hint_text("Filter JSFX…").desired_width(220.0));
            let filter = self.lists.filter.to_lowercase();
            let mut chosen = None;
            egui::ScrollArea::vertical().max_height(360.0).show(ui, |ui| {
                for (name, path) in self.lists.jsfx.iter().filter(|(n, _)| filter.is_empty() || n.to_lowercase().contains(&filter)) {
                    if ui.button(name).on_hover_text(path).clicked() {
                        chosen = Some(path.clone());
                    }
                }
            });
            if let Some(path) = chosen {
                self.command(&format!("add {label} {path}")); // reports a compile error
                self.fetch();
                if let Some(id) = self.model.chains[pair].last().filter(|_| self.error.is_none()).map(|s| s.id) {
                    self.open_effect(pair, id);
                }
                ui.close();
            }
        });
    }

    pub(super) fn chain_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        if self.chain_names.len() <= pair {
            self.chain_names.resize(pair + 1, String::new());
        }
        let label = self.model.pair_label(pair);
        form_menu(ui, "…", |ui| {
            ui.label("Load chain");
            if self.lists.chains.is_empty() {
                ui.weak("No saved chains");
            }
            let mut chosen = None;
            for name in &self.lists.chains {
                if ui.button(name).clicked() {
                    chosen = Some(name.clone());
                }
            }
            if let Some(name) = chosen {
                self.command(&format!("chain {label} {name}"));
                ui.close();
            }
            ui.separator();
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.chain_names[pair]).hint_text("Name").desired_width(120.0));
                let name = self.chain_names[pair].trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save")).clicked() {
                    self.command(&format!("save-chain {label} {name}"));
                    ui.close();
                }
            });
        });
    }

    pub(super) fn routing(&mut self, ui: &mut egui::Ui, pair: usize) {
        for channel in [2 * pair, 2 * pair + 1] {
            if channel >= self.model.channels() {
                continue;
            }
            let current = self.model.routes[channel];
            egui::ComboBox::from_id_salt(("route", channel))
                .width(54.0)
                .selected_text(current.label())
                .show_ui(ui, |ui| {
                    for source in ChannelSource::ALL {
                        if ui.selectable_label(source == current, source.label()).clicked() {
                            self.model.routes[channel] = source;
                            self.edited = true;
                        }
                    }
                })
                .response
                .on_hover_text(if channel % 2 == 0 { "Left channel of this output" } else { "Right channel of this output" });
        }
    }

    /// Horizontal fader with its level in dB and mute (in a right-to-left layout).
    pub(super) fn fader(&mut self, ui: &mut egui::Ui, pair: usize) {
        let volume = &mut self.model.volumes[pair];
        let gain = gain_for_level(volume.level);
        let db = if gain <= 0.0 { "-inf".to_string() } else { format!("{:+.1} dB", 20.0 * gain.log10()) };
        ui.add_sized([DB_WIDTH, 20.0], egui::Label::new(egui::RichText::new(db).monospace()));
        // The fader with the pair's two meters right under it.
        let levels = [self.meters.get(2 * pair).copied().unwrap_or(0.0), self.meters.get(2 * pair + 1).copied().unwrap_or(0.0)];
        let muted = volume.muted;
        let fader = ui
            .allocate_ui_with_layout(egui::vec2(FADER_WIDTH + 14.0, 36.0), egui::Layout::top_down(egui::Align::Min), |ui| {
                ui.spacing_mut().slider_width = FADER_WIDTH;
                ui.spacing_mut().item_spacing.y = 3.0;
                let fader = ui.add(egui::Slider::new(&mut volume.level, 0.0..=1.0).show_value(false)).on_hover_text("Volume (double-click: 0 dB)");
                for level in levels {
                    meter(ui, level, muted);
                }
                fader
            })
            .inner;
        if fader.double_clicked() {
            volume.level = 1.0;
        }
        self.edited |= fader.changed() || fader.double_clicked();
        let mute = egui::Button::new(egui::RichText::new("M").strong()).selected(volume.muted).min_size(egui::vec2(30.0, 22.0));
        if ui.add(mute).on_hover_text("Mute").clicked() {
            volume.muted = !volume.muted;
            self.edited = true;
        }
    }

    pub(super) fn plugin(&self, slot: Uuid) -> Option<&PluginInfo> {
        self.snapshot.plugins.iter().find(|p| p.slot == slot)
    }
}
