//! The main window, laid out like the Mac's menu bar panel: scene, outputs, effects, messages.

use super::*;

impl App {
    /// Laid out like the Mac's menu bar panel (docs/ui-spec/menu-bar.md): header, scene,
    /// "Redirect from", toolbar, the outputs, the effects, messages, footer.
    pub(super) fn main_view(&mut self, ui: &mut egui::Ui) {
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
                let appearance = self.snapshot.appearance;
                let inner = |this: &mut Self, ui: &mut egui::Ui| {
                    ui.set_max_width(ui.available_width());
                    ui.spacing_mut().item_spacing.y = 12.0;
                    this.header(ui);
                    this.scene_menu(ui);
                    this.redirect_picker(ui);
                    this.toolbar(ui);
                    ui.separator();
                    this.outputs_heading(ui);
                    this.routing_view(ui);
                    ui.separator();
                    this.effects_summary(ui);
                    this.messages(ui);
                    ui.separator();
                    this.footer(ui);
                };
                if appearance.glass {
                    look::glass_window(ui, 18.0, 14.0, |ui| inner(self, ui));
                } else {
                    inner(self, ui);
                }
            });
        });
    }

    /// "MasterChain" and the switch that starts and stops it.
    fn header(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(egui::RichText::new("MasterChain").strong().size(15.0));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let mut running = self.snapshot.running;
                let tip = if running { "Running – click to stop" } else { "Stopped – click to start" };
                if widgets::switch(ui, &mut running, tip).changed() {
                    self.command(if running { "start" } else { "stop" });
                }
            });
        });
    }

    /// "Scene: <name>": save, load.
    fn scene_menu(&mut self, ui: &mut egui::Ui) {
        let label = if self.model.scene_name.is_empty() { "Scene: –".to_string() } else { format!("Scene: {}", self.model.scene_name) };
        let mut load = None;
        let mut save = None;
        let mut folder = false;
        form_menu(ui, label, |ui| {
            ui.horizontal(|ui| {
                ui.add(egui::TextEdit::singleline(&mut self.scene_name).hint_text("Scene name").desired_width(160.0));
                let name = self.scene_name.trim().to_string();
                if ui.add_enabled(!name.is_empty(), egui::Button::new("Save scene")).clicked() {
                    save = Some(name);
                    ui.close();
                }
            });
            ui.separator();
            ui.label(egui::RichText::new("Load").small().color(widgets::secondary(ui)));
            if self.lists.scenes.is_empty() {
                ui.weak("No saved scenes");
            }
            for name in &self.lists.scenes {
                if ui.selectable_label(*name == self.model.scene_name, name).clicked() {
                    load = Some(name.clone());
                    ui.close();
                }
            }
            ui.separator();
            if ui.button("Show scenes folder").clicked() {
                folder = true;
                ui.close();
            }
        })
        .on_hover_text("MasterChain scenes: the whole setup in one preset – load, save");
        if let Some(name) = load {
            self.command(&format!("scene {name}"));
            self.scene_name = name;
        }
        if let Some(name) = save {
            self.command(&format!("save-scene {name}"));
        }
        if folder {
            let _ = std::process::Command::new("xdg-open").arg(&self.folders.scenes).spawn();
        }
    }

    /// "Redirect from": whether the applications playing to the system output come through
    /// MasterChain (it becomes the default output), or only those that rules send to it.
    fn redirect_picker(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label("Redirect from");
            let system = if self.snapshot.system_device.is_empty() { "none".to_string() } else { self.snapshot.system_device.clone() };
            let current = if self.snapshot.make_default { format!("System output ({system})") } else { "Only applications sent by rules".to_string() };
            let mut choice = None;
            egui::ComboBox::from_id_salt("redirect")
                .selected_text(current)
                .width(ui.available_width() - 8.0)
                .show_ui(ui, |ui| {
                    if ui.selectable_label(self.snapshot.make_default, format!("System output ({system})")).clicked() {
                        choice = Some(true);
                    }
                    if ui.selectable_label(!self.snapshot.make_default, "Only applications sent by rules").clicked() {
                        choice = Some(false);
                    }
                })
                .response
                .on_hover_text("Where applications come from: those playing to the system output (MasterChain becomes the default output), or only those the rules send to an output");
            if let Some(on) = choice {
                self.command(if on { "default on" } else { "default off" });
            }
        });
    }

    /// The centred row of tools, as in the Mac's menu.
    pub(super) fn toolbar(&mut self, ui: &mut egui::Ui) {
        widgets::centered_row(ui, |ui| {
            ui.spacing_mut().item_spacing.x = 6.0;
            if widgets::tool_button(ui, look::icon::SLIDERS_H, "Effects", "Effects window").clicked() {
                self.open(View::Chain(0));
            }
            let racks = widgets::tool_button(ui, look::icon::COLUMNS, "Racks", "Rack: the plugins of one chain in a window of their own");
            egui::Popup::menu(&racks).show(|ui| {
                ui.set_min_width(230.0);
                ui.label(egui::RichText::new("Outputs").strong());
                for pair in 0..self.model.pair_count() {
                    if ui.button(format!("{}  Chain {}   {}", look::icon::COLUMNS, self.model.pair_label(pair), look::icon::CARET_RIGHT)).clicked() {
                        self.open(View::Rack(pair));
                        ui.close();
                    }
                }
            });
            if widgets::tool_button(ui, look::icon::APP, "Rules", "Which applications play on which output").clicked() {
                self.open(View::Rules);
            }
            if widgets::tool_button(ui, look::icon::PLUS_CIRCLE, "Effects+", "Browse effects (JSFX, LV2, CLAP)").clicked() {
                self.open_browser(0);
            }
            let setup = widgets::tool_button(ui, look::icon::GEAR, "Setup", "More: look, backup, default outputs");
            egui::Popup::menu(&setup).close_behavior(egui::PopupCloseBehavior::CloseOnClickOutside).show(|ui| {
                ui.set_width(290.0);
                self.setup_popover(ui);
            });
        });
    }

    /// The Setup popover: look, backup.
    fn setup_popover(&mut self, ui: &mut egui::Ui) {
        let appearance = self.snapshot.appearance;
        ui.label(egui::RichText::new("General").strong());
        self.backup_menu(ui);
        ui.separator();
        let row = |ui: &mut egui::Ui, label: &str, on: bool, help: &str| -> Option<bool> {
            ui.horizontal(|ui| {
                ui.label(label);
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let mut value = on;
                    widgets::switch(ui, &mut value, help).changed().then_some(value)
                })
                .inner
            })
            .inner
        };
        if let Some(on) = row(ui, "Glass windows", appearance.glass, "Glass panels over the landscape, as on the Mac") {
            self.command(if on { "appearance glass" } else { "appearance classic" });
        }
        if let Some(on) = row(ui, "Transparent windows", appearance.transparent, "The desktop shows through (needs a compositor)") {
            self.command(if on { "appearance transparent on" } else { "appearance transparent off" });
        }
        let mut opacity = appearance.opacity;
        let slider = ui.add_enabled(appearance.transparent, egui::Slider::new(&mut opacity, 0.15..=1.0).text("Opacity").show_value(false));
        if slider.changed() {
            self.snapshot.appearance.opacity = opacity;
        }
        if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
            self.command(&format!("appearance opacity {opacity:.2}"));
        }
    }

    /// "Outputs: <n> channels  <devices>   Interfaces…"
    fn outputs_heading(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(format!("Outputs: {} channels", self.model.channels()));
            let mut devices: Vec<String> = Vec::new();
            for target in &self.model.outputs {
                let name = if target.is_system() { self.snapshot.system_device.clone() } else { target.device.clone() };
                if !name.is_empty() && !devices.contains(&name) {
                    devices.push(name);
                }
            }
            let width = (ui.available_width() - 100.0).max(40.0);
            ui.allocate_ui_with_layout(egui::vec2(width, 18.0), egui::Layout::left_to_right(egui::Align::Center), |ui| {
                ui.add(egui::Label::new(egui::RichText::new(devices.join(" + ")).color(widgets::secondary(ui))).truncate());
            });
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| self.outputs_menu(ui));
        });
    }

    /// The outputs: a heading with "Everything else", then a card per pair.
    fn routing_view(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(egui::RichText::new("Outputs").color(widgets::secondary(ui)));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.menu_button("Everything else", |ui| {
                    for (preset, label) in [
                        (RoutingPreset::StereoAllPairs, "On all pairs (1/2, 3/4, …)"),
                        (RoutingPreset::FirstPairOnly, "Only on 1/2"),
                        (RoutingPreset::MonoAll, "Mono (L+R) on all"),
                    ] {
                        if ui.button(label).clicked() {
                            self.model.routes = preset.routes(self.model.channels());
                            self.edited = true;
                            ui.close();
                        }
                    }
                    ui.separator();
                    if ui.button("Off all outputs").clicked() {
                        self.model.routes = vec![ChannelSource::Off; self.model.channels()];
                        self.edited = true;
                        ui.close();
                    }
                })
                .response
                .on_hover_text("What plays on the outputs: the applications not sent elsewhere by rules");
            });
        });
        ui.spacing_mut().item_spacing.y = 8.0;
        for pair in 0..self.model.pair_count() {
            self.output_row(ui, pair);
        }
        if ui.small_button(format!("{} Add output", look::icon::PLUS_CIRCLE)).on_hover_text("Another pair of outputs, with its own effect chain").clicked() {
            self.command("add-output");
        }
    }

    /// "Effects" with the view (compact or list), then per output its header and effects.
    fn effects_summary(&mut self, ui: &mut egui::Ui) {
        ui.spacing_mut().item_spacing.y = 6.0;
        ui.horizontal(|ui| {
            ui.label(egui::RichText::new("Effects").color(widgets::secondary(ui)));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.selectable_value(&mut self.effects_list, true, look::icon::BULLETS).on_hover_text("List of all effects");
                ui.selectable_value(&mut self.effects_list, false, look::icon::LIST).on_hover_text("Compact summary");
            });
        });
        for pair in 0..self.model.pair_count() {
            let bypassed = self.model.chain_bypassed[pair];
            let empty = self.model.chains[pair].is_empty();
            ui.horizontal(|ui| {
                let tip = if empty { "No effects" } else if bypassed { "Effects of this pair are bypassed. Click to turn them on." } else { "Click to bypass all effects of this pair." };
                let clicked = ui.add_enabled_ui(!empty, |ui| widgets::power(ui, !bypassed, tip)).inner;
                if clicked {
                    self.model.chain_bypassed[pair] = !bypassed;
                    self.edited = true;
                }
                let names: Vec<String> = self.model.chains[pair].iter().map(slot_title).collect();
                let mut title = egui::RichText::new(if empty { "No effects".into() } else { names.join(" → ") });
                if empty || bypassed {
                    title = title.color(widgets::secondary(ui));
                }
                if bypassed {
                    title = title.strikethrough();
                }
                let row = ui
                    .horizontal(|ui| {
                        ui.add_sized([44.0, 18.0], egui::Label::new(egui::RichText::new(self.model.pair_label(pair)).monospace()));
                        ui.add(egui::Label::new(title).truncate().sense(egui::Sense::click()))
                            | ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| ui.add(egui::Label::new(egui::RichText::new(look::icon::CARET_RIGHT).color(widgets::secondary(ui))).sense(egui::Sense::click()))).inner
                    })
                    .inner;
                if row.on_hover_text("Open this output's effects").clicked() {
                    self.open(View::Chain(pair));
                }
            });
            if !self.effects_list || bypassed {
                continue;
            }
            let slots: Vec<(Uuid, String, bool)> = self.model.chains[pair].iter().map(|s| (s.id, slot_title(s), s.bypassed)).collect();
            for (i, (id, name, off)) in slots.into_iter().enumerate() {
                ui.horizontal(|ui| {
                    ui.add_space(26.0);
                    if widgets::power(ui, !off, if off { "Click to turn this effect on." } else { "Click to bypass this effect." }) {
                        self.apply_fx_action(pair, Some(FxAction::Bypass(i)));
                    }
                    ui.label(egui::RichText::new(format!("{}.", i + 1)).color(widgets::secondary(ui)));
                    let mut text = egui::RichText::new(name);
                    if off {
                        text = text.strikethrough().color(widgets::secondary(ui));
                    }
                    ui.label(text);
                    ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                        if ui.small_button(look::icon::SLIDERS_H).on_hover_text("Show this effect in the effects window").clicked() {
                            self.open_effect(pair, id);
                        }
                    });
                });
            }
        }
    }

    /// The service's message or an error, with a button to close it.
    fn messages(&mut self, ui: &mut egui::Ui) {
        if let Some(message) = self.error.clone().or(self.snapshot.message.clone()) {
            let width = ui.available_width() - 34.0;
            ui.horizontal_top(|ui| {
                ui.allocate_ui(egui::vec2(width, 0.0), |ui| widgets::banner(ui, egui::Color32::from_rgb(255, 69, 58), &message));
                if ui.small_button(look::icon::X).on_hover_text("Close the message").clicked() {
                    self.error = None;
                    self.command("clear-message");
                }
            });
        }
    }

    fn footer(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            if ui.button("Refresh devices").clicked() {
                self.command("rescan");
            }
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Quit").on_hover_text("Stop MasterChain completely (closing the window keeps it running)").clicked() {
                    let _ = self.client.request("quit");
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
                ui.button("About").on_hover_text(format!("MasterChain {} for Linux", env!("CARGO_PKG_VERSION")));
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
        form_menu(ui, "Interfaces…", |ui| {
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

    /// A pair card: its number, the routing of its two channels and the volume, where it
    /// plays below (Linux: chosen here, the Mac does it in the settings).
    pub(super) fn output_row(&mut self, ui: &mut egui::Ui, pair: usize) {
        let appearance = self.snapshot.appearance;
        let mut removed = false;
        theme::panel(ui, &appearance, |ui| {
            ui.set_width(ui.available_width());
            ui.spacing_mut().item_spacing.y = 4.0;
            ui.horizontal(|ui| {
                ui.add_sized([44.0, 22.0], egui::Label::new(egui::RichText::new(self.model.pair_label(pair)).strong()));
                self.routing(ui, pair);
                ui.add_space(6.0);
                self.fader(ui, pair);
            });
            ui.horizontal(|ui| {
                ui.add_space(44.0);
                self.target_menu(ui, pair);
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if pair > 0 && ui.small_button(look::icon::X).on_hover_text("Remove this output (with its chain)").clicked() {
                        removed = true;
                    }
                });
            });
        });
        if removed {
            self.command(&format!("remove-output {}", self.model.pair_label(pair)));
        }
    }

    /// Where a pair plays: the system output or a device's channel pair (menu).
    pub(super) fn target_menu(&mut self, ui: &mut egui::Ui, pair: usize) {
        let target = self.model.outputs.get(pair).cloned().unwrap_or_default();
        let found = self.snapshot.outputs_found.get(pair).copied().unwrap_or(true);
        let system = &self.snapshot.system_device;
        let mut text = if target.is_system() {
            let channels = if target.channel > 0 { format!(" · {}/{}", target.channel + 1, target.channel + 2) } else { String::new() };
            egui::RichText::new(format!("{} System output · {}{channels}", look::icon::SPEAKER_HIFI, if system.is_empty() { "none" } else { system }))
        } else {
            egui::RichText::new(format!("{} {} · {}/{}", look::icon::SPEAKER_HIFI, target.device, target.channel + 1, target.channel + 2))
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

    /// Mute, the volume (its two meters under it), its level in percent.
    pub(super) fn fader(&mut self, ui: &mut egui::Ui, pair: usize) {
        let levels = [self.meters.get(2 * pair).copied().unwrap_or(0.0), self.meters.get(2 * pair + 1).copied().unwrap_or(0.0)];
        let volume = &mut self.model.volumes[pair];
        let icon = egui::RichText::new(if volume.muted { look::icon::SPEAKER_OFF } else { look::icon::SPEAKER });
        let icon = if volume.muted { icon.color(egui::Color32::from_rgb(255, 69, 58)) } else { icon };
        if ui.add(egui::Button::new(icon).frame(false)).on_hover_text(if volume.muted { "Unmute" } else { "Mute" }).clicked() {
            volume.muted = !volume.muted;
            self.edited = true;
        }
        let width = (ui.available_width() - 40.0).max(60.0);
        let muted = volume.muted;
        let fader = ui
            .allocate_ui_with_layout(egui::vec2(width, 26.0), egui::Layout::top_down(egui::Align::Min), |ui| {
                ui.spacing_mut().slider_width = width;
                ui.spacing_mut().item_spacing.y = 2.0;
                let fader = ui.add_enabled(!muted, egui::Slider::new(&mut volume.level, 0.0..=1.0).show_value(false));
                for level in levels {
                    meter(ui, width, level, muted);
                }
                fader
            })
            .inner;
        let gain = gain_for_level(volume.level);
        let db = if gain <= 0.0 { "-∞ dB".to_string() } else { format!("{:+.1} dB", 20.0 * gain.log10()) };
        let fader = fader.on_hover_text(format!("Volume {db} (double-click: 100%)"));
        if fader.double_clicked() {
            volume.level = 1.0;
        }
        self.edited |= fader.changed() || fader.double_clicked();
        ui.add_sized([34.0, 18.0], egui::Label::new(egui::RichText::new(format!("{:.0}%", volume.level * 100.0)).small().color(widgets::secondary(ui))));
    }

    pub(super) fn plugin(&self, slot: Uuid) -> Option<&PluginInfo> {
        self.snapshot.plugins.iter().find(|p| p.slot == slot)
    }
}
