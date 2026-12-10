//! The browser: all effects and FX chains, like REAPER's "Add FX" window.

use super::*;

impl App {
    pub(super) fn open_browser(&mut self, pair: usize) {
        self.browser.target = pair;
        self.browser.mix = self.lent_mix.filter(|_| pair + 1 == self.model.chains.len()).map(|m| self.model.mixes[m].chain_key());
        self.browser.replace = None;
        self.open(View::Browser);
    }

    pub(super) fn load_browser(&mut self, rescan: bool) {
        if rescan {
            let _ = self.client.request("rescan");
        }
        match self.client.request("list plugins").and_then(|t| json::from_str::<Vec<BrowserEntry>>(&t).map_err(|e| e.to_string())) {
            Ok(entries) => self.browser.entries = entries,
            Err(e) => self.error = Some(e),
        }
        self.browser.loaded = true;
        self.revision = 0; // chain list too
    }

    /// The items of the chosen category matching the search.
    pub(super) fn browser_items(&self) -> Vec<BrowserEntry> {
        let b = &self.browser;
        let builtin = || BrowserEntry { kind: "eq".into(), id: "eq".into(), name: "10-band EQ".into(), category: "Built-in".into(), author: "MasterChain".into() };
        let chains = || self.lists.chains.iter().map(|n| BrowserEntry { kind: "chain".into(), id: n.clone(), name: n.clone(), category: "FX chain".into(), author: String::new() });
        let mut items: Vec<BrowserEntry> = match &b.category {
            Category::All => std::iter::once(builtin()).chain(b.entries.iter().cloned()).collect(),
            Category::BuiltIn => vec![builtin()],
            Category::Kind(kind) => b.entries.iter().filter(|e| e.kind == *kind).cloned().collect(),
            Category::Sub(kind, category) => b.entries.iter().filter(|e| e.kind == *kind && e.category == *category).cloned().collect(),
            Category::Chains => chains().collect(),
        };
        let search = b.search.trim().to_lowercase();
        if !search.is_empty() {
            items.retain(|e| search.split_whitespace().all(|w| format!("{} {} {}", e.name, e.category, e.author).to_lowercase().contains(w)));
        }
        items
    }

    /// Adds the effect (or loads the chain) to the target pair – or puts it in the place of
    /// the effect being replaced, with that one's gain staging and bypass.
    pub(super) fn browser_use(&mut self, item: &BrowserEntry) {
        if let Some(key) = self.browser.mix.clone() {
            self.browser_use_mix(item, &key);
            return;
        }
        let pair = self.browser.target;
        if pair >= self.model.chains.len() {
            return;
        }
        let replace = self.browser.replace.take().filter(|(p, _)| *p == pair && item.kind != "chain");
        let before: Vec<Uuid> = self.model.chains[pair].iter().map(|s| s.id).collect();
        self.browser_add(item, pair, replace.is_none());
        let Some((_, old)) = replace else { return };
        // The new one is the slot that wasn't there before; it goes in the old one's place.
        let chain = &self.model.chains[pair];
        let (Some(new_index), Some(old_index)) =
            (chain.iter().position(|s| !before.contains(&s.id)), chain.iter().position(|s| s.id == old))
        else {
            return;
        };
        let mut slot = self.model.chains[pair].remove(new_index);
        let previous = &self.model.chains[pair][old_index];
        slot.bypassed = previous.bypassed;
        slot.input_gain = previous.input_gain;
        slot.output_gain = previous.output_gain;
        let id = slot.id;
        self.model.chains[pair].insert(old_index, slot);
        self.model.remove_slot(pair, old_index + 1);
        self.edited = true;
        self.open_effect(pair, id);
    }

    /// Adds the effect to the end of a mix's chain.
    fn browser_use_mix(&mut self, item: &BrowserEntry, key: &str) {
        let Some(m) = self.model.mixes.iter().position(|x| x.chain_key() == *key) else { return };
        match item.kind.as_str() {
            "eq" => {
                let index = self.model.lend_mix_chain(key);
                let id = self.model.add_eq(index);
                self.model.return_mix_chain();
                if let Some(id) = id {
                    self.edited = true;
                    self.selected.insert(self.model.chains.len(), id);
                }
            }
            "chain" => self.error = Some("FX chains can only be loaded into an output's chain for now.".into()),
            kind => {
                let what = match kind {
                    "lv2" => format!("lv2:{}", item.id),
                    "clap" => format!("clap:{}", item.id),
                    _ => item.id.clone(),
                };
                self.command(&format!("add {key} {what}"));
                self.fetch();
                if let Some(id) = self.model.mix_chains.get(key).and_then(|c| c.last()).map(|s| s.id) {
                    self.selected.insert(self.model.chains.len(), id);
                }
            }
        }
        self.open(View::MixChain(m));
    }

    /// Adds the effect (or loads the chain) to the end of the pair's chain; `open`: shows it.
    pub(super) fn browser_add(&mut self, item: &BrowserEntry, pair: usize, open: bool) {
        let label = self.model.pair_label(pair);
        match item.kind.as_str() {
            "eq" => {
                if let Some(id) = self.model.add_eq(pair) {
                    self.edited = true;
                    if open {
                        self.open_effect(pair, id);
                    }
                }
            }
            "chain" => {
                self.command(&format!("chain {label} {}", item.id));
                self.open(View::Chain(pair));
            }
            kind => {
                let what = match kind {
                    "lv2" => format!("lv2:{}", item.id),
                    "clap" => format!("clap:{}", item.id),
                    _ => item.id.clone(),
                };
                self.command(&format!("add {label} {what}"));
                self.fetch();
                if let Some(id) = self.model.chains[pair].last().filter(|_| open && self.error.is_none()).map(|s| s.id) {
                    self.open_effect(pair, id);
                }
            }
        }
    }

    pub(super) fn browser_view(&mut self, ui: &mut egui::Ui) {
        if !self.browser.loaded {
            self.load_browser(false);
        }
        egui::Panel::top("browser-top").show(ui, |ui| {
            ui.add_space(6.0);
            ui.horizontal(|ui| {
                let search = ui.add(egui::TextEdit::singleline(&mut self.browser.search).hint_text("Search effects…").desired_width(260.0));
                if !self.browser.focused {
                    search.request_focus();
                    self.browser.focused = true;
                }
                ui.label("Add to");
                let pairs: Vec<usize> = self.model.active_pairs();
                let target = self.browser.target;
                egui::ComboBox::from_id_salt("browser-target").width(70.0).selected_text(self.model.pair_label(target)).show_ui(ui, |ui| {
                    for p in pairs {
                        if ui.selectable_label(p == target, self.model.pair_label(p)).clicked() {
                            self.browser.target = p;
                        }
                    }
                });
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if ui.button("Rescan").on_hover_text("Look for new JSFX and LV2 effects").clicked() {
                        self.load_browser(true);
                    }
                });
            });
            ui.add_space(4.0);
        });
        let items = self.browser_items();
        let selected = self.browser.selected.clone().and_then(|(kind, id)| items.iter().find(|e| e.kind == kind && e.id == id).cloned());
        egui::Panel::bottom("browser-bottom").show(ui, |ui| {
            ui.add_space(4.0);
            ui.horizontal(|ui| {
                match &selected {
                    Some(item) => {
                        ui.strong(&item.name);
                        ui.weak(match item.kind.as_str() {
                            "lv2" | "clap" => item.id.clone(),
                            "jsfx" => item.id.clone(),
                            _ => item.category.clone(),
                        });
                    }
                    None if self.browser.replace.is_some() => {
                        ui.weak(format!("{} effects · double-click replaces the effect on {}", items.len(), self.model.pair_label(self.browser.target)));
                    }
                    None => {
                        ui.weak(format!("{} effects · double-click adds to {}", items.len(), self.model.pair_label(self.browser.target)));
                    }
                }
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    let Some(item) = selected.clone() else { return };
                    if item.kind == "chain" {
                        if ui.button("Delete").clicked() {
                            self.command(&format!("delete-chain {}", item.id));
                            self.browser.selected = None;
                        }
                        if ui.add(egui::Button::new("Load").selected(true)).clicked() {
                            self.browser_use(&item);
                        }
                    } else if ui.add(egui::Button::new(if self.browser.replace.is_some() { "Replace" } else { "Add" }).selected(true)).clicked() {
                        self.browser_use(&item);
                    }
                });
            });
            ui.add_space(2.0);
        });
        egui::Panel::left("browser-categories").resizable(true).default_size(190.0).size_range(140.0..=320.0).show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            egui::ScrollArea::vertical().show(ui, |ui| self.categories(ui));
        });
        egui::CentralPanel::default().show(ui, |ui| {
            theme::backdrop(ui, &self.snapshot.appearance);
            let widths = [ui.available_width() * 0.42, 52.0, ui.available_width() * 0.25];
            ui.horizontal(|ui| {
                for (title, width) in ["Name", "Type", "Category"].iter().zip(widths) {
                    cell(ui, width, 18.0, egui::Label::new(egui::RichText::new(*title).weak()));
                }
                ui.label(egui::RichText::new("Author").weak());
            });
            ui.separator();
            let row_height = 22.0;
            let mut chosen = None;
            egui::ScrollArea::vertical().auto_shrink(false).show_rows(ui, row_height, items.len(), |ui, range| {
                for item in &items[range] {
                    let is_selected = selected.as_ref().is_some_and(|s| s.kind == item.kind && s.id == item.id);
                    ui.horizontal(|ui| {
                        let name = ui
                            .allocate_ui_with_layout(egui::vec2(widths[0], row_height - 2.0), egui::Layout::top_down_justified(egui::Align::Min), |ui| {
                                ui.add(egui::Button::selectable(is_selected, &item.name).truncate())
                            })
                            .inner;
                        let kind = match item.kind.as_str() {
                            "jsfx" => "JS",
                            "lv2" => "LV2",
                            "clap" => "CLAP",
                            "chain" => "Chain",
                            _ => "Built-in",
                        };
                        cell(ui, widths[1], row_height - 2.0, egui::Label::new(egui::RichText::new(kind).weak()));
                        cell(ui, widths[2], row_height - 2.0, egui::Label::new(&item.category).truncate());
                        ui.add(egui::Label::new(egui::RichText::new(&item.author).weak()).truncate());
                        if name.clicked() {
                            self.browser.selected = Some((item.kind.clone(), item.id.clone()));
                        }
                        if name.double_clicked() {
                            chosen = Some(item.clone());
                        }
                    });
                }
            });
            if let Some(item) = chosen {
                self.browser_use(&item);
            }
        });
    }

    pub(super) fn categories(&mut self, ui: &mut egui::Ui) {
        let mut pick = |ui: &mut egui::Ui, category: Category, text: String, indent: bool| {
            ui.horizontal(|ui| {
                if indent {
                    ui.add_space(14.0);
                }
                if ui.add(egui::Button::selectable(self.browser.category == category, text).truncate()).clicked() {
                    self.browser.category = category;
                    self.browser.selected = None;
                }
            });
        };
        let count = |kind: &str| self.browser.entries.iter().filter(|e| e.kind == kind).count();
        let (jsfx, lv2, clap) = (count("jsfx"), count("lv2"), count("clap"));
        let groups = |kind: &str| {
            let mut names: Vec<String> = self.browser.entries.iter().filter(|e| e.kind == kind && !e.category.is_empty()).map(|e| e.category.clone()).collect();
            names.sort_by_key(|n| n.to_lowercase());
            names.dedup();
            names
        };
        let (jsfx_groups, lv2_groups, clap_groups) = (groups("jsfx"), groups("lv2"), groups("clap"));
        let chains = self.lists.chains.len();
        pick(ui, Category::All, "All effects".into(), false);
        pick(ui, Category::BuiltIn, "Built-in".into(), false);
        pick(ui, Category::Kind("jsfx".into()), format!("JSFX ({jsfx})"), false);
        for g in jsfx_groups {
            pick(ui, Category::Sub("jsfx".into(), g.clone()), g, true);
        }
        pick(ui, Category::Kind("clap".into()), format!("CLAP ({clap})"), false);
        for g in clap_groups {
            pick(ui, Category::Sub("clap".into(), g.clone()), g, true);
        }
        pick(ui, Category::Kind("lv2".into()), format!("LV2 ({lv2})"), false);
        for g in lv2_groups {
            pick(ui, Category::Sub("lv2".into(), g.clone()), g, true);
        }
        ui.separator();
        pick(ui, Category::Chains, format!("FX chains ({chains})"), false);
    }

    /// The pair's chain preset: choose, save, save as, rename, delete.
    pub(super) fn preset_bar(&mut self, ui: &mut egui::Ui, pair: usize) {
        let (name, modified) = self.snapshot.chain_presets.get(pair).cloned().unwrap_or_default();
        let label = self.model.pair_label(pair);
        let shown = match (name.is_empty(), modified) {
            (true, _) => "No preset".to_string(),
            (false, true) => format!("{name} ✱"),
            (false, false) => name.clone(),
        };
        let mut load = None;
        egui::ComboBox::from_id_salt(("preset", pair)).width(ui.available_width() - 8.0).selected_text(shown).show_ui(ui, |ui| {
            if self.lists.chains.is_empty() {
                ui.weak("No saved chains");
            }
            for chain in &self.lists.chains {
                if ui.selectable_label(*chain == name, chain).clicked() {
                    load = Some(chain.clone());
                }
            }
        });
        if let Some(chain) = load {
            self.command(&format!("chain {label} {chain}"));
        }
        ui.horizontal(|ui| {
            let save = ui.add_enabled(!name.is_empty() && modified, egui::Button::new("Save")).on_hover_text("Save the changes to this preset");
            if save.clicked() {
                self.command(&format!("save-chain {label} {name}"));
            }
            form_menu(ui, "Save as…", |ui| {
                if self.preset_edit.is_empty() {
                    self.preset_edit = name.clone();
                }
                ui.add(egui::TextEdit::singleline(&mut self.preset_edit).hint_text("Preset name").desired_width(160.0));
                let new = self.preset_edit.trim().to_string();
                let exists = self.lists.chains.contains(&new);
                if ui.add_enabled(!new.is_empty(), egui::Button::new(if exists { "Replace" } else { "Save" })).clicked() {
                    self.command(&format!("save-chain {label} {new}"));
                    self.preset_edit.clear();
                    ui.close();
                }
            });
            ui.add_enabled_ui(!name.is_empty(), |ui| {
                form_menu(ui, "⋯", |ui| {
                    ui.label("Rename to");
                    if self.rename_edit.is_empty() {
                        self.rename_edit = name.clone();
                    }
                    ui.add(egui::TextEdit::singleline(&mut self.rename_edit).desired_width(160.0));
                    let new = self.rename_edit.trim().to_string();
                    if ui.add_enabled(!new.is_empty() && new != name, egui::Button::new("Rename")).clicked() {
                        self.command(&format!("rename-chain {name}\t{new}"));
                        self.rename_edit.clear();
                        ui.close();
                    }
                    ui.separator();
                    if ui.button(format!("Delete “{name}”")).clicked() {
                        self.command(&format!("delete-chain {name}"));
                        ui.close();
                    }
                });
            });
        });
    }
}
