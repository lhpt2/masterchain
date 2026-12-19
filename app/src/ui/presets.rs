//! Effect presets (EQ and JSFX), as in REAPER and on the Mac: factory presets from the `.rpl`
//! next to a plugin, yours in REAPER's preset files (`presets/js-<plugin>.ini`).

use super::*;
use masterchain_core::reaper;
use masterchain_core::reaper_presets::{self, JsPreset};

impl App {
    /// The plugin a slot's presets belong to (as REAPER names it): the JSFX, or the built-in
    /// EQ's JSFX.
    pub(super) fn preset_plugin(&self, slot: &EffectSlot) -> Option<String> {
        match &slot.kind {
            EffectKind::Eq { .. } => Some(reaper::EQ_JSFX_PATH.into()),
            EffectKind::Jsfx { path, .. } => Some(path.clone()),
            _ => None,
        }
    }

    /// Your presets of a plugin, from REAPER's preset files in both folders (a name once: the
    /// folder saved in wins).
    fn user_presets(&self, plugin: &str) -> Vec<JsPreset> {
        let file = reaper_presets::js_file_name(plugin);
        let mut seen = std::collections::HashSet::new();
        self.folders
            .preset_folders()
            .iter()
            .flat_map(|folder| reaper_presets::load(&folder.join(&file)))
            .filter(|p| seen.insert(p.name.clone()))
            .collect()
    }

    pub(super) fn banks(&mut self, slot: &EffectSlot) -> Option<&(Option<rpl::Bank>, Vec<JsPreset>)> {
        if !self.preset_banks.contains_key(&slot.id) {
            let plugin = self.preset_plugin(slot)?;
            let factory = self.plugin(slot.id).and_then(|p| p.factory_presets.clone()).and_then(|p| rpl::Bank::load(std::path::Path::new(&p)));
            let user = self.user_presets(&plugin);
            self.preset_banks.insert(slot.id, (factory, user));
        }
        self.preset_banks.get(&slot.id)
    }

    /// The effect's current values as preset sliders.
    pub(super) fn current_sliders(&self, slot: &EffectSlot) -> std::collections::BTreeMap<u32, f64> {
        match &slot.kind {
            EffectKind::Eq { profile_id } => self.model.profiles.get(profile_id).map(|p| p.preset_sliders().into_iter().collect()).unwrap_or_default(),
            EffectKind::Jsfx { sliders, .. } => sliders.clone(),
            _ => Default::default(),
        }
    }

    pub(super) fn apply_preset(&mut self, pair: usize, index: usize, name: &str, values: &std::collections::BTreeMap<u32, f64>) {
        let slot = &mut self.model.chains[pair][index];
        match &mut slot.kind {
            EffectKind::Eq { profile_id } => {
                if let Some(profile) = self.model.profiles.get_mut(profile_id) {
                    profile.apply_preset_sliders(values);
                }
            }
            EffectKind::Jsfx { sliders, .. } => sliders.extend(values.iter().map(|(k, v)| (*k, *v))),
            _ => return,
        }
        self.applied_preset.insert(slot.id, name.to_string());
        self.edited = true;
    }

    /// Preset menu of an EQ or JSFX: the presets that come with it, yours, save, delete.
    pub(super) fn effect_presets(&mut self, ui: &mut egui::Ui, pair: usize, index: usize) {
        let slot = self.model.chains[pair][index].clone();
        if let EffectKind::Lv2 { uri, name, .. } = &slot.kind {
            self.lv2_preset_menu(ui, pair, index, uri, name);
            return;
        }
        if self.preset_plugin(&slot).is_none() {
            return;
        }
        let current = self.applied_preset.get(&slot.id).cloned();
        let mut apply = None;
        let mut save = None;
        let mut delete = None;
        form_menu(ui, current.clone().map_or("Presets".to_string(), |n| format!("Preset: {n}")), |ui| {
            let Some((factory, user)) = self.banks(&slot).cloned() else { return };
            egui::ScrollArea::vertical().max_height(320.0).show(ui, |ui| {
                if let Some(factory) = factory.filter(|b| !b.presets.is_empty()) {
                    ui.weak("Factory");
                    for preset in &factory.presets {
                        if ui.selectable_label(current.as_deref() == Some(preset.name.as_str()), &preset.name).clicked() {
                            apply = Some((preset.name.clone(), preset.sliders.clone()));
                        }
                    }
                    ui.separator();
                }
                ui.weak("Yours");
                if user.is_empty() {
                    ui.weak("  none yet");
                }
                for preset in &user {
                    if ui.selectable_label(current.as_deref() == Some(preset.name.as_str()), &preset.name).clicked() {
                        apply = Some((preset.name.clone(), preset.sliders.clone()));
                    }
                }
            });
            ui.separator();
            ui.horizontal(|ui| {
                if self.preset_save_name.is_empty() {
                    self.preset_save_name = current.clone().unwrap_or_default();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_save_name).hint_text("Preset name").desired_width(150.0));
                let name = self.preset_save_name.trim().to_string();
                let exists = user.iter().any(|p| p.name == name);
                if ui.add_enabled(!name.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    save = Some(name);
                }
            });
            if let Some(name) = current.clone().filter(|n| user.iter().any(|p| p.name == *n)) {
                if ui.button(format!("Delete “{name}”")).clicked() {
                    delete = Some(name);
                }
            }
            if apply.is_some() || save.is_some() || delete.is_some() {
                ui.close();
            }
        });
        if let Some((name, values)) = apply {
            self.apply_preset(pair, index, &name, &values);
        }
        if save.is_some() || delete.is_some() {
            let Some(plugin) = self.preset_plugin(&slot) else { return };
            let file = reaper_presets::js_file_name(&plugin);
            let mut result = Ok(());
            if let Some(name) = save {
                // into the folder presets are saved in
                let path = self.folders.preset_folders()[0].join(&file);
                let mut presets = reaper_presets::load(&path);
                reaper_presets::set(&mut presets, JsPreset { name: name.clone(), sliders: self.current_sliders(&slot), data: vec![] });
                result = reaper_presets::save(&path, &presets);
                self.applied_preset.insert(slot.id, name);
            }
            if let Some(name) = delete {
                // from every folder that has it
                for folder in self.folders.preset_folders() {
                    let path = folder.join(&file);
                    let mut presets = reaper_presets::load(&path);
                    if presets.iter().any(|p| p.name == name) {
                        presets.retain(|p| p.name != name);
                        result = result.and(reaper_presets::save(&path, &presets));
                    }
                }
                self.applied_preset.remove(&slot.id);
            }
            if let Err(e) = result {
                self.error = Some(format!("The preset couldn't be saved: {e}"));
            }
            self.preset_banks.clear(); // other slots of the same effect share the file
            self.preset_save_name.clear();
        }
    }

    /// LV2 presets: the plugin's own and yours (preset bundles in ~/.lv2).
    pub(super) fn lv2_preset_menu(&mut self, ui: &mut egui::Ui, pair: usize, index: usize, uri: &str, plugin_name: &str) {
        let id = self.model.chains[pair][index].id;
        let current = self.applied_preset.get(&id).cloned();
        let mut apply = None;
        let mut save = None;
        let mut delete = None;
        form_menu(ui, current.clone().map_or("Presets".to_string(), |n| format!("Preset: {n}")), |ui| {
            if !self.lv2_presets.contains_key(uri) {
                let list = self.lv2_world().presets(uri);
                self.lv2_presets.insert(uri.to_string(), list);
            }
            let presets = self.lv2_presets[uri].clone();
            egui::ScrollArea::vertical().max_height(320.0).show(ui, |ui| {
                for (title, user) in [("Factory", false), ("Yours", true)] {
                    let group: Vec<&masterchain_lv2::Preset> = presets.iter().filter(|p| p.user == user).collect();
                    if group.is_empty() && !user {
                        continue;
                    }
                    ui.weak(title);
                    if group.is_empty() {
                        ui.weak("  none yet");
                    }
                    for preset in group {
                        if ui.selectable_label(current.as_deref() == Some(preset.label.as_str()), &preset.label).clicked() {
                            apply = Some(preset.clone());
                        }
                    }
                    if !user {
                        ui.separator();
                    }
                }
            });
            ui.separator();
            ui.horizontal(|ui| {
                if self.preset_save_name.is_empty() {
                    self.preset_save_name = current.clone().unwrap_or_default();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_save_name).hint_text("Preset name").desired_width(150.0));
                let name = self.preset_save_name.trim().to_string();
                let exists = presets.iter().any(|p| p.user && p.label == name);
                if ui.add_enabled(!name.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    save = Some(name);
                }
            });
            if let Some(mine) = current.as_ref().and_then(|n| presets.iter().find(|p| p.user && p.label == *n)) {
                if ui.button(format!("Delete “{}”", mine.label)).clicked() {
                    delete = Some(mine.clone());
                }
            }
            if apply.is_some() || save.is_some() || delete.is_some() {
                ui.close();
            }
        });
        if let Some(preset) = apply {
            let values = self.lv2_world().preset_values(&preset.uri);
            if let EffectKind::Lv2 { controls, .. } = &mut self.model.chains[pair][index].kind {
                controls.extend(values);
                self.edited = true;
            }
            self.applied_preset.insert(id, preset.label);
        }
        if let Some(label) = save {
            let values: Vec<(String, f32)> = match &self.model.chains[pair][index].kind {
                EffectKind::Lv2 { controls, .. } => controls.iter().map(|(k, v)| (k.clone(), *v)).collect(),
                _ => Vec::new(),
            };
            let (uri, plugin_name) = (uri.to_string(), plugin_name.to_string());
            match self.lv2_world().save_preset(&uri, &plugin_name, &label, &values) {
                Ok(_) => {
                    self.applied_preset.insert(id, label);
                }
                Err(e) => self.error = Some(format!("The preset couldn't be saved: {e}")),
            }
            self.lv2_presets.remove(&uri);
            self.preset_save_name.clear();
        }
        if let Some(preset) = delete {
            if let Err(e) = self.lv2_world().delete_preset(&preset) {
                self.error = Some(format!("The preset couldn't be deleted: {e}"));
            }
            self.applied_preset.remove(&id);
            self.lv2_presets.remove(uri);
        }
    }
}
