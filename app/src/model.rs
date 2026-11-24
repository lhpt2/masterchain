//! The setup being edited: routing, aux outputs, volumes and effect chains, with scene and
//! chain files (the same formats as the macOS app).

use crate::engine::{Config, Effect, Plugins, Processor};
use masterchain_core::chain::ChainPreset;
use masterchain_core::effects::{EffectKind, EffectSlot, MAX_SLOTS_PER_PAIR};
use masterchain_core::eq::{db_to_gain, EqProcessor, EqProfile};
use masterchain_core::json;
use masterchain_core::routing::{self, ChannelSource, RoutingPreset};
use masterchain_core::scene::{OutputTarget, Scene};
use masterchain_core::volume::PairVolume;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use uuid::Uuid;

/// `folder`; a folder with an earlier name is renamed to it.
fn renamed(folder: PathBuf, former: &[PathBuf]) -> PathBuf {
    if !folder.exists() {
        if let Some(old) = former.iter().find(|f| f.is_dir()) {
            let _ = std::fs::rename(old, &folder);
        }
    }
    folder
}

pub struct Folders {
    pub scenes: PathBuf,
    pub chains: PathBuf,
    pub current: PathBuf,
    /// Where JSFX effects are looked for: our own folder, then REAPER's.
    pub jsfx: Vec<PathBuf>,
    /// Your JSFX and EQ presets (REAPER preset libraries, one per effect).
    pub presets: PathBuf,
}

impl Folders {
    pub fn new() -> Self {
        let data = dirs::data_dir().unwrap_or_else(|| PathBuf::from(".")).join("masterchain");
        let config = dirs::config_dir().unwrap_or_else(|| PathBuf::from(".")).join("masterchain");
        let reaper = dirs::config_dir().unwrap_or_else(|| PathBuf::from(".")).join("REAPER/Effects");
        Self {
            scenes: data.join("scenes"),
            chains: renamed(data.join("fx_chains"), &[data.join("fx chains")]),
            current: migrated(config.join("current.cson"), &config.join("current.mcscene")),
            jsfx: vec![data.join("jsfx"), reaper],
            presets: renamed(data.join("jsfx_presets"), &[data.join("jsfx presets")]),
        }
    }

    /// Names of the files with `extension` in `folder`, sorted.
    pub fn list(folder: &Path, extension: &str) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(folder)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let path = e.path();
                if path.extension()? != extension {
                    return None;
                }
                Some(path.file_stem()?.to_string_lossy().into_owned())
            })
            .collect();
        names.sort_by_key(|n| n.to_lowercase());
        names
    }
}

/// `path`, after converting the JSON file `old` (an earlier version's) to CSON there.
pub fn migrated(path: PathBuf, old: &Path) -> PathBuf {
    if !path.exists() {
        if let Some(text) = std::fs::read_to_string(old).ok().and_then(|t| json::convert_to_cson(&t).ok()) {
            if std::fs::write(&path, text).is_ok() {
                let _ = std::fs::remove_file(old);
            }
        }
    }
    path
}

/// Writes a configuration file: as CSON when new, otherwise into the existing file (keeping
/// its layout, comments and whatever this version doesn't know).
pub fn write_config<T: serde::Serialize>(path: &Path, value: &T) -> Result<(), String> {
    write_with(path, value, json::to_cson)
}

/// Writes `value` to `path`, into the existing file if there is one (keeping its comments and
/// whatever this version doesn't know).
pub fn write_file<T: serde::Serialize>(path: &Path, value: &T) -> Result<(), String> {
    write_with(path, value, json::to_string)
}

fn write_with<T: serde::Serialize>(path: &Path, value: &T, new: fn(&T) -> Result<String, json::Error>) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    let text = match std::fs::read_to_string(path) {
        Ok(original) => json::update(&original, value),
        Err(_) => new(value),
    }
    .map_err(|e| e.to_string())?;
    std::fs::write(path, text).map_err(|e| e.to_string())
}

/// The editable setup as daemon and windows exchange it (slot IDs kept, so the engine
/// continues its filters without clicks).
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub scene_name: String,
    /// Where each pair plays.
    pub outputs: Vec<OutputTarget>,
    pub routes: Vec<i64>,
    pub leaders: Vec<i64>,
    pub volumes: Vec<PairVolume>,
    pub chains: Vec<Vec<EffectSlot>>,
    pub chain_bypassed: Vec<bool>,
    pub profiles: Vec<EqProfile>,
}

/// Pair from a label ("3/4", "5") or a 1-based pair number.
pub fn parse_pair(text: &str, pair_count: usize, channels: usize) -> Option<usize> {
    let text = text.trim();
    (0..pair_count)
        .find(|&p| routing::pair_label(p, channels) == text)
        .or_else(|| text.parse::<usize>().ok().filter(|&n| n >= 1 && n <= pair_count).map(|n| n - 1))
}

pub struct Model {
    pub scene_name: String,
    /// Where each pair plays (pair 1/2: the system output, unless changed). The number of
    /// pairs is the number of outputs.
    pub outputs: Vec<OutputTarget>,
    /// Source per channel (two per pair).
    pub routes: Vec<ChannelSource>,
    /// Per pair: the pair it follows (aux output), if any.
    pub leaders: Vec<Option<usize>>,
    pub volumes: Vec<PairVolume>,
    pub chains: Vec<Vec<EffectSlot>>,
    pub chain_bypassed: Vec<bool>,
    pub profiles: HashMap<Uuid, EqProfile>,
    /// The rest of the last scene (macOS display settings, colors, …), written back as is.
    rest: Option<Scene>,
}

impl Model {
    /// A setup with one pair, playing to the system output.
    pub fn new() -> Self {
        let mut model = Self {
            scene_name: String::new(),
            outputs: vec![OutputTarget::system()],
            routes: RoutingPreset::StereoAllPairs.routes(2),
            leaders: Vec::new(),
            volumes: Vec::new(),
            chains: Vec::new(),
            chain_bypassed: Vec::new(),
            profiles: HashMap::new(),
            rest: None,
        };
        model.fit();
        model
    }

    pub fn channels(&self) -> usize {
        self.routes.len()
    }

    pub fn pair_count(&self) -> usize {
        routing::pair_count(self.channels())
    }

    pub fn pair_label(&self, pair: usize) -> String {
        routing::pair_label(pair, self.channels())
    }

    /// Makes everything per pair match the outputs (new pairs start routed L/R).
    pub fn fit(&mut self) {
        if self.outputs.is_empty() {
            self.outputs.push(OutputTarget::system());
        }
        let pairs = self.outputs.len();
        // New pairs play stereo: left, right.
        let old = self.routes.len();
        self.routes.truncate(2 * pairs);
        self.routes.extend((old..2 * pairs).map(|c| if c % 2 == 0 { ChannelSource::Left } else { ChannelSource::Right }));
        self.leaders.resize(pairs, None);
        self.volumes.resize(pairs, PairVolume::default());
        self.chains.resize(pairs, Vec::new());
        self.chain_bypassed.resize(pairs, false);
    }

    /// Adds a pair playing to `target`; its index.
    pub fn add_output(&mut self, target: OutputTarget) -> usize {
        self.outputs.push(target);
        self.fit();
        self.outputs.len() - 1
    }

    /// Sets all outputs at once: pairs beyond the new ones are removed (from the end), missing
    /// ones added; chains stay with their pair number.
    pub fn set_outputs(&mut self, targets: Vec<OutputTarget>) {
        let targets = if targets.is_empty() { vec![OutputTarget::system()] } else { targets };
        while self.outputs.len() > targets.len() {
            self.remove_output(self.outputs.len() - 1);
        }
        for (pair, target) in targets.into_iter().enumerate() {
            match self.outputs.get_mut(pair) {
                Some(current) => *current = target,
                None => {
                    self.add_output(target);
                }
            }
        }
    }

    /// Removes a pair (not the first) with its chain and settings.
    pub fn remove_output(&mut self, pair: usize) -> bool {
        if pair == 0 || pair >= self.outputs.len() {
            return false;
        }
        self.outputs.remove(pair);
        self.routes.drain(2 * pair..(2 * pair + 2).min(self.routes.len()));
        self.volumes.remove(pair);
        for slot in self.chains.remove(pair) {
            if let Some(id) = slot.eq_profile_id() {
                self.profiles.remove(&id);
            }
        }
        self.chain_bypassed.remove(pair);
        self.leaders.remove(pair);
        // Pairs that followed it play their own chain again; later ones move up.
        for leader in self.leaders.iter_mut() {
            *leader = match *leader {
                Some(l) if l == pair => None,
                Some(l) if l > pair => Some(l - 1),
                other => other,
            };
        }
        self.fit();
        true
    }

    pub fn leader(&self, pair: usize) -> Option<usize> {
        self.leaders.get(pair).copied().flatten().filter(|&l| l != pair && l < self.pair_count())
    }

    pub fn active_pairs(&self) -> Vec<usize> {
        let leaders: Vec<Option<usize>> = (0..self.pair_count()).map(|p| self.leader(p)).collect();
        routing::active_pairs(&self.routes, &leaders)
    }

    /// Makes `pair` an aux output of `leader` (or independent again). A pair that others follow
    /// can't follow itself.
    pub fn set_leader(&mut self, pair: usize, leader: Option<usize>) {
        if let Some(l) = leader {
            if l == pair || self.leader(l).is_some() {
                return;
            }
        }
        self.leaders[pair] = leader;
        if leader.is_some() {
            for p in 0..self.leaders.len() {
                if self.leaders[p] == Some(pair) {
                    self.leaders[p] = None;
                }
            }
        }
    }

    pub fn add_eq(&mut self, pair: usize) -> Option<Uuid> {
        if self.chains[pair].len() >= MAX_SLOTS_PER_PAIR {
            return None;
        }
        let id = Uuid::new_v4();
        self.profiles.insert(id, EqProfile::flat(id));
        self.chains[pair].push(EffectSlot::new_with_id(id, EffectKind::Eq { profile_id: id }));
        Some(id)
    }

    pub fn add_jsfx(&mut self, pair: usize, path: &str) -> Option<Uuid> {
        if self.chains[pair].len() >= MAX_SLOTS_PER_PAIR {
            return None;
        }
        let slot = EffectSlot::new(EffectKind::Jsfx { path: path.to_string(), sliders: Default::default() });
        let id = slot.id;
        self.chains[pair].push(slot);
        Some(id)
    }

    pub fn add_lv2(&mut self, pair: usize, uri: &str, name: &str) -> Option<Uuid> {
        if self.chains[pair].len() >= MAX_SLOTS_PER_PAIR {
            return None;
        }
        let slot = EffectSlot::new(EffectKind::Lv2 { uri: uri.to_string(), name: name.to_string(), controls: Default::default() });
        let id = slot.id;
        self.chains[pair].push(slot);
        Some(id)
    }

    pub fn add_clap(&mut self, pair: usize, id: &str, name: &str) -> Option<Uuid> {
        if self.chains[pair].len() >= MAX_SLOTS_PER_PAIR {
            return None;
        }
        let slot = EffectSlot::new(EffectKind::Clap { id: id.to_string(), name: name.to_string(), params: Default::default(), state: None });
        let slot_id = slot.id;
        self.chains[pair].push(slot);
        Some(slot_id)
    }

    pub fn remove_slot(&mut self, pair: usize, index: usize) {
        let slot = self.chains[pair].remove(index);
        if let Some(id) = slot.eq_profile_id() {
            self.profiles.remove(&id);
        }
    }

    /// What the audio thread runs for this setup.
    pub fn engine_config(&self, sample_rate: f64, plugins: &Plugins) -> Config {
        let pairs = self.pair_count();
        let source_pair = (0..pairs).map(|p| self.leader(p).unwrap_or(p)).collect();
        let gains = (0..pairs).map(|p| self.volumes[p].gain()).collect();
        let chains = (0..pairs)
            .map(|p| {
                if self.chain_bypassed[p] || self.leader(p).is_some() {
                    return Vec::new();
                }
                self.chains[p]
                    .iter()
                    .filter(|s| !s.bypassed)
                    .filter_map(|slot| {
                        let processor = match &slot.kind {
                            _ if slot.separate_process && plugins.bridged.contains_key(&slot.id) => Processor::Bridged(plugins.bridged[&slot.id].clone()),
                            EffectKind::Eq { profile_id } => Processor::Eq(Box::new(EqProcessor::new(self.profiles.get(profile_id)?, sample_rate))),
                            EffectKind::Jsfx { .. } => Processor::Jsfx(plugins.jsfx.get(&slot.id)?.clone()),
                            EffectKind::Lv2 { .. } => Processor::Lv2(plugins.lv2.get(&slot.id)?.clone()),
                            EffectKind::Clap { .. } => Processor::Clap(plugins.clap.get(&slot.id)?.clone()),
                            _ => return None, // not available on Linux (yet): passes audio through
                        };
                        Some(Effect {
                            id: slot.id,
                            processor,
                            input_gain: db_to_gain(slot.input_gain),
                            output_gain: db_to_gain(slot.output_gain),
                        })
                    })
                    .collect()
            })
            .collect();
        Config::new(self.routes.clone(), source_pair, gains, chains)
    }

    pub fn state(&self) -> State {
        State {
            scene_name: self.scene_name.clone(),
            outputs: self.outputs.clone(),
            routes: self.routes.iter().map(|r| r.raw() as i64).collect(),
            leaders: self.leaders.iter().map(|l| l.map_or(-1, |l| l as i64)).collect(),
            volumes: self.volumes.clone(),
            chains: self.chains.clone(),
            chain_bypassed: self.chain_bypassed.clone(),
            profiles: self.profiles.values().cloned().collect(),
        }
    }

    /// Takes over an edited setup.
    pub fn apply_state(&mut self, state: State) {
        self.scene_name = state.scene_name;
        self.outputs = state.outputs;
        self.routes = routing::decode_routes(Some(&state.routes), 2 * self.outputs.len().max(1));
        self.leaders = state.leaders.iter().map(|&l| usize::try_from(l).ok()).collect();
        self.volumes = state.volumes;
        self.chains = state.chains;
        self.chain_bypassed = state.chain_bypassed;
        self.profiles = state.profiles.into_iter().map(|p| (p.id, p)).collect();
        self.fit();
    }

    // --- Files ------------------------------------------------------------------------------

    pub fn scene(&self) -> Scene {
        let rest = self.rest.clone();
        let pairs = self.chains.len();
        Scene {
            version: 1,
            name: self.scene_name.clone(),
            // For the macOS app (which plays to one device): the device of the first pair that
            // has one named.
            device_name: self
                .outputs
                .iter()
                .find(|o| !o.is_system())
                .map(|o| o.device.clone())
                .or_else(|| rest.as_ref().map(|r| r.device_name.clone()))
                .unwrap_or_default(),
            routes: self.routes.iter().map(|r| r.raw() as i64).collect(),
            follows: (0..pairs).map(|p| self.leaders[p].map_or(-1, |l| l as i64)).collect(),
            volumes: self.volumes.clone(),
            chains: (0..pairs).map(|p| ChainPreset::capture(&self.pair_label(p), &self.chains[p], &self.profiles)).collect(),
            chain_bypassed: self.chain_bypassed.clone(),
            auto_gain: rest.as_ref().map(|r| r.auto_gain.clone()).unwrap_or_default(),
            color_coding: rest.as_ref().is_some_and(|r| r.color_coding),
            pair_colors: rest.as_ref().map(|r| r.pair_colors.clone()).unwrap_or_default(),
            racks: rest.as_ref().and_then(|r| r.racks.clone()),
            display: rest.as_ref().and_then(|r| r.display.clone()),
            capture: rest.as_ref().and_then(|r| r.capture.clone()),
            mixer: rest.and_then(|r| r.mixer),
            outputs: self.outputs.clone(),
        }
    }

    /// Takes over a scene. One without Linux outputs (from the Mac, or older): a pair per
    /// channel pair of its device – the first one plays to the system output.
    pub fn apply_scene(&mut self, scene: Scene) {
        self.scene_name = scene.name.clone();
        self.outputs = if scene.outputs.is_empty() {
            let pairs = routing::pair_count(scene.routes.len()).max(scene.chains.len()).max(1);
            // Without a device name: the further pairs on the system output's next channels.
            (0..pairs)
                .map(|p| OutputTarget { device: if p == 0 { String::new() } else { scene.device_name.clone() }, channel: 2 * p })
                .map(|t| if t.device.is_empty() && t.channel == 0 { OutputTarget::system() } else { t })
                .collect()
        } else {
            scene.outputs.clone()
        };
        let channels = 2 * self.outputs.len();
        self.routes = routing::decode_routes(Some(&scene.routes), channels);
        let pairs = self.outputs.len();
        self.leaders = (0..pairs).map(|p| scene.follows.get(p).and_then(|&l| usize::try_from(l).ok())).collect();
        self.volumes = scene.volumes.clone();
        self.profiles.clear();
        self.chains = scene
            .chains
            .iter()
            .map(|chain| {
                let (slots, profiles) = chain.instantiate();
                self.profiles.extend(profiles.into_iter().map(|p| (p.id, p)));
                slots
            })
            .collect();
        self.chain_bypassed = scene.chain_bypassed.clone();
        self.rest = Some(scene);
        self.chains.truncate(pairs);
        self.fit();
    }

    /// Replaces a pair's chain with a saved one.
    pub fn apply_chain(&mut self, pair: usize, chain: &ChainPreset) {
        for slot in std::mem::take(&mut self.chains[pair]) {
            if let Some(id) = slot.eq_profile_id() {
                self.profiles.remove(&id);
            }
        }
        let (slots, profiles) = chain.instantiate();
        self.profiles.extend(profiles.into_iter().map(|p| (p.id, p)));
        self.chains[pair] = slots;
    }

    pub fn load_scene_file(&mut self, path: &Path) -> Result<Option<String>, String> {
        let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
        let scene: Scene = json::from_str(&text).map_err(|e| e.to_string())?;
        self.apply_scene(scene);
        Ok(version_notice(Scene::skipped_in(&text)))
    }

    pub fn load_chain_file(&mut self, pair: usize, path: &Path) -> Result<Option<String>, String> {
        let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
        let chain: ChainPreset = json::from_str(&text).map_err(|e| e.to_string())?;
        self.apply_chain(pair, &chain);
        Ok(version_notice(ChainPreset::skipped_in(&text)))
    }

    pub fn save_chain_file(&self, pair: usize, name: &str, folder: &Path) -> Result<(), String> {
        let chain = ChainPreset::capture(name, &self.chains[pair], &self.profiles);
        write_file(&folder.join(ChainPreset::file_name(name)), &chain)
    }
}

/// The hint when a file holds effects this version can't load.
fn version_notice(skipped: usize) -> Option<String> {
    (skipped > 0).then(|| {
        format!("{skipped} effect(s) were left out: they come from a newer or bigger version of MasterChain.")
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scene_round_trip_and_aux_outputs() {
        let mut model = Model::new();
        model.add_output(OutputTarget { device: "Card".into(), channel: 2 });
        model.add_output(OutputTarget { device: "Card".into(), channel: 4 });
        let id = model.add_eq(0).unwrap();
        model.profiles.get_mut(&id).unwrap().gains[3] = 4.0;
        model.set_leader(2, Some(0));
        assert_eq!(model.leader(2), Some(0));
        model.set_leader(0, Some(1)); // 0 has a follower, but may follow: the follower is released
        assert_eq!(model.leader(2), None);
        model.set_leader(0, None);
        model.set_leader(2, Some(0));

        let text = json::to_string(&model.scene()).unwrap();
        let mut other = Model::new();
        other.apply_scene(json::from_str(&text).unwrap());
        assert_eq!(other.leader(2), Some(0));
        let new_id = other.chains[0][0].eq_profile_id().unwrap();
        assert_eq!(other.profiles[&new_id].gains[3], 4.0);

        let config = other.engine_config(48_000.0, &Plugins::default());
        assert_eq!(config.chains[0].len(), 1);
        assert!(config.chains[2].is_empty());
        assert_eq!(config.source_pair, vec![0, 1, 0]);
        assert_eq!(other.outputs[2], OutputTarget { device: "Card".into(), channel: 4 });

        // Removing a pair: what followed it plays its own chain, later pairs move up.
        other.set_leader(2, Some(1));
        assert!(other.remove_output(1));
        assert_eq!(other.outputs.len(), 2);
        assert_eq!(other.leader(1), None);
        assert!(!other.remove_output(0)); // the first stays
    }

    #[test]
    fn old_scenes_get_outputs() {
        let scene: Scene = json::from_str(r#"{"name":"Mac","deviceName":"Scarlett","routes":[1,2,1,2,3,3],"volumes":[],"chains":[]}"#).unwrap();
        let mut model = Model::new();
        model.apply_scene(scene);
        assert_eq!(model.outputs, vec![OutputTarget::system(), OutputTarget { device: "Scarlett".into(), channel: 2 }, OutputTarget { device: "Scarlett".into(), channel: 4 }]);
        assert_eq!(model.routes.len(), 6);
    }
}

#[cfg(test)]
mod config_file_tests {
    use super::*;

    #[test]
    fn config_files_become_cson_and_keep_their_layout() {
        let dir = std::env::temp_dir().join(format!("mc-config-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let old = dir.join("settings.json");
        std::fs::write(&old, "{\n  \"makeDefault\": true,\n  \"later\": [1, 2]\n}\n").unwrap();
        let path = migrated(dir.join("settings.cson"), &old);
        assert!(!old.exists());
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("makeDefault: true\n"), "{text}");
        assert!(text.contains("later"), "unknown keys kept: {text}");

        // A hand edit survives the next write.
        std::fs::write(&path, format!("# mine\n{text}")).unwrap();
        #[derive(serde::Serialize)]
        #[serde(rename_all = "camelCase")]
        struct S {
            make_default: bool,
        }
        write_config(&path, &S { make_default: false }).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("# mine\nmakeDefault: false\n"), "{text}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
