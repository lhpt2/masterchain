//! The control socket's commands (windows and the command line).

use super::*;

impl Service {
    pub(super) fn pair(&self, text: &str) -> Result<usize, String> {
        parse_pair(text, self.model.pair_count(), self.model.channels()).ok_or_else(|| format!("There is no output “{text}”."))
    }

    /// Adds an effect (eq, clap:<id>, lv2:<uri>, a JSFX name or path) to the end of a chain.
    fn add_effect(&mut self, pair: usize, what: &str) -> Result<Option<Uuid>, String> {
        Ok(if what.eq_ignore_ascii_case("eq") {
            self.model.add_eq(pair)
        } else if let Some(id) = what.strip_prefix("clap:") {
            let name = self.browser_entries().iter().find(|e| e.kind == "clap" && e.id == id).map(|e| e.name.clone());
            let name = name.ok_or_else(|| format!("The CLAP plugin {id} isn't installed."))?;
            self.model.add_clap(pair, id, &name)
        } else if let Some(uri) = what.strip_prefix("lv2:") {
            let name = self.browser_entries().iter().find(|e| e.kind == "lv2" && e.id == uri).map(|e| e.name.clone());
            let name = name.ok_or_else(|| format!("The LV2 plugin {uri} isn't installed."))?;
            self.model.add_lv2(pair, uri, &name)
        } else {
            let files = jsfx_files(&self.folders.jsfx);
            let path = files
                .iter()
                .find(|(name, path)| name == what || path == what)
                .or_else(|| files.iter().find(|(name, _)| name.rsplit('/').next() == Some(what)))
                .map(|(_, path)| path.clone())
                .or_else(|| Path::new(what).is_file().then(|| what.to_string()))
                .ok_or_else(|| format!("There is no JSFX effect “{what}”."))?;
            self.model.add_jsfx(pair, &path)
        })
    }

    /// Runs one command; the answer for "ok …" or the error message.
    pub(super) fn handle(&mut self, line: &str) -> Result<String, String> {
        let (command, rest) = line.split_once(' ').unwrap_or((line, ""));
        let rest = rest.trim();
        match command {
            // For windows.
            "poll" => {
                let meters = self.engine.as_ref().map(|e| e.meters.take()).unwrap_or_default();
                let levels: Vec<String> = meters.iter().map(|m| format!("{m:.4}")).collect();
                // The outputs the safety mute silenced: "s<mask>" at the end.
                Ok(format!("{} {} s{}", self.revision, levels.join(" "), self.safety_muted()))
            }
            "prefs" => {
                // prefs <JSON>: the settings window's preferences
                self.prefs = json::from_str(rest).map_err(|e| format!("prefs <JSON>: {e}"))?;
                self.apply_folders();
                self.push_config(); // delay compensation
                self.apply_clock();
                let destinations = self.destinations(); // fallback
                if let Some(engine) = &mut self.engine {
                    engine.connect(&destinations);
                }
                self.save_settings();
                Ok(String::new())
            }
            "export-settings" => {
                if rest.is_empty() {
                    return Err("export-settings <file>".into());
                }
                self.save();
                std::fs::copy(&self.folders.settings, rest).map_err(|e| format!("Couldn't write {rest}: {e}"))?;
                Ok(format!("Settings exported to {rest}."))
            }
            "import-settings" => {
                // takes over the settings of a file (a MasterChain state or scene, from Linux or the Mac)
                let text = std::fs::read_to_string(rest).map_err(|e| format!("Couldn't read {rest}: {e}"))?;
                let scene = masterchain_core::scene::from_file_text(&text, std::path::Path::new(rest)).map_err(|e| format!("{rest}: {e}"))?;
                let settings = scene.all_settings.ok_or("There are no settings in it.")?;
                self.apply_scene_settings(&settings);
                self.save_settings();
                self.changed();
                Ok(format!("Settings imported from {rest}."))
            }
            "export-mixer" => {
                // export-mixer <file> [project]
                let (path, project) = match rest.strip_suffix(" project") {
                    Some(p) => (p.trim(), true),
                    None => (rest, false),
                };
                if path.is_empty() {
                    return Err("export-mixer <file> [project]".into());
                }
                let text = masterchain_core::reaper::mixer_to_tracks(&self.model.reaper_mixer(), project);
                std::fs::write(path, text).map_err(|e| format!("Couldn't write {path}: {e}"))?;
                Ok(format!("Exported to {path}."))
            }
            "import-mixer" => {
                if rest.is_empty() {
                    return Err("import-mixer <file>".into());
                }
                let text = std::fs::read_to_string(rest).map_err(|e| format!("Couldn't read {rest}: {e}"))?;
                let name = std::path::Path::new(rest).file_stem().and_then(|s| s.to_str()).unwrap_or("REAPER");
                let imported = masterchain_core::reaper::tracks_to_mixer(&text, name);
                let count = self.model.import_reaper(imported.mixer);
                self.changed();
                let mut note = format!("Imported {count} mix(es).");
                if imported.skipped_effects > 0 {
                    note += &format!(" {} effect(s) MasterChain doesn't run were left out.", imported.skipped_effects);
                }
                if !imported.skipped_tracks.is_empty() {
                    note += &format!(" Tracks left out: {}.", imported.skipped_tracks.join(", "));
                }
                Ok(note)
            }
            "safety" => {
                // safety on|off | limit <dBFS> | release
                match rest.split_whitespace().collect::<Vec<_>>().as_slice() {
                    ["on"] => self.safety.mute = true,
                    ["off"] => self.safety.mute = false,
                    ["limit", db] => self.safety.limit_db = db.parse::<f64>().map_err(|_| "safety limit <dBFS>")?.clamp(-20.0, 24.0),
                    ["release"] => {
                        if let Some(engine) = self.engine.as_ref() {
                            engine.meters.params().reset_safety(u64::MAX);
                        }
                        return Ok(String::new());
                    }
                    [] => return Ok(format!("{} {:+.1} dBFS, muted now: {:b}", if self.safety.mute { "on" } else { "off" }, self.safety.limit_db, self.safety_muted())),
                    _ => return Err("safety on|off | limit <dBFS> | release".into()),
                }
                self.save_settings();
                self.changed();
                Ok(String::new())
            }
            "mixer-meters" => {
                // Per mix, source (by chain key) and output: peaks, RMS, loudness (momentary,
                // short-term LUFS; none: -70).
                #[derive(serde::Serialize)]
                struct Level {
                    peak: [f32; 2],
                    rms: [f32; 2],
                    lufs: [f32; 2],
                }
                #[derive(serde::Serialize, Default)]
                struct Levels {
                    mixes: Vec<Level>,
                    sources: std::collections::BTreeMap<String, Level>,
                    pairs: Vec<Level>,
                }
                let Some(engine) = self.engine.as_ref() else { return json::to_string(&Levels::default()).map_err(|e| e.to_string()) };
                let lufs = |(m, s): (Option<f32>, Option<f32>)| [m.unwrap_or(-70.0), s.unwrap_or(-70.0)];
                let params = engine.meters.params();
                let mut levels = Levels::default();
                for m in 0..self.model.mixes.len() {
                    let (l, r) = engine.meters.take_mix(m);
                    let (rl, rr) = params.mix_rms(m);
                    levels.mixes.push(Level { peak: [l, r], rms: [rl, rr], lufs: lufs(params.mix_loudness(m)) });
                }
                for (k, s) in masterchain_core::mixer::engine_sources(&self.model.mixes).iter().enumerate() {
                    let (l, r) = engine.meters.take_source(k);
                    let (rl, rr) = params.source_rms(k);
                    levels.sources.insert(s.chain_key.clone(), Level { peak: [l, r], rms: [rl, rr], lufs: lufs(params.source_loudness(k)) });
                }
                let rms = params.rms();
                for p in 0..self.model.pair_count() {
                    let r = [rms.get(2 * p).copied().unwrap_or(0.0), rms.get(2 * p + 1).copied().unwrap_or(0.0)];
                    levels.pairs.push(Level { peak: [0.0; 2], rms: r, lufs: lufs(params.pair_loudness(p)) });
                }
                json::to_string(&levels).map_err(|e| e.to_string())
            }
            "clock" => {
                // clock restart: WirePlumber anew, so the clock rule takes effect.
                if rest != "restart" {
                    return Err("clock restart".into());
                }
                self.apply_clock();
                let out = std::process::Command::new("systemctl").args(["--user", "restart", "wireplumber"]).output().map_err(|e| format!("systemctl: {e}"))?;
                if out.status.success() { Ok("WirePlumber restarted – the clock rule applies.".into()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
            }
            "volume-key" => {
                // volume-key up|down|mute [fine]: as the Mac's volume keys, on the outputs that
                // follow them (for keyboard shortcuts of the desktop).
                let mut words = rest.split_whitespace();
                let key = words.next().unwrap_or_default();
                let size = if words.next() == Some("fine") { 1.0 / 64.0 } else { 1.0 / 16.0 };
                let done = match key {
                    "up" => self.volume_step(1.0, size, false),
                    "down" => self.volume_step(-1.0, size, false),
                    "mute" => self.volume_step(0.0, size, true),
                    _ => return Err("volume-key up|down|mute [fine]".into()),
                };
                if done { Ok(String::new()) } else { Err("No output follows the volume keys.".into()) }
            }
            "engine-status" => {
                // CPU (JACK's DSP load, %), dropouts, period, sample rate, output latency (ms).
                let Some(engine) = self.engine.as_ref() else { return json::to_string(&EngineStatus::default()).map_err(|e| e.to_string()) };
                let delay = self.delay_ms().into_iter().fold(0.0, f64::max);
                let period = engine.block_size as f64 / engine.sample_rate * 1000.0;
                let status = EngineStatus {
                    cpu: engine.cpu_load(),
                    xruns: engine.xruns.load(Ordering::Relaxed),
                    block: engine.block_size,
                    rate: engine.sample_rate,
                    latency_ms: period + delay,
                    missing: self.model.outputs.iter().enumerate().filter(|(_, t)| !self.output_present(t)).map(|(p, _)| p).collect(),
                };
                json::to_string(&status).map_err(|e| e.to_string())
            }
            "snapshot" => json::to_string(&self.snapshot()).map_err(|e| e.to_string()),
            "set-state" => {
                let state: State = json::from_str(rest).map_err(|e| e.to_string())?;
                self.model.apply_state(state);
                self.changed();
                Ok(self.revision.to_string())
            }
            "undo" | "redo" => {
                if self.step_history(command == "undo") {
                    Ok(self.revision.to_string())
                } else {
                    Err(format!("Nothing to {command}."))
                }
            }
            "clear-message" => {
                self.message = None;
                self.revision += 1;
                Ok(String::new())
            }
            // Also for the command line.
            "start" => {
                self.start();
                self.message.clone().filter(|_| self.engine.is_none()).map_or(Ok(String::new()), Err)
            }
            "stop" => {
                self.stop();
                Ok(String::new())
            }
            "status" => Ok(format!(
                "{} · {} output(s) · {}",
                if self.engine.is_some() { "running" } else { "stopped" },
                self.model.pair_count(),
                if self.model.scene_name.is_empty() { "no scene" } else { &self.model.scene_name },
            )),
            "rescan" => {
                self.devices = Engine::devices();
                self.find_system_output();
                let destinations = self.destinations();
                if let Some(engine) = &mut self.engine {
                    engine.connect(&destinations);
                }
                self.browser = None;
                self.lv2_world = None; // read again (new plugins); loaded ones keep theirs
                self.clap_host.rescan();
                self.revision += 1;
                Ok(String::new())
            }
            "add-output" => {
                // add-output [<channel> <device>]: a new pair; without: the next free channels.
                let target = match rest.split_once(' ') {
                    Some((channel, device)) => OutputTarget { device: device.trim().to_string(), channel: channel.parse().map_err(|_| "add-output [<channel> <device>]")? },
                    None => self.next_free_output(),
                };
                let pair = self.model.add_output(target);
                self.changed();
                Ok(self.model.pair_label(pair))
            }
            "remote" => {
                // remote | remote osc on|off | remote osc port <n> | remote osc feedback <host> <port> | remote osc pattern <file>
                let words: Vec<&str> = rest.split_whitespace().collect();
                let usage = "remote osc on|off | port <n> | feedback [<host>] <port> | pattern [<file>] · remote midi on|off | input|output [<port>] | learn <address> | forget <address> | controls";
                                match words.as_slice() {
                    [] => return json::to_string(&self.remote).map_err(|e| e.to_string()),
                    ["osc", "on"] => self.remote.osc.enabled = true,
                    ["osc", "off"] => self.remote.osc.enabled = false,
                    ["osc", "port", n] => self.remote.osc.port = n.parse().map_err(|_| usage)?,
                    ["osc", "feedback", port] => {
                        self.remote.osc.feedback_host.clear();
                        self.remote.osc.feedback_port = port.parse().map_err(|_| usage)?;
                    }
                    ["osc", "feedback", host, port] => {
                        self.remote.osc.feedback_host = host.to_string();
                        self.remote.osc.feedback_port = port.parse().map_err(|_| usage)?;
                    }
                    ["osc", "pattern"] => self.remote.osc.pattern_file.clear(),
                    ["midi", "on"] => self.remote.midi.enabled = true,
                    ["midi", "off"] => self.remote.midi.enabled = false,
                    ["midi", "input"] => self.remote.midi.input.clear(),
                    ["midi", "output"] => self.remote.midi.output.clear(),
                    ["midi", "input", ..] => self.remote.midi.input = rest.splitn(3, ' ').nth(2).unwrap_or("").trim().to_string(),
                    ["midi", "output", ..] => self.remote.midi.output = rest.splitn(3, ' ').nth(2).unwrap_or("").trim().to_string(),
                    ["midi", "learn", address] => {
                        self.learning = Some(address.to_string());
                        // as on the Mac: MIDI goes on for it
                        if !self.remote.midi.enabled {
                            self.remote.midi.enabled = true;
                            self.save_settings();
                        }
                        return Ok(format!("Move a control on the MIDI device for {address}."));
                    }
                    ["midi", "forget", address] => {
                        self.midi_bindings.retain(|b| b.address != *address);
                        let _ = std::fs::write(remote::bindings_path(&self.folders), masterchain_core::control::write_bindings(&self.midi_bindings));
                        return Ok(String::new());
                    }
                    ["midi", "controls"] => {
                        return Ok(self.midi_bindings.iter().map(|b| format!("{} → {}", masterchain_core::control::control_title(b.control), b.address)).collect::<Vec<_>>().join("\n"));
                    }
                    ["osc", "pattern", ..] => self.remote.osc.pattern_file = rest.splitn(3, ' ').nth(2).unwrap_or("").trim().to_string(),
                    _ => return Err(usage.into()),
                }
                self.save_settings();
                Ok(String::new())
            }
            "rules" => json::to_string(&self.rules).map_err(|e| e.to_string()),
            "set-rules" => {
                self.rules = json::from_str(rest).map_err(|e| e.to_string())?;
                self.save_settings();
                self.sync_pair_sinks();
                self.apply_rules();
                Ok(String::new())
            }
            "streams" => {
                let outputs = self.model.pair_count();
                let streams: Vec<StreamInfo> = crate::pipewire::streams()
                    .into_iter()
                    .filter(|s| !s.is_ours())
                    .map(|s| StreamInfo { id: s.id, output: crate::rules::target(&self.rules, &s.properties, outputs), properties: s.properties })
                    .collect();
                json::to_string(&streams).map_err(|e| e.to_string())
            }
            "default-outputs" => {
                // The outputs set up anew from the defaults.
                let targets = self.default_outputs();
                self.model.set_outputs(targets);
                self.changed();
                Ok(String::new())
            }
            "output-defaults" => {
                // output-defaults all | main-only | main system | main <channel> <device>
                match rest.split_once(' ').unwrap_or((rest, "")) {
                    ("all", _) => self.output_defaults.only_main = false,
                    ("main-only", _) => self.output_defaults.only_main = true,
                    ("main", "system") => self.output_defaults.main = None,
                    ("main", target) => {
                        let (channel, device) = target.split_once(' ').ok_or("output-defaults main system | <channel> <device>")?;
                        let channel = channel.parse().map_err(|_| "output-defaults main <channel> <device>")?;
                        self.output_defaults.main = Some(OutputTarget { device: device.trim().to_string(), channel });
                    }
                    _ => return Err("output-defaults all | main-only | main system | main <channel> <device>".into()),
                }
                self.save_settings();
                Ok(String::new())
            }
            "remove-output" => {
                let pair = self.pair(rest)?;
                if !self.model.remove_output(pair) {
                    return Err("The first output stays.".into());
                }
                crate::rules::output_removed(&mut self.rules, pair);
                self.save_settings();
                self.pair_sinks.clear(); // numbered by pair: made anew
                self.changed();
                self.sync_pair_sinks();
                self.apply_rules();
                Ok(String::new())
            }
            "output" => {
                // output <pair> system | <channel> <device>
                let (pair, target) = rest.split_once(' ').ok_or("output <pair> system | <channel> <device>")?;
                let pair = self.pair(pair)?;
                let target = match target.trim().split_once(' ') {
                    _ if target.trim() == "system" => OutputTarget::system(),
                    Some((channel, device)) => OutputTarget { device: device.trim().to_string(), channel: channel.parse().map_err(|_| "output <pair> system | <channel> <device>")? },
                    None => return Err("output <pair> system | <channel> <device>".into()),
                };
                self.model.outputs[pair] = target;
                self.changed();
                Ok(String::new())
            }
            "default" => {
                self.make_default = rest != "off";
                if let Some(sink) = &mut self.sink {
                    if self.make_default {
                        sink.make_default()?;
                    } else {
                        sink.restore_default();
                    }
                }
                self.save_settings();
                Ok(String::new())
            }
            "appearance" => {
                let mut words = rest.split_whitespace();
                match (words.next(), words.next()) {
                    (Some("glass"), _) => self.appearance.glass = true,
                    (Some("classic"), _) => self.appearance.glass = false,
                    (Some("transparent"), value) => self.appearance.transparent = value != Some("off"),
                    (Some("opacity"), Some(value)) => {
                        self.appearance.opacity = value.parse::<f32>().map_err(|_| "opacity 0.15 … 1")?.clamp(0.15, 1.0)
                    }
                    _ => return Err("appearance glass | classic | transparent on|off | opacity <0.15…1>".into()),
                }
                self.save_settings();
                Ok(String::new())
            }
            "list" => match rest {
                "scenes" => Ok(Folders::list(&self.folders.scenes, SCENE_EXTENSION).join("\n")),
                "chains" => Ok(Folders::chains(&self.folders.chains).join("\n")),
                "devices" => Ok(self.devices.iter().map(|d| format!("{} ({} ch)", d.name, d.ports.len())).collect::<Vec<_>>().join("\n")),
                "plugins" => {
                    let entries = self.browser_entries().to_vec();
                    json::to_string(&entries).map_err(|e| e.to_string())
                }
                "jsfx" => Ok(jsfx_files(&self.folders.jsfx).iter().map(|(name, path)| format!("{name}\t{path}")).collect::<Vec<_>>().join("\n")),
                "outputs" => Ok((0..self.model.pair_count())
                    .map(|p| {
                        let t = &self.model.outputs[p];
                        let target = if t.is_system() { format!("system output ({})", self.system_device) } else { t.device.clone() };
                        format!("{}\t{target} {}/{}", self.model.pair_label(p), t.channel + 1, t.channel + 2)
                    })
                    .collect::<Vec<_>>()
                    .join("\n")),
                _ => Err("list scenes | chains | devices | outputs | jsfx".into()),
            },
            "scene" => {
                let path = self.folders.scenes.join(format!("{rest}.{SCENE_EXTENSION}"));
                let notice = self.model.load_scene_file(&path).map_err(|e| format!("“{rest}” couldn't be loaded: {e}"))?;
                // its settings too: with them, a scene is the whole state
                if let Some(settings) = std::fs::read_to_string(&path)
                    .ok()
                    .and_then(|t| masterchain_core::scene::from_file_text(&t, &path).ok())
                    .and_then(|s| s.all_settings)
                {
                    self.apply_scene_settings(&settings);
                    self.save_settings();
                }
                self.message = notice.clone();
                self.loaded_chains.clear();
                self.changed();
                Ok(notice.unwrap_or_default())
            }
            "save-scene" => {
                if rest.is_empty() {
                    return Err("The scene needs a name.".into());
                }
                self.model.scene_name = rest.to_string();
                self.pull_plugin_values();
                self.pull_plugin_states();
                write_file(&self.folders.scenes.join(Scene::file_name(rest)), &self.full_scene())?;
                self.changed();
                Ok(String::new())
            }
            "chain" | "save-chain" => {
                let (pair, name) = rest.split_once(' ').ok_or("chain <output> <name>")?;
                let pair = self.pair(pair)?;
                let name = name.trim();
                if command == "save-chain" {
                    if name.is_empty() {
                        return Err("The chain needs a name.".into());
                    }
                    self.pull_plugin_values();
                    self.pull_plugin_states();
                    self.model.save_chain_file(pair, name, &self.folders.chains)?;
                    self.remember_chain(pair, name);
                    return Ok(String::new());
                }
                let path = Folders::chain_path(&self.folders.chains, name);
                let notice = self.model.load_chain_file(pair, &path).map_err(|e| format!("“{name}” couldn't be loaded: {e}"))?;
                self.message = notice.clone();
                self.changed();
                self.remember_chain(pair, name);
                Ok(notice.unwrap_or_default())
            }
            "delete-chain" => {
                let path = Folders::chain_path(&self.folders.chains, rest);
                std::fs::remove_file(&path).map_err(|e| format!("“{rest}” couldn't be deleted: {e}"))?;
                self.loaded_chains.retain(|_, (name, _)| name != rest);
                self.revision += 1;
                Ok(String::new())
            }
            "rename-chain" => {
                // Old and new name separated by a tab (names may contain spaces).
                let (old, new) = rest.split_once('\t').ok_or("rename-chain <old><TAB><new>")?;
                let new = new.trim();
                if new.is_empty() || new.contains('/') {
                    return Err("Choose another name.".into());
                }
                let from = Folders::chain_path(&self.folders.chains, old);
                let to = self.folders.chains.join(masterchain_core::reaper::chain_file_name(new));
                if to.exists() {
                    return Err(format!("There already is a chain “{new}”."));
                }
                let text = std::fs::read_to_string(&from).map_err(|e| format!("“{old}”: {e}"))?;
                let (mut chain, _) = masterchain_core::reaper::rfx_to_chain(&text, new);
                chain.name = new.to_string();
                std::fs::write(&to, masterchain_core::reaper::chain_to_rfx(&chain)).map_err(|e| e.to_string())?;
                let _ = std::fs::remove_file(&from);
                for (name, _) in self.loaded_chains.values_mut() {
                    if name == old {
                        *name = new.to_string();
                    }
                }
                self.revision += 1;
                Ok(String::new())
            }
            "bypass" => {
                let pair = self.pair(rest.split_whitespace().next().unwrap_or(""))?;
                let value = match rest.split_whitespace().nth(1) {
                    Some("on") => true,
                    Some("off") => false,
                    _ => !self.model.chain_bypassed[pair],
                };
                self.model.chain_bypassed[pair] = value;
                self.changed();
                Ok(String::new())
            }
            "add" => {
                let (target, what) = rest.split_once(' ').ok_or("add <output> eq | <JSFX name or path>")?;
                let what = what.trim();
                // A mix's chain ("mix:<ID>"): lent out as the chain after the pairs'.
                // A mix's or a source's chain, by its key ("mix:<ID>", "app:<ID>", "input:0", "others" …).
                let mut keys: Vec<String> = self
                    .model
                    .mixes
                    .iter()
                    .flat_map(|m| [m.chain_key(), m.post_chain_key()].into_iter().chain(m.sources.iter().map(|s| s.chain_key())))
                    .collect();
                keys.extend((0..self.model.pair_count()).map(|p| format!("post:{p}")));
                let mix = if self.pair(target).is_err() {
                    Some(keys.into_iter().find(|k| k.eq_ignore_ascii_case(target)).ok_or_else(|| format!("There is no output, mix or source “{target}”."))?)
                } else {
                    None
                };
                let pair = match &mix {
                    Some(key) => self.model.lend_mix_chain(key),
                    None => self.pair(target)?,
                };
                let added = self.add_effect(pair, what);
                if mix.is_some() {
                    self.model.return_mix_chain();
                }
                let id = added?.ok_or("The chain is full.")?;
                self.changed();
                match self.plugin_errors.get(&id).cloned() {
                    Some(error) => {
                        match &mix {
                            Some(key) => {
                                if let Some(chain) = self.model.mix_chains.get_mut(key) {
                                    chain.retain(|s| s.id != id);
                                }
                            }
                            None => {
                                let last = self.model.chains[pair].len() - 1;
                                self.model.remove_slot(pair, last);
                            }
                        }
                        self.changed();
                        Err(error)
                    }
                    None => Ok(String::new()),
                }
            }
            "mix" => {
                // mix add <name> | remove <n> | source <n> app <id> [<name>] | input <ch> | pair <first ch>
                // | volume <n> <dB> | mute <n> on|off | output <n> <output>…  (n from 1)
                use masterchain_core::mixer::{InputMix, MixSource, SourceKind};
                let words: Vec<&str> = rest.split_whitespace().collect();
                let usage = "mix add <name> | remove <n> | source <n> app <id> [<name>] | input <channel> | pair <first channel> | volume <n> <dB> | mute <n> on|off | output <n> <output>…";
                let index = |w: Option<&&str>, count: usize| w.and_then(|w| w.parse::<usize>().ok()).filter(|&n| n >= 1 && n <= count).map(|n| n - 1).ok_or("No such mix.");
                let count = self.model.mixes.len();
                match words.first().copied() {
                    Some("add") => {
                        if count >= 16 {
                            return Err("There are 16 mixes already.".into());
                        }
                        let name = if words.len() > 1 { words[1..].join(" ") } else { format!("Mix {}", count + 1) };
                        let mut mix = InputMix::new(&name);
                        mix.set_playing(0, true);
                        self.model.mixes.push(mix);
                    }
                    Some("remove") => {
                        let m = index(words.get(1), count)?;
                        let mix = self.model.mixes.remove(m);
                        self.model.mix_chains.remove(&mix.chain_key());
                    }
                    Some("source") => {
                        let m = index(words.get(1), count)?;
                        let number = |w: Option<&&str>| w.and_then(|w| w.parse::<i64>().ok()).filter(|&c| c >= 1).map(|c| c - 1).ok_or(usage);
                        let kind = match words.get(2).copied() {
                            Some("app") => {
                                let id = words.get(3).ok_or(usage)?.to_string();
                                let name = if words.len() > 4 { words[4..].join(" ") } else { id.clone() };
                                SourceKind::App { bundle_id: id, name }
                            }
                            Some("input") => SourceKind::Input { channel: number(words.get(3))? },
                            Some("pair") => SourceKind::InputPair { first_channel: number(words.get(3))? },
                            _ => return Err(usage.into()),
                        };
                        let mix = &mut self.model.mixes[m];
                        if mix.sources.len() >= 32 {
                            return Err("The mix has 32 sources already.".into());
                        }
                        if !mix.sources.iter().any(|s| s.kind.key() == kind.key()) {
                            mix.sources.push(MixSource::new(kind));
                        }
                    }
                    Some("volume") => {
                        let m = index(words.get(1), count)?;
                        let db: f64 = words.get(2).and_then(|w| w.parse().ok()).ok_or(usage)?;
                        self.model.mixes[m].volume_db = db.clamp(-60.0, 12.0);
                    }
                    Some("mute") => {
                        let m = index(words.get(1), count)?;
                        self.model.mixes[m].muted = words.get(2).is_none_or(|w| *w == "on");
                    }
                    Some("output") => {
                        let m = index(words.get(1), count)?;
                        let pairs = words[2..].iter().map(|w| self.pair(w).map(|p| p as i64)).collect::<Result<Vec<_>, _>>()?;
                        let mix = &mut self.model.mixes[m];
                        for pair in mix.output_pairs() {
                            mix.set_playing(pair, false);
                        }
                        for pair in pairs {
                            mix.set_playing(pair, true);
                        }
                    }
                    _ => return Err(usage.into()),
                }
                self.changed();
                Ok(String::new())
            }
            "remove" => {
                let (pair, n) = rest.split_once(' ').ok_or("remove <output> <n>")?;
                let pair = self.pair(pair)?;
                let index = n.trim().parse::<usize>().ok().filter(|&i| i >= 1 && i <= self.model.chains[pair].len()).ok_or("No such effect.")?;
                self.model.remove_slot(pair, index - 1);
                self.changed();
                Ok(String::new())
            }
            "clap-gui" => {
                // clap-gui <slot> open|close [<DISPLAY of the asking window>]
                let mut words = rest.split_whitespace();
                let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("clap-gui <slot> open|close")?;
                let action = words.next().unwrap_or("open");
                if let Some(display) = words.next() {
                    if std::env::var_os("DISPLAY").is_none() {
                        std::env::set_var("DISPLAY", display); // started without one (e.g. systemd)
                    }
                }
                if let Some(bridge) = self.bridges.get(&slot).cloned() {
                    let pair = self.model.chains.iter().position(|c| c.iter().any(|s| s.id == slot)).unwrap_or(0);
                    let title = format!("{} – {}", bridge.info.name, self.model.pair_label(pair));
                    bridge.request(&format!("clap-gui {action} {title}"))?;
                    self.revision += 1;
                    return Ok(String::new());
                }
                let (_, plugin) = self.clap.get(&slot).ok_or("No such CLAP effect.")?;
                if action == "close" {
                    plugin.close_gui();
                } else {
                    let pair = self.model.chains.iter().position(|c| c.iter().any(|s| s.id == slot)).unwrap_or(0);
                    plugin.open_gui(&format!("{} – {}", plugin.name, self.model.pair_label(pair)))?;
                }
                self.revision += 1;
                Ok(String::new())
            }
            "lv2-values" | "lv2-outputs" if self.bridges.contains_key(&rest.parse().unwrap_or_default()) => {
                self.bridges[&rest.parse::<Uuid>().unwrap_or_default()].request(command)
            }
            "lv2-values" => {
                // Control values (symbol=value) and output values (#port=value).
                let slot: Uuid = rest.parse().map_err(|_| "lv2-values <slot>")?;
                let plugin = &self.lv2.get(&slot).ok_or("No such LV2 effect.")?.1;
                let controls = plugin.values().into_iter().map(|(s, v)| format!("{s}={v}"));
                let outputs = plugin.output_values().into_iter().map(|(p, v)| format!("#{p}={v}"));
                Ok(controls.chain(outputs).collect::<Vec<_>>().join(" "))
            }
            "lv2-set" => {
                // From a plugin window: set directly (no new configuration, it comes often).
                let mut words = rest.split_whitespace();
                let slot: Uuid = words.next().and_then(|w| w.parse().ok()).ok_or("lv2-set <slot> <symbol> <value>")?;
                let symbol = words.next().ok_or("lv2-set <slot> <symbol> <value>")?;
                let value: f32 = words.next().and_then(|w| w.parse().ok()).ok_or("lv2-set <slot> <symbol> <value>")?;
                match self.bridges.get(&slot) {
                    Some(bridge) => {
                        bridge.request(&format!("lv2-set {symbol} {value}"))?;
                    }
                    None => self.lv2.get(&slot).ok_or("No such LV2 effect.")?.1.set(symbol, value),
                }
                for slot_ in self.model.chains.iter_mut().flatten().filter(|s| s.id == slot) {
                    if let EffectKind::Lv2 { controls, .. } = &mut slot_.kind {
                        controls.insert(symbol.to_string(), value);
                    }
                }
                self.revision += 1;
                self.save_due.get_or_insert_with(|| Instant::now() + AUTOSAVE);
                Ok(String::new())
            }
            "lv2-outputs" => {
                let slot: Uuid = rest.parse().map_err(|_| "lv2-outputs <slot>")?;
                let plugin = self.lv2.get(&slot).ok_or("No such LV2 effect.")?;
                Ok(plugin.1.output_values().iter().map(|(p, v)| format!("{p}={v}")).collect::<Vec<_>>().join(" "))
            }
            "separate" => {
                // separate <output> <n> on|off: the n-th effect in a process of its own.
                let mut words = rest.split_whitespace();
                let pair = self.pair(words.next().unwrap_or(""))?;
                let index = words.next().and_then(|n| n.parse::<usize>().ok()).filter(|&i| i >= 1 && i <= self.model.chains[pair].len()).ok_or("separate <output> <n> on|off")?;
                self.model.chains[pair][index - 1].separate_process = words.next() != Some("off");
                self.changed();
                Ok(String::new())
            }
            "restart" => {
                // An effect whose process crashed: a new one.
                let slot: Uuid = rest.parse().map_err(|_| "restart <slot>")?;
                self.bridges.remove(&slot);
                self.plugin_errors.remove(&slot);
                self.changed();
                Ok(String::new())
            }
            "check-pair" => self.pair(rest).map(|p| p.to_string()),
            _ => Err(format!("Unknown command “{command}”.")),
        }
    }
}
