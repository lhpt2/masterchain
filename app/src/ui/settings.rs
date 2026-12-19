//! The settings window, laid out like the Mac's: categories on the left, their settings on the
//! right. What it changes is kept by the service (`allSettings` in the state file).

use super::*;
use crate::service::Prefs;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Category {
    #[default]
    General,
    Mixer,
    Effects,
    Audio,
    Colors,
    Remote,
    Windows,
}

const CATEGORIES: [(Category, &str, &str); 7] = [
    (Category::General, look::icon::GEAR, "General"),
    (Category::Mixer, look::icon::FADERS, "Mixer"),
    (Category::Effects, look::icon::SLIDERS_H, "Effects"),
    (Category::Audio, look::icon::SPEAKER, "Audio"),
    (Category::Colors, look::icon::STAR, "Colors"),
    (Category::Remote, look::icon::KEYBOARD, "Remote control"),
    (Category::Windows, look::icon::WINDOW, "Windows"),
];

/// What the window keeps while it is open (fields being typed in).
#[derive(Default)]
pub struct SettingsUi {
    category: Category,
    new_jsfx_folder: String,
    new_clap_folder: String,
    settings_file: String,
    osc_port: Option<String>,
    feedback: String,
    midi_input: Option<String>,
    midi_output: Option<String>,
    limit: Option<f64>,
    shortcut: String,
}

/// The usual colors of output pairs (as the Mac's), by pair.
pub const PAIR_COLORS: [[u8; 3]; 8] = [[10, 132, 255], [48, 209, 88], [255, 159, 10], [191, 90, 242], [255, 69, 58], [100, 210, 255], [255, 214, 10], [172, 142, 104]];

/// A pair's color: chosen in the settings, else the usual one.
pub fn pair_color(prefs: &Prefs, pair: usize) -> egui::Color32 {
    let [r, g, b] = prefs.pair_colors.get(pair).copied().unwrap_or(PAIR_COLORS[pair % PAIR_COLORS.len()]);
    egui::Color32::from_rgb(r, g, b)
}

impl App {
    /// Changes the preferences and has the service keep them.
    pub(super) fn set_prefs(&mut self, change: impl FnOnce(&mut Prefs)) {
        let mut prefs = self.snapshot.prefs.clone();
        change(&mut prefs);
        if prefs != self.snapshot.prefs {
            self.snapshot.prefs = prefs.clone();
            if let Ok(text) = json::to_string(&prefs) {
                self.command(&format!("prefs {}", text.replace('\n', " ")));
            }
        }
    }

    /// Has the service keep the preferences as they are now (after a drag changed them here).
    pub(super) fn push_prefs(&mut self) {
        if let Ok(text) = json::to_string(&self.snapshot.prefs) {
            self.command(&format!("prefs {}", text.replace('\n', " ")));
        }
    }

    pub(super) fn settings_view(&mut self, ui: &mut egui::Ui) {
        ui.horizontal_top(|ui| {
            ui.vertical(|ui| {
                ui.set_width(170.0);
                for (category, icon, title) in CATEGORIES {
                    let on = self.settings.category == category;
                    if ui.add_sized([166.0, 26.0], egui::Button::selectable(on, format!("{icon}  {title}"))).clicked() {
                        self.settings.category = category;
                    }
                }
            });
            ui.separator();
            egui::ScrollArea::vertical().auto_shrink([false, false]).show(ui, |ui| ui.vertical(|ui| {
                ui.set_max_width(560.0);
                ui.spacing_mut().item_spacing.y = 8.0;
                if let Some(error) = self.error.clone() {
                    ui.colored_label(ui.visuals().warn_fg_color, error);
                }
                match self.settings.category {
                    Category::General => self.settings_general(ui),
                    Category::Mixer => self.settings_mixer(ui),
                    Category::Effects => self.settings_effects(ui),
                    Category::Audio => self.settings_audio(ui),
                    Category::Colors => self.settings_colors(ui),
                    Category::Remote => self.settings_remote(ui),
                    Category::Windows => self.settings_windows(ui),
                }
            }));
        });
    }

    fn settings_general(&mut self, ui: &mut egui::Ui) {
        section(ui, "Closing the main window");
        let current = self.snapshot.prefs.close_behavior.clone();
        let label = |b: &str| match b {
            "quit" => "Quit MasterChain",
            "keepRunning" => "Keep running in the background",
            _ => "Ask",
        };
        egui::ComboBox::from_id_salt("close-behavior").selected_text(label(&current)).show_ui(ui, |ui| {
            for b in ["ask", "keepRunning", "quit"] {
                if ui.selectable_label(current == b, label(b)).clicked() {
                    self.set_prefs(|p| p.close_behavior = b.into());
                }
            }
        });

        section(ui, "MasterChain as the system output");
        let mut on = self.snapshot.make_default;
        if toggle(ui, &mut on, "Applications play through MasterChain", "MasterChain is the default output while it runs; off: only applications sent by rules") {
            self.command(if on { "default on" } else { "default off" });
        }

        section(ui, "Safety mute");
        let safety = self.snapshot.safety;
        let mut on = safety.mute;
        if toggle(ui, &mut on, "Mute outputs whose level goes far too high", "At once, until you let them play again (a banner, the Safety buttons in the mixer)") {
            self.command(if on { "safety on" } else { "safety off" });
        }
        let mut limit = self.settings.limit.unwrap_or(safety.limit_db);
        ui.add_enabled_ui(safety.mute, |ui| {
            ui.horizontal(|ui| {
                ui.label("Limit");
                let slider = ui.add(egui::Slider::new(&mut limit, -20.0..=24.0).step_by(0.5).suffix(" dBFS"));
                if slider.changed() {
                    self.settings.limit = Some(limit);
                }
                if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
                    self.command(&format!("safety limit {limit:.1}"));
                    self.settings.limit = None;
                }
            });
        });

        section(ui, "Export & import");
        if self.settings.settings_file.is_empty() {
            self.settings.settings_file = dirs::home_dir().unwrap_or_default().join("MasterChain settings.mcscene").to_string_lossy().into();
        }
        ui.add(egui::TextEdit::singleline(&mut self.settings.settings_file).hint_text("File").desired_width(380.0));
        let file = self.settings.settings_file.trim().to_string();
        ui.horizontal(|ui| {
            if ui.button("Export settings…").on_hover_text("All settings (and the current setup) in one file").clicked() {
                self.error = Some(self.client.request(&format!("export-settings {file}")).unwrap_or_else(|e| e));
            }
            if ui.add_enabled(std::path::Path::new(&file).is_file(), egui::Button::new("Import settings…")).on_hover_text("Takes over the settings of a file saved here or on the Mac (the setup stays)").clicked() {
                self.error = Some(self.client.request(&format!("import-settings {file}")).unwrap_or_else(|e| e));
                self.revision = 0;
            }
        });
        note(ui, "Backups (settings, scenes, chains, presets and the effects they use) are made in the main window: Setup → Backup.");

        section(ui, "Keyboard shortcut");
        note(ui, "A shortcut that opens the mixer from anywhere: the desktop keeps those (Settings → Keyboard → Custom shortcuts). Command: masterchain mixer");
        ui.horizontal(|ui| {
            ui.add(egui::TextEdit::singleline(&mut self.settings.shortcut).hint_text("<Super><Shift>m").desired_width(160.0));
            if ui.button("Add to GNOME").on_hover_text("Adds the shortcut to GNOME's custom shortcuts (gsettings)").clicked() {
                let accel = if self.settings.shortcut.trim().is_empty() { "<Super><Shift>m".to_string() } else { self.settings.shortcut.trim().to_string() };
                self.error = Some(match gnome_shortcut(&accel) {
                    Ok(()) => format!("Shortcut {accel} opens the mixer."),
                    Err(e) => e,
                });
            }
        });

        section(ui, "Language");
        note(ui, "The windows are in English; other languages aren't there yet on Linux.");
    }

    fn settings_mixer(&mut self, ui: &mut egui::Ui) {
        let prefs = self.snapshot.prefs.clone();
        section(ui, "Mixer");
        let names: Vec<String> = self.model.new_app_mix_ids().iter().filter_map(|id| self.model.mixes.iter().position(|m| m.id == *id)).map(|i| self.model.mix_name(i)).collect();
        ui.label(format!("New applications go to: {}", if names.is_empty() { "no mix".to_string() } else { names.join(", ") }));
        note(ui, "Applications that start playing without a rule of their own arrive in these mixes – chosen in the mixer's input matrix and in the rules window. Where everything else plays is set in the input matrix.");
        let mut value = prefs.show_loudness;
        if toggle(ui, &mut value, "Show the loudness (LUFS) of mixes and outputs", "Below the faders: the short-term loudness (EBU R 128, 3 s)") {
            self.set_prefs(|p| p.show_loudness = value);
        }
        let mut value = prefs.source_meter_detail;
        if toggle(ui, &mut value, "Sources' meters with RMS and loudness (LUFS)", "The sources' faders also show their RMS level and loudness after their chain") {
            self.set_prefs(|p| p.source_meter_detail = value);
        }
        let mut value = prefs.hide_idle_sources;
        if toggle(ui, &mut value, "Hide idle sources", "Applications in a mix that play nothing now: their strips hidden") {
            self.set_prefs(|p| p.hide_idle_sources = value);
        }
        ui.horizontal(|ui| {
            ui.label("Fader height");
            let mut extra = prefs.fader_extra;
            let slider = ui.add(egui::Slider::new(&mut extra, -150.0..=300.0).show_value(false));
            if slider.drag_stopped() || (slider.changed() && !slider.dragged()) {
                self.set_prefs(|p| p.fader_extra = extra);
            } else if slider.changed() {
                self.snapshot.prefs.fader_extra = extra;
            }
            if ui.button("Reset").clicked() {
                self.set_prefs(|p| p.fader_extra = 0.0);
            }
        });
        if ui.add_enabled(!prefs.strip_widths.is_empty(), egui::Button::new("Reset all strip widths")).clicked() {
            self.set_prefs(|p| p.strip_widths.clear());
        }
        if ui.button("Mixer…").clicked() {
            self.open(View::Mixer);
        }
    }

    fn settings_effects(&mut self, ui: &mut egui::Ui) {
        let prefs = self.snapshot.prefs.clone();
        section(ui, "JSFX");
        let mut value = prefs.hide_non_audio_jsfx;
        if toggle(ui, &mut value, "Only audio effects", "The browser leaves out JSFX that only process MIDI or make sound of their own (instruments)") {
            self.set_prefs(|p| p.hide_non_audio_jsfx = value);
        }
        let jsfx = folder_list(ui, "jsfx", &prefs.jsfx_folders, &mut self.settings.new_jsfx_folder, "A folder with JSFX (looked in with its subfolders)");
        note(ui, "Also looked in: MasterChain's JSFX folder and REAPER's Effects folder.");

        section(ui, "CLAP effects");
        let clap = folder_list(ui, "clap", &prefs.clap_folders, &mut self.settings.new_clap_folder, "A folder with CLAP plugins");
        note(ui, "Also looked in: ~/.clap, /usr/lib/clap, /usr/local/lib/clap and $CLAP_PATH.");
        if let Some(folders) = jsfx {
            self.set_prefs(|p| p.jsfx_folders = folders);
        }
        if let Some(folders) = clap {
            self.set_prefs(|p| p.clap_folders = folders);
        }
        if ui.button(format!("{}  Look for effects again", look::icon::RELOAD)).clicked() {
            self.command("rescan");
        }
    }

    fn settings_audio(&mut self, ui: &mut egui::Ui) {
        let prefs = self.snapshot.prefs.clone();
        self.settings_combination(ui, &prefs);

        section(ui, "Delay compensation");
        note(ui, "Interfaces take different times to get the sound out. A delay per interface – and per output pair on top – lines them up again (at most 500 ms).");
        let outputs = self.model.outputs.clone();
        let mut devices: Vec<String> = Vec::new();
        for o in &outputs {
            if !devices.contains(&o.device) {
                devices.push(o.device.clone());
            }
        }
        let mut device_delays = prefs.device_delays.clone();
        let mut output_delays = prefs.output_delays.clone();
        let mut changed = false;
        let ms = |ui: &mut egui::Ui, value: &mut f64| ui.add(egui::DragValue::new(value).range(0.0..=500.0).speed(0.1).suffix(" ms").max_decimals(2)).changed();
        egui::Grid::new("delays").spacing([12.0, 6.0]).show(ui, |ui| {
            for device in &devices {
                let name = if device.is_empty() { "System output".to_string() } else { device.clone() };
                ui.strong(name);
                let mut value = device_delays.get(device).copied().unwrap_or(0.0);
                if ms(ui, &mut value) {
                    changed = true;
                    if value > 0.0 { device_delays.insert(device.clone(), value); } else { device_delays.remove(device); }
                }
                ui.end_row();
                for (pair, o) in outputs.iter().enumerate().filter(|(_, o)| &o.device == device) {
                    ui.label(format!("    Outputs {}", self.model.pair_label(pair)));
                    let key = format!("{}:{}", o.device, o.channel);
                    let mut value = output_delays.get(&key).copied().unwrap_or(0.0);
                    if ms(ui, &mut value) {
                        changed = true;
                        if value > 0.0 { output_delays.insert(key, value); } else { output_delays.remove(&key); }
                    }
                    ui.end_row();
                }
            }
        });
        if changed {
            self.set_prefs(|p| {
                p.device_delays = device_delays;
                p.output_delays = output_delays;
            });
        }
        if ui.button("Reset delays").clicked() {
            self.set_prefs(|p| {
                p.device_delays.clear();
                p.output_delays.clear();
            });
        }

        section(ui, "Volume keys");
        let mut on = prefs.volume_keys;
        if toggle(ui, &mut on, "Volume keys set the outputs' volumes", "The desktop's volume keys (and its volume slider) change MasterChain's input; the outputs checked below take the step instead, the input stays at 100 %") {
            self.set_prefs(|p| p.volume_keys = on);
        }
        let mut follows: Vec<bool> = self.model.volumes.iter().map(|v| v.follows_volume_keys).collect();
        let mut changed = false;
        ui.add_enabled_ui(prefs.volume_keys, |ui| {
            ui.horizontal_wrapped(|ui| {
                for (pair, f) in follows.iter_mut().enumerate() {
                    changed |= ui.checkbox(f, format!("Outputs {}", self.model.pair_label(pair))).changed();
                }
            });
            let mut notice = prefs.volume_notice;
            if toggle(ui, &mut notice, "Show the level", "A notice of the desktop (like its volume display) with the outputs' level") {
                self.set_prefs(|p| p.volume_notice = notice);
            }
        });
        if changed {
            for (v, f) in self.model.volumes.iter_mut().zip(follows) {
                v.follows_volume_keys = f;
            }
            self.edited = true;
        }
        note(ui, "For shortcuts of your own: masterchain volume-key up | down | mute [fine]");

        section(ui, "Output volume");
        let mut on = prefs.hardware_volume;
        if toggle(ui, &mut on, "On the interfaces' own level where they have one", "The faders set the interface's volume (its PipeWire sink) – the signal then passes at full level; off: MasterChain scales the signal itself") {
            self.set_prefs(|p| p.hardware_volume = on);
        }

        section(ui, "Fallback");
        let mut on = prefs.fallback;
        if toggle(ui, &mut on, "Play on a fallback interface when one is gone", "The outputs of an interface that was unplugged or failed play on the fallback interface (onto its channels in turn) until it is back") {
            self.set_prefs(|p| p.fallback = on);
        }
        let current = if prefs.fallback_device.is_empty() { "System output".to_string() } else { prefs.fallback_device.clone() };
        let mut choice = None;
        ui.add_enabled_ui(prefs.fallback, |ui| {
            egui::ComboBox::from_label("Fallback interface").selected_text(current).show_ui(ui, |ui| {
                if ui.selectable_label(prefs.fallback_device.is_empty(), "System output").clicked() {
                    choice = Some(String::new());
                }
                for device in &self.snapshot.devices {
                    if ui.selectable_label(prefs.fallback_device == device.name, &device.name).clicked() {
                        choice = Some(device.name.clone());
                    }
                }
            });
        });
        if let Some(device) = choice {
            self.set_prefs(|p| p.fallback_device = device);
        }
    }

    /// "MasterChain Combined": interfaces in order, its channels (each on an interface's
    /// channel or a placeholder), the clock.
    fn settings_combination(&mut self, ui: &mut egui::Ui, prefs: &Prefs) {
        use crate::combination::{Channel, Combination, Member};
        section(ui, "Combined interfaces");
        note(ui, "Several interfaces as one device of MasterChain's (MasterChain Combined, in the outputs' menus): its channels numbered in the order below. An interface that isn't there keeps its channels – silent or on the fallback – so the ones after it keep their numbers.");
        let mut c = prefs.combination.clone();
        let mut changed = false;
        changed |= toggle(ui, &mut c.enabled, "Combine interfaces", "Offers MasterChain Combined as an output device");
        ui.add_enabled_ui(c.enabled, |ui| {
            ui.label(egui::RichText::new("Interfaces (in order)").small().color(widgets::secondary(ui)));
            let mut action: Option<(usize, i32)> = None;
            for (i, m) in c.members.iter().enumerate() {
                ui.horizontal(|ui| {
                    let there = self.snapshot.devices.iter().any(|d| d.name == m.name);
                    ui.label(format!("{}. {}{}", i + 1, m.name, if there { "" } else { "  (not there)" }));
                    ui.weak(format!("{} ch", m.output_names.len()));
                    if ui.add_enabled(i > 0, egui::Button::new(look::icon::CARET_UP).small()).clicked() { action = Some((i, -1)); }
                    if ui.add_enabled(i + 1 < c.members.len(), egui::Button::new(look::icon::CARET_DOWN).small()).clicked() { action = Some((i, 1)); }
                    if ui.small_button(look::icon::TRASH).on_hover_text("Remove (its channels become placeholders)").clicked() { action = Some((i, 0)); }
                });
            }
            match action {
                Some((i, 0)) => { let name = c.members[i].name.clone(); c.remove_member(&name); changed = true; }
                Some((i, d)) => { c.members.swap(i, (i as i32 + d) as usize); changed = true; }
                None => {}
            }
            let mut add = None;
            ui.horizontal(|ui| {
                egui::ComboBox::from_id_salt("combine-add").selected_text("Add interface…").show_ui(ui, |ui| {
                    for d in self.snapshot.devices.iter().filter(|d| d.name != crate::combination::NAME && !c.members.iter().any(|m| m.name == d.name)) {
                        if ui.selectable_label(false, &d.name).clicked() {
                            add = Some(Member { name: d.name.clone(), output_names: d.ports.clone() });
                        }
                    }
                });
                if ui.button("Channels in this order").on_hover_text("Its channels anew: the interfaces' one after the other (your names stay by number)").clicked() {
                    c.rebuild();
                    changed = true;
                }
                if ui.button("Add placeholder").clicked() {
                    c.channels.push(Channel::default());
                    changed = true;
                }
            });
            if let Some(m) = add { c.add_member(m); changed = true; }

            ui.label(egui::RichText::new("Its channels").small().color(widgets::secondary(ui)));
            let places: Vec<(Option<String>, usize, String)> = std::iter::once((None, 0, "Placeholder".to_string()))
                .chain(c.members.iter().flat_map(|m| m.output_names.iter().enumerate().map(move |(i, n)| (Some(m.name.clone()), i, format!("{} · {n}", m.name)))))
                .collect();
            let names = c.channel_names();
            let mut set: Option<(usize, Option<String>, usize)> = None;
            let mut remove = None;
            egui::Grid::new("combined-channels").spacing([10.0, 4.0]).show(ui, |ui| {
                for (n, ch) in c.channels.iter_mut().enumerate() {
                    ui.label(format!("{}", n + 1));
                    let r = ui.add(egui::TextEdit::singleline(&mut ch.name).hint_text(&names[n]).desired_width(140.0));
                    changed |= r.lost_focus();
                    let current = match &ch.device { Some(d) => places.iter().find(|p| p.0.as_ref() == Some(d) && p.1 == ch.index).map_or(format!("{d} · {}", ch.index + 1), |p| p.2.clone()), None => "Placeholder".into() };
                    egui::ComboBox::from_id_salt(("combined-place", n)).selected_text(current).width(220.0).show_ui(ui, |ui| {
                        for p in &places {
                            if ui.selectable_label(p.0 == ch.device && (p.0.is_none() || p.1 == ch.index), &p.2).clicked() {
                                set = Some((n, p.0.clone(), p.1));
                            }
                        }
                    });
                    if ui.small_button(look::icon::X).on_hover_text("Remove this channel (the ones after it move up)").clicked() { remove = Some(n); }
                    ui.end_row();
                }
            });
            if let Some((n, device, index)) = set {
                c.channels[n].device = device;
                c.channels[n].index = index;
                Combination::unique(&mut c.channels, Some(n));
                changed = true;
            }
            if let Some(n) = remove { c.channels.remove(n); changed = true; }
        });
        if changed {
            self.set_prefs(|p| p.combination = c);
        }

        section(ui, "Clock");
        let mut mode = prefs.clock_mode.clone();
        let before = mode.clone();
        ui.radio_value(&mut mode, "pipewire".to_string(), "PipeWire aligns the interfaces (resampling)");
        ui.radio_value(&mut mode, "priority".to_string(), "The first interface there of the list gives the clock");
        if mode != before {
            let devices: Vec<String> = self.snapshot.devices.iter().map(|d| d.name.clone()).filter(|n| n != crate::combination::NAME).collect();
            self.set_prefs(|p| {
                p.clock_mode = mode.clone();
                for d in devices {
                    if !p.clock_order.contains(&d) { p.clock_order.push(d); }
                }
            });
        }
        if mode == "priority" {
            let mut order = prefs.clock_order.clone();
            for d in &self.snapshot.devices {
                if d.name != crate::combination::NAME && !order.contains(&d.name) { order.push(d.name.clone()); }
            }
            let mut moved = None;
            for (i, name) in order.iter().enumerate() {
                ui.horizontal(|ui| {
                    ui.label(format!("{}. {name}", i + 1));
                    if ui.add_enabled(i > 0, egui::Button::new(look::icon::CARET_UP).small()).clicked() { moved = Some(i); }
                });
            }
            if let Some(i) = moved {
                order.swap(i - 1, i);
                self.set_prefs(|p| p.clock_order = order);
            }
            note(ui, "Set as WirePlumber rule (the interfaces' priority.driver); it takes effect once WirePlumber restarts – which interrupts the sound briefly.");
            if ui.button("Restart WirePlumber now").clicked() {
                self.error = Some(self.client.request("clock restart").unwrap_or_else(|e| e));
            }
        }
    }

    fn settings_colors(&mut self, ui: &mut egui::Ui) {
        let prefs = self.snapshot.prefs.clone();
        section(ui, "Colors");
        let mut value = prefs.color_by_pair;
        if toggle(ui, &mut value, "Color by output pair", "The outputs' strips, cards and the mixes' output buttons in the pair's color") {
            self.set_prefs(|p| p.color_by_pair = value);
        }
        let mut colors: Vec<[u8; 3]> = (0..self.model.pair_count()).map(|p| prefs.pair_colors.get(p).copied().unwrap_or(PAIR_COLORS[p % PAIR_COLORS.len()])).collect();
        let mut changed = false;
        egui::Grid::new("pair-colors").spacing([12.0, 6.0]).show(ui, |ui| {
            for (pair, color) in colors.iter_mut().enumerate() {
                ui.label(format!("Outputs {}", self.model.pair_label(pair)));
                changed |= ui.color_edit_button_srgb(color).changed();
                ui.end_row();
            }
        });
        if changed {
            self.set_prefs(|p| p.pair_colors = colors);
        }
        if ui.button("Reset colors").clicked() {
            self.set_prefs(|p| p.pair_colors.clear());
        }
    }

    fn settings_remote(&mut self, ui: &mut egui::Ui) {
        let remote = self.snapshot.remote.clone();
        section(ui, "OSC");
        let mut on = remote.osc.enabled;
        if toggle(ui, &mut on, "Receive OSC", "REAPER's addresses: tracks are the mixes and their sources (as in a REAPER export of the mixer); the master is outputs 1/2") {
            self.command(if on { "remote osc on" } else { "remote osc off" });
        }
        ui.horizontal(|ui| {
            ui.label("Port");
            let text = self.settings.osc_port.get_or_insert_with(|| remote.osc.port.to_string());
            let field = ui.add(egui::TextEdit::singleline(text).desired_width(70.0));
            if field.lost_focus() {
                let port = text.trim().to_string();
                self.settings.osc_port = None;
                self.command(&format!("remote osc port {port}"));
            }
        });
        ui.horizontal(|ui| {
            ui.label("Feedback to");
            let current = if remote.osc.feedback_port == 0 { String::new() } else { format!("{} {}", remote.osc.feedback_host, remote.osc.feedback_port) };
            if self.settings.feedback.is_empty() {
                self.settings.feedback = current;
            }
            let field = ui.add(egui::TextEdit::singleline(&mut self.settings.feedback).hint_text("host port").desired_width(200.0));
            if field.lost_focus() {
                let value = self.settings.feedback.trim().to_string();
                if !value.is_empty() {
                    self.command(&format!("remote osc feedback {value}"));
                }
            }
        });
        note(ui, "Names, faders, mutes, effects and meters go back to this address (motor faders, touch screens).");

        section(ui, "MIDI");
        let mut on = remote.midi.enabled;
        if toggle(ui, &mut on, "MIDI controls", "Through JACK: a client “MasterChain MIDI”; right-click a fader in the mixer to learn a control") {
            self.command(if on { "remote midi on" } else { "remote midi off" });
        }
        let mut sends = Vec::new();
        for (label, current, field, command) in [("Input", remote.midi.input.clone(), &mut self.settings.midi_input, "input"), ("Output", remote.midi.output.clone(), &mut self.settings.midi_output, "output")] {
            let mut send = None;
            ui.horizontal(|ui| {
                ui.label(label);
                let text = field.get_or_insert(current);
                let edit = ui.add(egui::TextEdit::singleline(text).hint_text("all / none (JACK port)").desired_width(260.0));
                if edit.lost_focus() {
                    send = Some(format!("remote midi {command} {}", text.trim()));
                    *field = None;
                }
            });
            if let Some(command) = send {
                sends.push(command.trim_end().to_string());
            }
        }
        for command in sends {
            self.command(&command);
        }
        ui.label(egui::RichText::new("Learned controls").strong());
        if self.snapshot.midi_controls.is_empty() {
            note(ui, "None yet: right-click a fader in the mixer → MIDI Learn.");
        }
        let mut forget = None;
        egui::Grid::new("midi-controls").spacing([12.0, 4.0]).show(ui, |ui| {
            for (control, address) in &self.snapshot.midi_controls {
                ui.label(control);
                ui.label(egui::RichText::new(address).monospace());
                if ui.small_button("Forget").clicked() {
                    forget = Some(address.clone());
                }
                ui.end_row();
            }
        });
        if let Some(address) = forget {
            self.command(&format!("remote midi forget {address}"));
        }
    }

    fn settings_windows(&mut self, ui: &mut egui::Ui) {
        let prefs = self.snapshot.prefs.clone();
        let appearance = self.snapshot.appearance;
        section(ui, "Windows");
        let mut on = appearance.glass;
        if toggle(ui, &mut on, "Glass windows", "Glass panels, as on the Mac") {
            self.command(if on { "appearance glass" } else { "appearance classic" });
        }
        let mut on = appearance.transparent;
        if toggle(ui, &mut on, "Transparent windows", "The desktop shows through (needs a compositor)") {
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
        let mut value = prefs.reduce_graphics;
        if toggle(ui, &mut value, "Reduce graphics load", "Meters at 10 frames per second at most") {
            self.set_prefs(|p| p.reduce_graphics = value);
        }
        ui.horizontal(|ui| {
            ui.label("Meters refresh");
            for fps in [5, 10, 15, 20, 25, 30, 60] {
                if ui.selectable_label(prefs.meter_fps == fps, format!("{fps}")).clicked() {
                    self.set_prefs(|p| p.meter_fps = fps);
                }
            }
            ui.label("fps");
        });
        note(ui, "Fewer frames leave the computer more time for the audio.");
    }
}

fn section(ui: &mut egui::Ui, title: &str) {
    ui.add_space(6.0);
    ui.label(egui::RichText::new(title).strong().size(15.0));
}

fn note(ui: &mut egui::Ui, text: &str) {
    ui.label(egui::RichText::new(text).small().color(widgets::secondary(ui)));
}

/// A switch with its label; true when it was switched.
fn toggle(ui: &mut egui::Ui, on: &mut bool, label: &str, help: &str) -> bool {
    ui.horizontal(|ui| {
        let changed = widgets::switch(ui, on, help).changed();
        ui.label(label).on_hover_text(help);
        changed
    })
    .inner
}

/// Folders with a remove button each and a field to add one; the new list when it changed.
fn folder_list(ui: &mut egui::Ui, id: &str, folders: &[String], new: &mut String, hint: &str) -> Option<Vec<String>> {
    let mut result = None;
    for (i, folder) in folders.iter().enumerate() {
        ui.horizontal(|ui| {
            let missing = !std::path::Path::new(folder).is_dir();
            let text = egui::RichText::new(folder).monospace();
            ui.label(if missing { text.strikethrough().weak() } else { text }).on_hover_text(if missing { "Not there" } else { "" });
            if ui.small_button("Remove").clicked() {
                let mut list = folders.to_vec();
                list.remove(i);
                result = Some(list);
            }
        });
    }
    ui.horizontal(|ui| {
        ui.add(egui::TextEdit::singleline(new).id_salt(("folder", id)).hint_text(hint).desired_width(320.0));
        let path = new.trim().to_string();
        let ok = std::path::Path::new(&path).is_dir() && !folders.contains(&path);
        if ui.add_enabled(ok, egui::Button::new("Add folder")).clicked() {
            let mut list = folders.to_vec();
            list.push(path);
            new.clear();
            result = Some(list);
        }
    });
    result
}

/// Adds (or updates) a GNOME custom shortcut that opens the mixer.
fn gnome_shortcut(accel: &str) -> Result<(), String> {
    use std::process::Command;
    const LIST: &str = "org.gnome.settings-daemon.plugins.media-keys";
    const PATH: &str = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/masterchain/";
    let run = |args: &[&str]| -> Result<String, String> {
        let out = Command::new("gsettings").args(args).output().map_err(|e| format!("gsettings: {e}"))?;
        if out.status.success() { Ok(String::from_utf8_lossy(&out.stdout).trim().to_string()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
    };
    let current = run(&["get", LIST, "custom-keybindings"])?;
    if !current.contains(PATH) {
        let mut paths: Vec<String> = current.trim_start_matches("@as").trim().trim_matches(['[', ']']).split(',').map(|p| p.trim().to_string()).filter(|p| !p.is_empty()).collect();
        paths.push(format!("'{PATH}'"));
        run(&["set", LIST, "custom-keybindings", &format!("[{}]", paths.join(", "))])?;
    }
    let schema = format!("{LIST}.custom-keybinding:{PATH}");
    let program = std::env::current_exe().map(|p| p.to_string_lossy().to_string()).unwrap_or_else(|_| "masterchain".into());
    run(&["set", &schema, "name", "MasterChain mixer"])?;
    run(&["set", &schema, "command", &format!("{program} mixer")])?;
    run(&["set", &schema, "binding", accel])?;
    Ok(())
}
