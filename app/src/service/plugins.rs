//! The service's effects: loading and syncing them, their values and states, the browser's list,
//! JSFX files and headers.

use super::*;

impl Service {
    /// Loads the JSFX effects the setup has and doesn't have yet (and drops removed ones);
    /// passes slider changes to the loaded ones.
    pub(super) fn sync_plugins(&mut self) {
        let (sample_rate, block_size) = self.engine.as_ref().map_or((48_000.0, 1024), |e| (e.sample_rate, e.block_size));
        let mut present = Vec::new();
        for chain in self.model.chains.iter().chain(self.model.mix_chains.values()) {
            for slot in chain {
                let pluggable = matches!(slot.kind, EffectKind::Jsfx { .. } | EffectKind::Lv2 { .. } | EffectKind::Clap { .. });
                if slot.separate_process && pluggable {
                    present.push(slot.id);
                    // In a process of its own: loaded there; here only the values go to it.
                    self.jsfx.remove(&slot.id);
                    self.lv2.remove(&slot.id);
                    self.clap.remove(&slot.id);
                    let (kind, root) = match &slot.kind {
                        EffectKind::Jsfx { path, sliders } => {
                            let path = resolve_jsfx(path, &self.folders.jsfx);
                            let root = self.folders.jsfx.iter().find(|f| Path::new(&path).starts_with(f)).map(|f| f.to_string_lossy().into_owned());
                            (EffectKind::Jsfx { path, sliders: sliders.clone() }, root)
                        }
                        other => (other.clone(), None),
                    };
                    let key = crate::bridge::key_of(&kind, sample_rate);
                    let current = self.bridges.get(&slot.id).filter(|b| b.key == key).cloned();
                    match current {
                        Some(bridge) => {
                            if bridge.alive() {
                                let values = json::to_string(&kind).unwrap_or_default().replace('\n', " ");
                                let mut last = bridge.last_values.lock().unwrap();
                                if *last != values {
                                    let _ = bridge.request(&format!("set {values}"));
                                    *last = values;
                                }
                            }
                        }
                        // A crashed one stays (its audio passes through) until restarted.
                        None if self.plugin_errors.contains_key(&slot.id) && self.bridges.contains_key(&slot.id) => {}
                        None => match crate::bridge::Bridge::start(slot.id, &kind, root.as_deref(), sample_rate, block_size) {
                            Ok(bridge) => {
                                self.plugin_errors.remove(&slot.id);
                                self.bridges.insert(slot.id, Arc::new(bridge));
                            }
                            Err(e) => {
                                self.bridges.remove(&slot.id);
                                self.plugin_errors.insert(slot.id, e);
                            }
                        },
                    }
                    continue;
                }
                self.bridges.remove(&slot.id);
                if let EffectKind::Clap { id, params, state, .. } = &slot.kind {
                    present.push(slot.id);
                    match self.clap.get(&slot.id) {
                        Some((loaded, plugin)) if loaded == id && plugin.sample_rate == sample_rate => {
                            for (&param, &value) in params {
                                if plugin.value(param).is_some_and(|v| v != value) {
                                    plugin.set(param, value);
                                }
                            }
                        }
                        _ => {
                            let values: Vec<(u32, f64)> = params.iter().map(|(k, v)| (*k, *v)).collect();
                            match self.clap_host.instantiate(id, sample_rate, block_size, &values, state.as_deref()) {
                                Ok(plugin) => {
                                    self.plugin_errors.remove(&slot.id);
                                    self.clap.insert(slot.id, (id.clone(), Arc::new(plugin)));
                                }
                                Err(e) => {
                                    self.clap.remove(&slot.id);
                                    self.plugin_errors.insert(slot.id, e);
                                }
                            }
                        }
                    }
                    continue;
                }
                if let EffectKind::Lv2 { uri, controls, .. } = &slot.kind {
                    present.push(slot.id);
                    match self.lv2.get(&slot.id) {
                        Some((loaded, plugin)) if loaded == uri && plugin.sample_rate == sample_rate => {
                            for (symbol, &value) in controls {
                                if plugin.value(symbol).is_some_and(|v| v != value) {
                                    plugin.set(symbol, value);
                                }
                            }
                        }
                        _ => {
                            let world = self.lv2_world.get_or_insert_with(masterchain_lv2::World::load);
                            let values: Vec<(String, f32)> = controls.iter().map(|(s, v)| (s.clone(), *v)).collect();
                            match world.instantiate(uri, sample_rate, block_size, &values) {
                                Ok(plugin) => {
                                    self.plugin_errors.remove(&slot.id);
                                    self.lv2.insert(slot.id, (uri.clone(), Arc::new(plugin)));
                                }
                                Err(e) => {
                                    self.lv2.remove(&slot.id);
                                    self.plugin_errors.insert(slot.id, e);
                                }
                            }
                        }
                    }
                    continue;
                }
                let EffectKind::Jsfx { path, sliders } = &slot.kind else { continue };
                present.push(slot.id);
                let path = resolve_jsfx(path, &self.folders.jsfx);
                match self.jsfx.get(&slot.id) {
                    Some((loaded, fx)) if *loaded == path && fx.sample_rate == sample_rate => {
                        for (&index, &value) in sliders {
                            if fx.slider(index) != value {
                                fx.set_slider(index, value);
                            }
                        }
                    }
                    _ => {
                        let values: Vec<(u32, f64)> = sliders.iter().map(|(&i, &v)| (i, v)).collect();
                        let root = self.folders.jsfx.iter().find(|f| Path::new(&path).starts_with(f)).map(|f| f.to_string_lossy().into_owned());
                        match Jsfx::load_with_root(&path, root.as_deref(), sample_rate, block_size, &values) {
                            Ok(fx) => {
                                self.plugin_errors.remove(&slot.id);
                                self.jsfx.insert(slot.id, (path, Arc::new(fx)));
                            }
                            Err(e) => {
                                self.jsfx.remove(&slot.id);
                                self.plugin_errors.insert(slot.id, e);
                            }
                        }
                    }
                }
            }
        }
        // Removed effects: the engine may still hold them until the next configuration is in.
        self.jsfx.retain(|id, _| present.contains(id));
        self.lv2.retain(|id, _| present.contains(id));
        self.clap.retain(|id, _| present.contains(id));
        self.bridges.retain(|id, _| present.contains(id));
        self.plugin_errors.retain(|id, _| present.contains(id));
    }

    /// Takes over slider values the effects changed themselves.
    pub(super) fn pull_plugin_values(&mut self) {
        for chain in self.model.chains.iter_mut().chain(self.model.mix_chains.values_mut()) {
            for slot in chain {
                if let (EffectKind::Jsfx { sliders, .. }, Some((_, fx))) = (&mut slot.kind, self.jsfx.get(&slot.id)) {
                    sliders.extend(fx.slider_values());
                }
                if let (EffectKind::Lv2 { controls, .. }, Some((_, plugin))) = (&mut slot.kind, self.lv2.get(&slot.id)) {
                    controls.extend(plugin.values());
                }
                if let (EffectKind::Clap { params, .. }, Some((_, plugin))) = (&mut slot.kind, self.clap.get(&slot.id)) {
                    params.extend(plugin.values());
                }
                // In a process of its own: asked there.
                if let Some(bridge) = self.bridges.get(&slot.id).filter(|b| b.alive()) {
                    let Ok(answer) = bridge.request("values") else { continue };
                    let pairs = answer.split_whitespace().filter_map(|kv| kv.split_once('='));
                    match &mut slot.kind {
                        EffectKind::Jsfx { sliders, .. } => sliders.extend(pairs.filter_map(|(k, v)| Some((k.parse::<u32>().ok()?, v.parse::<f64>().ok()?)))),
                        EffectKind::Lv2 { controls, .. } => controls.extend(pairs.filter_map(|(k, v)| Some((k.to_string(), v.parse::<f32>().ok()?)))),
                        EffectKind::Clap { params, .. } => params.extend(pairs.filter_map(|(k, v)| Some((k.parse::<u32>().ok()?, v.parse::<f64>().ok()?)))),
                        _ => {}
                    }
                    // What the effect changed itself isn't a change to send back.
                    *bridge.last_values.lock().unwrap() = json::to_string(&slot.kind).unwrap_or_default().replace('\n', " ");
                }
            }
        }
    }

    /// Effects whose process has crashed: shown as such (their audio passes through).
    pub(super) fn check_bridges(&mut self) {
        let crashed: Vec<Uuid> = self.bridges.iter().filter(|(id, b)| !b.alive() && !self.plugin_errors.contains_key(id)).map(|(id, _)| *id).collect();
        for id in crashed {
            self.plugin_errors.insert(id, "The plugin's process has crashed – its audio passes through. Restart it, or run it inside MasterChain again.".into());
            self.message = Some("A plugin in its own process has crashed; the rest keeps running.".into());
            self.revision += 1;
        }
    }

    pub(super) fn plugin_infos(&self) -> Vec<PluginInfo> {
        let jsfx = self.jsfx.iter().map(|(id, (path, fx))| info_jsfx(*id, path, fx));
        let lv2 = self.lv2.iter().map(|(id, (_, plugin))| info_lv2(*id, plugin));
        let clap = self.clap.iter().map(|(id, (_, plugin))| info_clap(*id, plugin));
        // Effects in their own process: what they reported (CLAP: window state asked now).
        let bridged = self.bridges.iter().filter(|(id, _)| !self.plugin_errors.contains_key(id)).map(|(id, bridge)| {
            let mut info = bridge.info.clone();
            info.slot = *id;
            if info.has_window {
                if let Ok(open) = bridge.request("gui-open") {
                    info.window_open = open == "1";
                }
            }
            info
        });
        let failed = self.plugin_errors.iter().map(|(id, e)| PluginInfo { slot: *id, error: Some(e.clone()), ..Default::default() });
        jsfx.chain(lv2).chain(clap).chain(bridged).chain(failed).collect()
    }

    /// Takes over the whole state of the CLAP plugins (for saving to a file).
    pub(super) fn pull_plugin_states(&mut self) {
        for chain in self.model.chains.iter_mut().chain(self.model.mix_chains.values_mut()) {
            for slot in chain {
                if let (EffectKind::Clap { state, .. }, Some((_, plugin))) = (&mut slot.kind, self.clap.get(&slot.id)) {
                    if let Some(saved) = plugin.save_state() {
                        *state = Some(saved);
                    }
                }
                if let (EffectKind::Clap { state, .. }, Some(bridge)) = (&mut slot.kind, self.bridges.get(&slot.id).filter(|b| b.alive())) {
                    use base64::Engine;
                    let saved = bridge.request("state").ok().and_then(|t| base64::engine::general_purpose::STANDARD.decode(t.trim()).ok());
                    if let Some(saved) = saved.filter(|s| !s.is_empty()) {
                        *state = Some(saved);
                    }
                }
            }
        }
    }


    /// Everything the browser offers: JSFX from the folders, installed LV2 effects.
    pub(super) fn browser_entries(&mut self) -> &[BrowserEntry] {
        if self.browser.is_none() {
            // Settings: only JSFX that process audio (no MIDI-only effects, no instruments).
            let not_audio: std::collections::HashSet<String> = if self.prefs.hide_non_audio_jsfx {
                masterchain_core::jsfx::scan(&self.folders.jsfx, 20_000).into_iter().filter(|e| e.midi_only || e.instrument).map(|e| e.path).collect()
            } else {
                Default::default()
            };
            let mut entries: Vec<BrowserEntry> = jsfx_files(&self.folders.jsfx)
                .into_iter()
                .filter(|(_, path)| !not_audio.contains(path))
                .map(|(name, path)| {
                    let (folder, file) = name.rsplit_once('/').unwrap_or(("", &name));
                    let (title, author) = jsfx_header(Path::new(&path));
                    let file = file.strip_suffix(".jsfx").unwrap_or(file);
                    BrowserEntry {
                        kind: "jsfx".into(),
                        id: path.clone(),
                        name: title.unwrap_or_else(|| file.to_string()),
                        category: folder.to_string(),
                        author: author.unwrap_or_default(),
                    }
                })
                .collect();
            entries.extend(self.clap_host.effects().into_iter().map(|d| BrowserEntry {
                kind: "clap".into(),
                category: d
                    .features
                    .iter()
                    .find(|f| !matches!(f.as_str(), "audio-effect" | "stereo" | "mono" | "surround" | "ambisonic"))
                    .map(|f| {
                        let mut c = f.replace('-', " ");
                        if let Some(first) = c.get_mut(0..1) {
                            first.make_ascii_uppercase();
                        }
                        c
                    })
                    .unwrap_or_else(|| "Other".into()),
                id: d.id,
                name: d.name,
                author: d.vendor,
            }));
            let world = self.lv2_world.get_or_insert_with(masterchain_lv2::World::load);
            entries.extend(world.effects().into_iter().map(|d| BrowserEntry {
                kind: "lv2".into(),
                id: d.uri,
                name: d.name,
                category: match d.class.trim_end_matches(" Plugin") {
                    "" | "Plugin" => "Other".to_string(),
                    class => class.to_string(),
                },
                author: d.author,
            }));
            self.browser = Some(entries);
        }
        self.browser.as_deref().unwrap_or_default()
    }
}

/// JSFX effects in the folders (recursive), as (name relative to its folder, path) – found as
/// the macOS app finds them (`masterchain_core::jsfx`).
pub fn jsfx_files(folders: &[PathBuf]) -> Vec<(String, String)> {
    masterchain_core::jsfx::scan(folders, 20_000)
        .into_iter()
        .map(|entry| {
            let file = Path::new(&entry.path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            let name = if entry.folder.is_empty() { file } else { format!("{}/{}", entry.folder, file) };
            (name, entry.path)
        })
        .collect()
}

/// What a window shows of a loaded JSFX.
pub(crate) fn info_jsfx(slot: Uuid, path: &str, fx: &Jsfx) -> PluginInfo {
    PluginInfo {
        factory_presets: Some(format!("{path}.rpl")).filter(|p| Path::new(p).is_file()),
        latency: fx.latency(),
        slot,
        name: fx.info.name.clone(),
        author: fx.info.author.clone(),
        sliders: fx
            .info
            .sliders
            .iter()
            .filter(|s| s.visible)
            .map(|s| SliderInfo {
                index: s.index,
                name: s.name.clone(),
                default: s.default,
                min: s.min,
                max: s.max,
                step: s.step,
                choices: s.choices.clone(),
                ..Default::default()
            })
            .collect(),
        gfx: fx.info.gfx,
        ..Default::default()
    }
}

/// What a window shows of a loaded LV2 plugin.
pub(crate) fn info_lv2(slot: Uuid, plugin: &masterchain_lv2::Plugin) -> PluginInfo {
    PluginInfo {
        slot,
        name: plugin.name.clone(),
        sliders: plugin
            .controls
            .iter()
            .enumerate()
            .map(|(i, c)| SliderInfo {
                index: i as u32,
                symbol: c.symbol.clone(),
                name: c.name.clone(),
                default: c.default as f64,
                min: c.min as f64,
                max: c.max as f64,
                step: if c.integer { 1.0 } else { 0.0 },
                choices: c.choices.iter().map(|(_, l)| l.clone()).collect(),
                choice_values: c.choices.iter().map(|(v, _)| *v as f64).collect(),
                toggle: c.toggled,
                log: c.logarithmic,
            })
            .collect(),
        ..Default::default()
    }
}

/// What a window shows of a loaded CLAP plugin.
pub(crate) fn info_clap(slot: Uuid, plugin: &masterchain_clap::Plugin) -> PluginInfo {
    PluginInfo {
        slot,
        latency: plugin.latency(),
        name: plugin.name.clone(),
        sliders: plugin
            .params
            .iter()
            .map(|p| SliderInfo {
                index: p.id,
                // A real group ("Filter/Envelope"), not an internal name some plugins put there.
                name: if p.module.contains(['/', ' ']) { format!("{} · {}", p.module, p.name) } else { p.name.clone() },
                default: p.default,
                min: p.min,
                max: p.max,
                step: if p.stepped { 1.0 } else { 0.0 },
                choices: p.choices.clone(),
                ..Default::default()
            })
            .collect(),
        has_window: plugin.has_gui(),
        window_open: plugin.gui_open(),
        ..Default::default()
    }
}

/// A JSFX's name (`desc:`) and author (`author:`) from the top of its file.
fn jsfx_header(path: &Path) -> (Option<String>, Option<String>) {
    let Ok(mut file) = std::fs::File::open(path) else { return (None, None) };
    let mut head = vec![0u8; 4096];
    let n = std::io::Read::read(&mut file, &mut head).unwrap_or(0);
    let text = String::from_utf8_lossy(&head[..n]);
    let field = |key: &str| {
        text.lines()
            .find_map(|l| l.trim_start().strip_prefix(key))
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
    };
    (field("desc:"), field("author:"))
}

/// The effect's file on this machine: as saved, or – for a file saved on another machine (e.g.
/// a Mac) – the same file in one of the JSFX folders.
pub fn resolve_jsfx(path: &str, folders: &[PathBuf]) -> String {
    if Path::new(path).exists() {
        return path.to_string();
    }
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    // The longest tail that exists in a folder ("Effects/Category/Name" → "Category/Name" …).
    for start in 0..parts.len() {
        let tail = parts[start..].join("/");
        for folder in folders {
            let candidate = folder.join(&tail);
            if candidate.is_file() {
                return candidate.to_string_lossy().into_owned();
            }
        }
    }
    path.to_string()
}

