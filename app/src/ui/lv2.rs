//! LV2 plugin windows.

use super::*;

impl App {
    pub(super) fn lv2_world(&mut self) -> &masterchain_lv2::World {
        self.lv2_world.get_or_insert_with(masterchain_lv2::World::load)
    }

    /// "Plugin window" for an LV2 effect that has its own window.
    pub(super) fn plugin_window_button(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = &self.model.chains[pair][index];
        if let EffectKind::Clap { .. } = slot.kind {
            // Shown by the service, which runs the plugin.
            let id = slot.id;
            let Some(info) = self.plugin(id).filter(|p| p.has_window).cloned() else { return };
            if ui.add(egui::Button::new("Plugin window").selected(info.window_open)).on_hover_text("The plugin's own window").clicked() {
                let action = if info.window_open { "close" } else { "open" };
                let display = std::env::var("DISPLAY").unwrap_or_default();
                self.command(&format!("clap-gui {id} {action} {display}"));
            }
            return;
        }
        let EffectKind::Lv2 { uri, name, .. } = &slot.kind else { return };
        let (id, uri, name) = (slot.id, uri.clone(), name.clone());
        if !self.lv2_has_ui.contains_key(&uri) {
            let kind = self.lv2_world().ui_info(&uri).map(|u| u.kind);
            self.lv2_has_ui.insert(uri.clone(), kind);
        }
        let Some(kind) = self.lv2_has_ui[&uri] else { return };
        if kind.needs_helper() {
            // GTK windows: in a helper process of their own.
            let running = self.lv2_helpers.get_mut(&id).is_some_and(|c| matches!(c.try_wait(), Ok(None)));
            if !running {
                self.lv2_helpers.remove(&id);
            }
            if ui.add(egui::Button::new("Plugin window").selected(running)).on_hover_text("The plugin's own window").clicked() {
                if let Some(mut child) = self.lv2_helpers.remove(&id) {
                    let _ = child.kill();
                    let _ = child.wait();
                } else {
                    let exe = std::env::current_exe().map_err(|e| e.to_string());
                    match exe.and_then(|exe| std::process::Command::new(exe).args(["lv2-ui", &id.to_string()]).spawn().map_err(|e| e.to_string())) {
                        Ok(child) => {
                            self.lv2_helpers.insert(id, child);
                        }
                        Err(e) => self.error = Some(format!("The plugin window couldn't be opened: {e}")),
                    }
                }
            }
            return;
        }
        let open = self.lv2_uis.contains_key(&id);
        if ui.add(egui::Button::new("Plugin window").selected(open)).on_hover_text("The plugin's own window").clicked() {
            if open {
                self.lv2_uis.remove(&id);
            } else {
                let title = format!("{name} – {}", self.model.pair_label(pair));
                match self.lv2_world().open_ui(&uri, &title) {
                    Ok(window) => {
                        self.lv2_uis.insert(id, window);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
        }
    }

    /// "Own process": the plugin runs in a process of its own, so a crash only stops it.
    pub(super) fn process_toggle(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = &mut self.model.chains[pair][index];
        if !matches!(slot.kind, EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. }) {
            return;
        }
        let mut own = slot.separate_process;
        let toggle = ui
            .toggle_value(&mut own, "Own process")
            .on_hover_text("Run the plugin in a process of its own: if it crashes, only this effect stops (its audio passes through) and it can be restarted.");
        if toggle.changed() {
            slot.separate_process = own;
            self.edited = true;
        }
    }

    /// Keeps the open plugin windows going and their values in step with the setup.
    pub(super) fn drive_plugin_uis(&mut self) {
        let ids: Vec<Uuid> = self.lv2_uis.keys().copied().collect();
        for id in ids {
            let position = self.model.chains.iter().enumerate().find_map(|(p, c)| c.iter().position(|s| s.id == id).map(|i| (p, i)));
            let Some((pair, index)) = position else {
                self.lv2_uis.remove(&id); // the effect was removed
                continue;
            };
            let Some(window) = self.lv2_uis.get_mut(&id) else { continue };
            if !window.idle() {
                self.lv2_uis.remove(&id);
                continue;
            }
            let EffectKind::Lv2 { controls, .. } = &mut self.model.chains[pair][index].kind else { continue };
            for (port, value) in window.take_changes() {
                if let Some(symbol) = window.symbol(port) {
                    controls.insert(symbol.to_string(), value);
                    window.noted(port, value);
                    self.edited = true;
                }
            }
            for (symbol, value) in controls.iter() {
                if let Some(port) = window.port(symbol) {
                    window.set(port, *value);
                }
            }
            // Meters and other output values from the running plugin.
            if let Ok(answer) = self.client.request(&format!("lv2-outputs {id}")) {
                for (port, value) in answer.split_whitespace().filter_map(|pv| pv.split_once('=')) {
                    if let (Ok(port), Ok(value)) = (port.parse(), value.parse()) {
                        window.set(port, value);
                    }
                }
            }
        }
    }
}
