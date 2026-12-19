//! The setup being edited: routing, aux outputs, volumes and effect chains, with scene and
//! chain files (the same formats as the macOS app).

use crate::engine::{Config, Effect, MixConfig, Plugins, Processor};
use masterchain_core::chain::ChainPreset;
use masterchain_core::effects::{EffectKind, EffectSlot, MAX_SLOTS_PER_PAIR};
use masterchain_core::eq::{db_to_gain, EqProcessor, EqProfile};
use masterchain_core::json;
use masterchain_core::reaper;
use masterchain_core::routing::{self, ChannelSource, RoutingPreset};
use masterchain_core::scene::{OutputTarget, Scene};
use masterchain_core::mixer::InputMix;
use masterchain_core::volume::PairVolume;
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use uuid::Uuid;

pub struct Folders {
    pub scenes: PathBuf,
    pub chains: PathBuf,
    /// MasterChain's whole state – its settings and the current setup – in one file, a scene
    /// (as on the Mac): ~/.config/masterchain/settings.cson.
    pub settings: PathBuf,
    /// Where JSFX effects are looked for: our own folder, then REAPER's.
    pub jsfx: Vec<PathBuf>,
    /// Your JSFX and EQ presets: REAPER's preset files (`js-<plugin>.ini`), saved in REAPER's
    /// presets folder if REAPER is set up here, else in this one; both are read.
    pub presets: PathBuf,
    /// REAPER's presets folder (~/.config/REAPER/presets), if REAPER is set up.
    pub reaper_presets: Option<PathBuf>,
}

impl Folders {
    pub fn new() -> Self {
        let data = dirs::data_dir().unwrap_or_else(|| PathBuf::from(".")).join("masterchain");
        let config = dirs::config_dir().unwrap_or_else(|| PathBuf::from(".")).join("masterchain");
        let reaper = dirs::config_dir().unwrap_or_else(|| PathBuf::from(".")).join("REAPER");
        // Named as REAPER's folders.
        Self {
            scenes: data.join("scenes"),
            chains: data.join("FXChains"),
            settings: config.join("settings.cson"),
            jsfx: vec![data.join("jsfx"), reaper.join("Effects")],
            presets: data.join("presets"),
            reaper_presets: reaper.exists().then(|| reaper.join("presets")),
        }
    }

    /// Names of the files with `extension` in `folder`, sorted.
    /// The folder your presets are saved in, then the other one.
    pub fn preset_folders(&self) -> Vec<PathBuf> {
        match &self.reaper_presets {
            Some(reaper) => vec![reaper.clone(), self.presets.clone()],
            None => vec![self.presets.clone()],
        }
    }

    /// The saved chains (REAPER FX chains).
    pub fn chains(folder: &Path) -> Vec<String> {
        Self::list(folder, reaper::CHAIN_EXTENSION)
    }

    /// A saved chain's file.
    pub fn chain_path(folder: &Path, name: &str) -> PathBuf {
        folder.join(format!("{name}.{}", reaper::CHAIN_EXTENSION))
    }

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

/// Writes a file (the settings, a scene …) as CSON, as on the Mac: into the existing file
/// (keeping its comments, layout and whatever this version doesn't know), see `json::cson_file`.
pub fn write_file<T: serde::Serialize>(path: &Path, value: &T) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    let text = json::cson_file(std::fs::read_to_string(path).ok().as_deref(), value).map_err(|e| e.to_string())?;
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
    pub volumes: Vec<PairVolume>,
    pub chains: Vec<Vec<EffectSlot>>,
    pub chain_bypassed: Vec<bool>,
    pub profiles: Vec<EqProfile>,
    /// The input mixer: mixes of applications and inputs, and their chains by chain key.
    #[serde(default)]
    pub mixes: Vec<InputMix>,
    #[serde(default)]
    pub mix_chains: BTreeMap<String, Vec<EffectSlot>>,
    /// The mixes applications without a rule arrive in when they start playing.
    #[serde(default)]
    pub new_app_mixes: Vec<Uuid>,
    /// Input gain of mix sources (by chain key), in dB, before their chains.
    #[serde(default)]
    pub input_gains: BTreeMap<String, f64>,
    /// Mix sources (by chain key) with their polarity inverted.
    #[serde(default)]
    pub inverted: std::collections::BTreeSet<String>,
    /// Mute groups and fader links of mixes.
    #[serde(default)]
    pub groups: Vec<masterchain_core::mixer::MixerGroup>,
    /// Recall Safe: outputs ("out:<pair>") and mixes ("mix:<UUID>") loading a scene leaves as
    /// they are.
    #[serde(default)]
    pub recall_safe: std::collections::BTreeSet<String>,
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
    pub volumes: Vec<PairVolume>,
    pub chains: Vec<Vec<EffectSlot>>,
    pub chain_bypassed: Vec<bool>,
    pub profiles: HashMap<Uuid, EqProfile>,
    /// The input mixer (as the Mac's): mixes, and the chains of mixes by chain key.
    pub mixes: Vec<InputMix>,
    pub mix_chains: BTreeMap<String, Vec<EffectSlot>>,
    pub new_app_mixes: Vec<Uuid>,
    pub input_gains: BTreeMap<String, f64>,
    pub inverted: std::collections::BTreeSet<String>,
    pub groups: Vec<masterchain_core::mixer::MixerGroup>,
    pub recall_safe: std::collections::BTreeSet<String>,
    /// A mix's chain lent out as the chain after the pairs' (to edit it like a pair's): its key.
    pub lent: Option<String>,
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
            volumes: Vec::new(),
            chains: Vec::new(),
            chain_bypassed: Vec::new(),
            profiles: HashMap::new(),
            mixes: Vec::new(),
            mix_chains: BTreeMap::new(),
            new_app_mixes: Vec::new(),
            input_gains: BTreeMap::new(),
            inverted: Default::default(),
            groups: Vec::new(),
            recall_safe: Default::default(),
            lent: None,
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
        self.volumes.resize(pairs, PairVolume::default());
        self.chains.resize(pairs, Vec::new());
        self.chain_bypassed.resize(pairs, false);
        self.ensure_everything_else();
    }

    /// As on the Mac: there is always a mix (the first one plays on all outputs), and
    /// "Everything else" plays in one at least.
    pub fn ensure_everything_else(&mut self) {
        use masterchain_core::mixer::{MixSource, SourceKind};
        if self.lent.is_some() {
            return;
        }
        if self.mixes.is_empty() {
            let mut mix = InputMix::new("");
            for pair in 0..self.outputs.len() as i64 {
                mix.set_playing(pair, true);
            }
            self.mixes.push(mix);
        }
        if !self.mixes.iter().any(|m| m.sources.iter().any(|s| matches!(s.kind, SourceKind::Others {}))) {
            self.mixes[0].sources.insert(0, MixSource::new(SourceKind::Others {}));
        }
        let pairs = self.outputs.len() as i64;
        for mix in &mut self.mixes {
            for list in &mut mix.outputs {
                list.retain(|&c| c / 2 < pairs);
            }
        }
    }

    /// The mixes new applications arrive in: the chosen ones still there, else the first mix.
    pub fn new_app_mix_ids(&self) -> Vec<Uuid> {
        let valid: Vec<Uuid> = self.mixes.iter().map(|m| m.id).filter(|id| self.new_app_mixes.contains(id)).collect();
        if valid.is_empty() { self.mixes.first().map(|m| vec![m.id]).unwrap_or_default() } else { valid }
    }

    /// The mixes "Everything else" plays in.
    pub fn everything_else_mixes(&self) -> Vec<Uuid> {
        use masterchain_core::mixer::SourceKind;
        self.mixes.iter().filter(|m| m.sources.iter().any(|s| matches!(s.kind, SourceKind::Others {}))).map(|m| m.id).collect()
    }

    /// A mix's name: its own, or "Mix n" by its place.
    pub fn mix_name(&self, index: usize) -> String {
        match self.mixes.get(index).map(|m| m.name.trim()) {
            Some(name) if !name.is_empty() => name.to_string(),
            _ => format!("Mix {}", index + 1),
        }
    }

    /// A source's input gain (linear; negative: polarity inverted).
    pub fn source_input_gain(&self, key: &str) -> f32 {
        let db = self.input_gains.get(key).copied().unwrap_or(0.0);
        let gain = 10f64.powf(db / 20.0) as f32;
        if self.inverted.contains(key) { -gain } else { gain }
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
        self.fit();
        true
    }

    pub fn active_pairs(&self) -> Vec<usize> {
        routing::active_pairs(&self.routes)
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

    /// The effects of a chain as the engine runs them (bypassed and unavailable ones left out).
    fn engine_effects(&self, slots: &[EffectSlot], sample_rate: f64, plugins: &Plugins) -> Vec<Effect> {
        slots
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
                    wet: slot.wet.unwrap_or(1.0) as f32,
                })
            })
            .collect()
    }

    /// Each mix's lanes in the engine: its own index first, then the rest after all mixes'
    /// first ones (as many as there are places).
    pub fn lanes(&self) -> Vec<Vec<usize>> {
        let mut next = self.mixes.len();
        self.mixes
            .iter()
            .enumerate()
            .map(|(m, mix)| {
                let mut list = vec![m];
                for _ in 1..mix.lanes().max(1) {
                    if next < masterchain_engine::MAX_MIXES {
                        list.push(next);
                        next += 1;
                    }
                }
                list
            })
            .collect()
    }

    /// The applications the mixes take, in the engine's order (its application index).
    pub fn captured_apps(&self) -> Vec<String> {
        masterchain_core::mixer::captured_apps(&self.mixes)
    }

    /// Per captured application: the channels its sink and inputs have (2 … 16; as many as
    /// its sources have, or were chosen).
    pub fn app_channels(&self) -> Vec<usize> {
        use masterchain_core::mixer::SourceKind;
        self.captured_apps()
            .iter()
            .map(|app| {
                self.mixes
                    .iter()
                    .flat_map(|m| &m.sources)
                    .filter(|s| matches!(&s.kind, SourceKind::App { bundle_id, .. } if bundle_id == app))
                    .map(|s| s.chosen_channels.unwrap_or(s.channels))
                    .max()
                    .unwrap_or(2)
                    .clamp(2, 16)
            })
            .collect()
    }

    /// The input channels the mixes take (the highest one + 1).
    pub fn device_inputs(&self) -> usize {
        use masterchain_core::mixer::SourceKind;
        self.mixes
            .iter()
            .flat_map(|m| &m.sources)
            .map(|s| match s.kind {
                SourceKind::Input { channel } => channel as usize + 1,
                SourceKind::InputPair { first_channel } => first_channel as usize + 2,
                _ => 0,
            })
            .max()
            .unwrap_or(0)
    }

    /// What the audio thread runs for this setup.
    pub fn engine_config(&self, sample_rate: f64, plugins: &Plugins) -> Config {
        use masterchain_core::mixer::{balance_gains, engine_sources, SourceKind};
        use masterchain_engine as shared;
        let pairs = self.pair_count();
        let gains = (0..pairs).map(|p| self.volumes[p].gain()).collect();
        let mut chains: Vec<Vec<Effect>> = (0..pairs)
            .map(|p| if self.chain_bypassed[p] { Vec::new() } else { self.engine_effects(&self.chains[p], sample_rate, plugins) })
            .collect();
        // The mixer: its sources, each mix's settings, the mixes' chains.
        let sources = engine_sources(&self.mixes);
        let apps = self.captured_apps();
        let inputs: Vec<shared::MixInput> = sources
            .iter()
            .map(|s| match (&s.kind, s.channel) {
                (SourceKind::App { bundle_id, .. }, channel) => apps.iter().position(|a| a == bundle_id).map_or(shared::MixInput::None, |app| match channel {
                    // A strip: one channel of it.
                    Some(channel) => shared::MixInput::AppChannel { app, channel },
                    None => shared::MixInput::App { app, channel: 0 },
                }),
                (SourceKind::Input { channel }, _) => shared::MixInput::Device(*channel as usize),
                (SourceKind::InputPair { first_channel }, Some(strip)) => shared::MixInput::Device(*first_channel as usize + strip),
                (SourceKind::InputPair { first_channel }, None) => shared::MixInput::DevicePair(*first_channel as usize),
                (SourceKind::Others {}, _) => shared::MixInput::Main,
                (SourceKind::Device { .. }, _) => shared::MixInput::None,
            })
            .collect();
        let index = |key: &str| sources.iter().position(|e| e.chain_key == key);
        let lanes = self.lanes();
        let lane_count = lanes.iter().flatten().max().map_or(0, |l| l + 1);
        let solo_among = self.mixes.iter().any(|m| m.solo);
        let mut mixes: Vec<MixConfig> = (0..lane_count).map(|_| MixConfig::default()).collect();
        for (m, mix) in self.mixes.iter().enumerate() {
            let grouped;
            let mix = if masterchain_core::mixer::group_mutes(&self.groups, mix.id) {
                grouped = InputMix { muted: true, ..mix.clone() };
                &grouped
            } else {
                mix
            };
            let per_channel = mix.chains_per_channel;
            let solo_in_mix = mix.has_soloed_source();
            let channels = mix.channels();
            let (left, right) = (InputMix::place(0, per_channel), InputMix::place(1, per_channel));
            let mut entries: Vec<Vec<shared::MixSource>> = vec![Vec::new(); lanes[m].len()];
            // A source onto the first two channels, as it is (L, R gains).
            let stereo = |entries: &mut Vec<Vec<shared::MixSource>>, source: usize, l: f32, r: f32| {
                if left.0 == right.0 {
                    entries[left.0].push(shared::MixSource { source, gain_left: l, gain_right: r });
                } else {
                    entries[left.0].push(shared::MixSource { source, gain_left: l, gain_right: 0.0 });
                    entries[right.0].push(shared::MixSource { source, gain_left: 0.0, gain_right: r });
                }
            };
            for source in &mix.sources {
                let (gl, gr) = source.channel_gains_soloed(solo_in_mix);
                let strips = source.strips();
                if strips > 1 && mix.stereo {
                    // Into a stereo mix: its channels mixed down (or only the first two).
                    for strip in 0..if source.first_two_only { 2 } else { strips } {
                        let Some(k) = index(&source.strip_key(strip)) else { continue };
                        let share = if source.first_two_only { if strip == 0 { (1.0, 0.0) } else { (0.0, 1.0) } } else { masterchain_core::mixer::MixSource::downmix_gains(strip, strips) };
                        if share.0 > 0.0 || share.1 > 0.0 {
                            let g = source.strip_gain(strip);
                            stereo(&mut entries, k, share.0 * gl * g, share.1 * gr * g);
                        }
                    }
                } else if strips > 1 {
                    let level = gl.max(gr);
                    for strip in 0..strips {
                        let Some(k) = index(&source.strip_key(strip)) else { continue };
                        let level = level * source.strip_gain(strip);
                        let (lane, side) = InputMix::place(source.strip_target(strip).min(channels - 1), per_channel);
                        entries[lane].push(shared::MixSource { source: k, gain_left: if side == 0 { level } else { 0.0 }, gain_right: if side == 1 { level } else { 0.0 } });
                    }
                } else if let Some(k) = index(&source.chain_key()) {
                    stereo(&mut entries, k, gl, gr);
                }
            }
            // Its outputs and the mixes it plays into, per lane and side.
            let mut outputs = vec![[0u128; 2]; lanes[m].len()];
            let mut into = outputs.clone();
            for channel in 0..channels {
                let (lane, side) = InputMix::place(channel, per_channel);
                outputs[lane][side] |= mix.output_mask(channel);
            }
            for target in &mix.into_mixes {
                let Some(t) = self.mixes.iter().position(|x| x.id == *target) else { continue };
                let other = &self.mixes[t];
                for from in 0..channels {
                    for to in mix.targets(from, *target, other.channels()) {
                        let (lane, side) = InputMix::place(from, per_channel);
                        let (goal, goal_side) = InputMix::place(to, other.chains_per_channel);
                        if let Some(&engine_mix) = lanes[t].get(goal) {
                            into[lane][side] |= 1u128 << (2 * engine_mix + goal_side);
                        }
                    }
                }
            }
            let balance = balance_gains(mix.pan);
            for (lane, &engine_mix) in lanes[m].iter().enumerate() {
                mixes[engine_mix] = MixConfig {
                    gain: mix.gain_soloed(solo_among),
                    outputs: outputs[lane],
                    sources: std::mem::take(&mut entries[lane]),
                    // The balance on the first two channels' sides.
                    balance: (if lane == left.0 { balance.0 } else { 1.0 }, if lane == right.0 { balance.1 } else { 1.0 }),
                    into: into[lane],
                };
            }
        }
        for (index, mix) in self.mixes.iter().enumerate() {
            let slots = self.mix_chains.get(&mix.chain_key()).map(Vec::as_slice).unwrap_or(&[]);
            for (lane, &engine_mix) in lanes[index].iter().enumerate() {
                // Its other lanes: the chain's EQs too (a plugin instance runs on the first only).
                let effects: Vec<Effect> = self.engine_effects(slots, sample_rate, plugins).into_iter().filter(|e| lane == 0 || matches!(e.processor, Processor::Eq(_))).collect();
                if effects.is_empty() {
                    continue;
                }
                let at = shared::MIX_CHAIN_BASE + engine_mix;
                while chains.len() <= at {
                    chains.push(Vec::new());
                }
                chains[at] = effects;
            }
        }
        // The post-fader chains: of the mixes (after their volume), of the outputs (on what goes out).
        let post: Vec<(usize, String)> = self
            .mixes
            .iter()
            .enumerate()
            .map(|(m, mix)| (shared::MIX_POST_CHAIN_BASE + m, mix.post_chain_key()))
            .chain((0..pairs.min(shared::MAX_PAIRS)).map(|p| (shared::POST_CHAIN_BASE + p, format!("post:{p}"))))
            .collect();
        for (at, key) in post {
            let slots = self.mix_chains.get(&key).map(Vec::as_slice).unwrap_or(&[]);
            let effects = self.engine_effects(slots, sample_rate, plugins);
            if effects.is_empty() {
                continue;
            }
            while chains.len() <= at {
                chains.push(Vec::new());
            }
            chains[at] = effects;
        }
        // The sources' chains (each runs once, before the mixes).
        for (k, source) in sources.iter().enumerate() {
            let slots = self.mix_chains.get(&source.chain_key).map(Vec::as_slice).unwrap_or(&[]);
            let effects = self.engine_effects(slots, sample_rate, plugins);
            if effects.is_empty() {
                continue;
            }
            let at = shared::SOURCE_CHAIN_BASE + k;
            while chains.len() <= at {
                chains.push(Vec::new());
            }
            chains[at] = effects;
        }
        let source_gains = sources.iter().map(|s| self.source_input_gain(&s.chain_key)).collect();
        let mut config = Config::new(self.routes.clone(), gains, chains);
        config.source_gains = source_gains;
        config.sources = inputs;
        // A mix after the ones playing into it (each with all its lanes).
        config.mix_order = masterchain_core::mixer::nesting_order(&self.mixes).into_iter().filter_map(|i| lanes.get(i)).flatten().map(|&l| l as u8).collect();
        config.mixes = mixes;
        config
    }

    /// Lends a mix's chain (by key) out as the chain after the pairs'; its index.
    pub fn lend_mix_chain(&mut self, key: &str) -> usize {
        self.return_mix_chain();
        let chain = self.mix_chains.remove(key).unwrap_or_default();
        self.chains.push(chain);
        self.chain_bypassed.push(false);
        self.lent = Some(key.to_string());
        self.chains.len() - 1
    }

    /// Puts a lent mix chain back.
    pub fn return_mix_chain(&mut self) {
        if let Some(key) = self.lent.take() {
            let chain = self.chains.pop().unwrap_or_default();
            self.chain_bypassed.pop();
            if !chain.is_empty() {
                self.mix_chains.insert(key, chain);
            }
        }
    }

    pub fn state(&self) -> State {
        if self.lent.is_some() {
            let mut model = self.clone_for_state();
            model.return_mix_chain();
            return model.state();
        }
        State {
            scene_name: self.scene_name.clone(),
            outputs: self.outputs.clone(),
            routes: self.routes.iter().map(|r| r.raw() as i64).collect(),
            volumes: self.volumes.clone(),
            chains: self.chains.clone(),
            chain_bypassed: self.chain_bypassed.clone(),
            profiles: self.profiles.values().cloned().collect(),
            mixes: self.mixes.clone(),
            mix_chains: self.mix_chains.clone(),
            new_app_mixes: self.new_app_mixes.clone(),
            input_gains: self.input_gains.clone(),
            inverted: self.inverted.clone(),
            groups: self.groups.clone(),
            recall_safe: self.recall_safe.clone(),
        }
    }

    fn clone_for_state(&self) -> Model {
        Model {
            scene_name: self.scene_name.clone(),
            outputs: self.outputs.clone(),
            routes: self.routes.clone(),
            volumes: self.volumes.clone(),
            chains: self.chains.clone(),
            chain_bypassed: self.chain_bypassed.clone(),
            profiles: self.profiles.clone(),
            mixes: self.mixes.clone(),
            mix_chains: self.mix_chains.clone(),
            new_app_mixes: self.new_app_mixes.clone(),
            input_gains: self.input_gains.clone(),
            inverted: self.inverted.clone(),
            groups: self.groups.clone(),
            recall_safe: self.recall_safe.clone(),
            lent: self.lent.clone(),
            rest: None,
        }
    }

    /// Takes over an edited setup.
    pub fn apply_state(&mut self, state: State) {
        self.lent = None;
        self.scene_name = state.scene_name;
        self.outputs = state.outputs;
        self.routes = routing::decode_routes(Some(&state.routes), 2 * self.outputs.len().max(1));
        self.volumes = state.volumes;
        self.chains = state.chains;
        self.chain_bypassed = state.chain_bypassed;
        self.profiles = state.profiles.into_iter().map(|p| (p.id, p)).collect();
        self.mixes = masterchain_core::mixer::limited(state.mixes);
        self.mix_chains = state.mix_chains;
        self.new_app_mixes = state.new_app_mixes;
        self.input_gains = state.input_gains;
        self.inverted = state.inverted;
        self.groups = state.groups;
        self.recall_safe = state.recall_safe;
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
            volumes: self.volumes.clone(),
            chains: (0..pairs).map(|p| ChainPreset::capture(&self.pair_label(p), &self.chains[p], &self.profiles)).collect(),
            chain_bypassed: self.chain_bypassed.clone(),
            auto_gain: rest.as_ref().map(|r| r.auto_gain.clone()).unwrap_or_default(),
            color_coding: rest.as_ref().is_some_and(|r| r.color_coding),
            pair_colors: rest.as_ref().map(|r| r.pair_colors.clone()).unwrap_or_default(),
            racks: rest.as_ref().and_then(|r| r.racks.clone()),
            display: rest.as_ref().and_then(|r| r.display.clone()),
            capture: rest.as_ref().and_then(|r| r.capture.clone()),
            settings: rest.as_ref().and_then(|r| r.settings.clone()),
            settings_only: rest.as_ref().and_then(|r| r.settings_only.clone()),
            parts: rest.as_ref().and_then(|r| r.parts.clone()),
            overview: rest.as_ref().and_then(|r| r.overview.clone()),
            channel_names: rest.as_ref().and_then(|r| r.channel_names.clone()),
            state: rest.as_ref().and_then(|r| r.state.clone()),
            launch: rest.as_ref().and_then(|r| r.launch.clone()),
            all_settings: rest.as_ref().and_then(|r| r.all_settings.clone()),
            mixer: Some(self.mixer_opaque(rest.as_ref().and_then(|r| r.mixer.clone()))),
            outputs: self.outputs.clone(),
        }
    }

    /// The mixer for a REAPER export: mixes, their chains and input gains.
    pub fn reaper_mixer(&self) -> reaper::Mixer {
        let chains = self
            .mix_chains
            .iter()
            .filter(|(_, slots)| !slots.is_empty())
            .map(|(key, slots)| reaper::SourceChain { key: key.clone(), chain: ChainPreset::capture(key, slots, &self.profiles), bypassed: false, auto_gain: false })
            .collect();
        let mut mixes = self.mixes.clone();
        for (i, mix) in mixes.iter_mut().enumerate() {
            mix.name = self.mix_name(i);
        }
        reaper::Mixer { mixes, chains, input_gains: self.input_gains.clone() }
    }

    /// Adds the mixes of a REAPER import beside the ones there are (with their chains and gains).
    /// How many mixes came in.
    pub fn import_reaper(&mut self, mixer: reaper::Mixer) -> usize {
        let room = masterchain_core::mixer::MAX_MIXES.saturating_sub(self.mixes.len());
        let added: Vec<InputMix> = mixer.mixes.into_iter().take(room).collect();
        let count = added.len();
        for chain in mixer.chains {
            let wanted = added.iter().any(|m| chain.key.eq_ignore_ascii_case(&m.chain_key()) || chain.key.eq_ignore_ascii_case(&m.post_chain_key()))
                || !chain.key.starts_with("mix");
            if wanted {
                let (slots, profiles) = chain.chain.instantiate();
                self.profiles.extend(profiles.into_iter().map(|p| (p.id, p)));
                self.mix_chains.insert(chain.key, slots);
            }
        }
        self.input_gains.extend(mixer.input_gains);
        self.mixes.extend(added);
        self.fit();
        count
    }

    /// The mixer as a scene keeps it (the Mac's format): mixes and chains replaced, what else the
    /// Mac keeps there left as it was.
    fn mixer_opaque(&self, kept: Option<json::Opaque>) -> json::Opaque {
        let chains: Vec<reaper::SourceChain> = self
            .mix_chains
            .iter()
            .filter(|(_, slots)| !slots.is_empty())
            .map(|(key, slots)| reaper::SourceChain { key: key.clone(), chain: ChainPreset::capture(key, slots, &self.profiles), bypassed: false, auto_gain: false })
            .collect();
        #[derive(serde::Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Ours<'a> {
            mixes: &'a [InputMix],
            chains: Vec<reaper::SourceChain>,
            input_gains: &'a BTreeMap<String, f64>,
            #[serde(rename = "newAppMixIDs")]
            new_app_mix_ids: &'a [Uuid],
        }
        let ours = Ours { mixes: &self.mixes, chains, input_gains: &self.input_gains, new_app_mix_ids: &self.new_app_mixes };
        let mine = json::from_str::<json::Opaque>(&json::to_string(&ours).unwrap_or_default()).unwrap_or_default();
        match (kept, mine) {
            (Some(json::Opaque::Object(mut theirs)), json::Opaque::Object(mine)) => {
                for (key, value) in mine {
                    match theirs.iter_mut().find(|(k, _)| *k == key) {
                        Some(entry) => entry.1 = value,
                        None => theirs.push((key, value)),
                    }
                }
                json::Opaque::Object(theirs)
            }
            (_, mine) => mine,
        }
    }

    /// Takes over a scene. One without outputs (from the Mac without its outputs part): a pair per
    /// channel pair of its device – the first one plays to the system output.
    pub fn apply_scene(&mut self, scene: Scene) {
        let before = (!self.recall_safe.is_empty()).then(|| self.clone_for_state());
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
        self.mixes.clear();
        self.mix_chains.clear();
        if let Some(mixer) = scene.mixer.as_ref().and_then(|m| m.decode::<reaper::Mixer>().ok()) {
            self.mixes = masterchain_core::mixer::limited(mixer.mixes);
            self.input_gains = mixer.input_gains;
            #[derive(serde::Deserialize, Default)]
            #[serde(rename_all = "camelCase", default)]
            struct Extra {
                #[serde(rename = "newAppMixIDs")]
                new_app_mix_ids: Vec<Uuid>,
            }
            if let Some(extra) = scene.mixer.as_ref().and_then(|m| m.decode::<Extra>().ok()) {
                self.new_app_mixes = extra.new_app_mix_ids;
            }
            for chain in mixer.chains {
                let (slots, profiles) = chain.chain.instantiate();
                self.profiles.extend(profiles.into_iter().map(|p| (p.id, p)));
                self.mix_chains.insert(chain.key, slots);
            }
        }
        self.rest = Some(scene);
        self.chains.truncate(self.outputs.len());
        if let Some(before) = before {
            self.keep_recall_safe(before);
        }
        self.fit();
    }

    pub fn recall_safe_key(pair: Option<usize>, mix: Option<Uuid>) -> String {
        match (pair, mix) {
            (Some(p), _) => format!("out:{p}"),
            (_, Some(id)) => format!("mix:{}", id.as_hyphenated().to_string().to_uppercase()),
            _ => String::new(),
        }
    }

    /// After a scene: the Recall Safe outputs (routing, volume, chain) and mixes (sources,
    /// levels, routing, chains, input gains) as they were.
    fn keep_recall_safe(&mut self, before: Model) {
        let keep_profiles = |slots: &[EffectSlot], profiles: &mut HashMap<Uuid, EqProfile>| {
            for id in slots.iter().filter_map(|s| s.eq_profile_id()) {
                if let Some(profile) = before.profiles.get(&id) {
                    profiles.insert(id, profile.clone());
                }
            }
        };
        for pair in 0..before.chains.len().min(self.chains.len()) {
            if !self.recall_safe.contains(&Self::recall_safe_key(Some(pair), None)) {
                continue;
            }
            for c in [2 * pair, 2 * pair + 1] {
                if c < self.routes.len() && c < before.routes.len() {
                    self.routes[c] = before.routes[c];
                }
            }
            if let Some(volume) = before.volumes.get(pair) {
                if pair < self.volumes.len() {
                    self.volumes[pair] = volume.clone();
                }
            }
            self.chains[pair] = before.chains[pair].clone();
            keep_profiles(&before.chains[pair], &mut self.profiles);
            if let (Some(on), true) = (before.chain_bypassed.get(pair), pair < self.chain_bypassed.len()) {
                self.chain_bypassed[pair] = *on;
            }
        }
        for mix in before.mixes.iter().filter(|m| self.recall_safe.contains(&Self::recall_safe_key(None, Some(m.id)))) {
            let keys: Vec<String> = [mix.chain_key(), mix.post_chain_key()].into_iter().chain(mix.sources.iter().map(|s| s.chain_key())).collect();
            for key in keys {
                match before.mix_chains.get(&key) {
                    Some(slots) => {
                        keep_profiles(slots, &mut self.profiles);
                        self.mix_chains.insert(key.clone(), slots.clone());
                    }
                    None => {
                        self.mix_chains.remove(&key);
                    }
                }
                match before.input_gains.get(&key) {
                    Some(db) => self.input_gains.insert(key, *db),
                    None => self.input_gains.remove(&key),
                };
            }
            match self.mixes.iter_mut().find(|m| m.id == mix.id) {
                Some(there) => *there = mix.clone(),
                None => self.mixes.push(mix.clone()),
            }
        }
        self.mixes = masterchain_core::mixer::limited(std::mem::take(&mut self.mixes));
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
        let scene = masterchain_core::scene::from_file_text(&text, path).map_err(|e| e.to_string())?;
        self.apply_scene(scene);
        Ok(version_notice(Scene::skipped_in(&text)))
    }

    /// Loads a chain file (a REAPER FX chain).
    pub fn load_chain_file(&mut self, pair: usize, path: &Path) -> Result<Option<String>, String> {
        let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
        let name = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
        let (chain, skipped) = reaper::rfx_to_chain(&text, &name);
        self.apply_chain(pair, &chain);
        Ok(version_notice(skipped))
    }

    /// Saves a pair's chain as a REAPER FX chain (all of it, in the one file REAPER reads).
    pub fn save_chain_file(&self, pair: usize, name: &str, folder: &Path) -> Result<(), String> {
        let chain = ChainPreset::capture(name, &self.chains[pair], &self.profiles);
        std::fs::create_dir_all(folder).map_err(|e| e.to_string())?;
        std::fs::write(folder.join(reaper::chain_file_name(name)), reaper::chain_to_rfx(&chain)).map_err(|e| e.to_string())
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
    fn scene_round_trip() {
        let mut model = Model::new();
        model.add_output(OutputTarget { device: "Card".into(), channel: 2 });
        model.add_output(OutputTarget { device: "Card".into(), channel: 4 });
        let id = model.add_eq(0).unwrap();
        model.profiles.get_mut(&id).unwrap().gains[3] = 4.0;

        let text = json::to_string(&model.scene()).unwrap();
        let mut other = Model::new();
        other.apply_scene(json::from_str(&text).unwrap());
        let new_id = other.chains[0][0].eq_profile_id().unwrap();
        assert_eq!(other.profiles[&new_id].gains[3], 4.0);

        let config = other.engine_config(48_000.0, &Plugins::default());
        assert_eq!(config.chains[0].len(), 1);
        assert!(config.chains[2].is_empty());
        assert_eq!(other.outputs[2], OutputTarget { device: "Card".into(), channel: 4 });

        // Removing a pair: later pairs move up.
        assert!(other.remove_output(1));
        assert_eq!(other.outputs.len(), 2);
        assert!(!other.remove_output(0)); // the first stays
    }

    #[test]
    fn scenes_without_outputs_get_them() {
        let scene: Scene = json::from_str(r#"{"name":"Mac","deviceName":"Scarlett","routes":[1,2,1,2,3,3],"volumes":[],"chains":[]}"#).unwrap();
        let mut model = Model::new();
        model.apply_scene(scene);
        assert_eq!(model.outputs, vec![OutputTarget::system(), OutputTarget { device: "Scarlett".into(), channel: 2 }, OutputTarget { device: "Scarlett".into(), channel: 4 }]);
        assert_eq!(model.routes.len(), 6);
    }

    #[test]
    fn recall_safe_survives_a_scene() {
        let mut model = Model::new();
        model.mixes.push(InputMix::new("Safe"));
        model.mixes.push(InputMix::new("Other"));
        let scene = model.scene();
        let (safe, other) = (model.mixes[0].id, model.mixes[1].id);
        model.mixes[0].volume_db = -10.0;
        model.mixes[1].volume_db = -10.0;
        model.add_eq(0).unwrap();
        model.recall_safe.insert(Model::recall_safe_key(None, Some(safe)));
        model.recall_safe.insert(Model::recall_safe_key(Some(0), None));
        model.apply_scene(scene);
        let volume = |id: Uuid, m: &Model| m.mixes.iter().find(|x| x.id == id).unwrap().volume_db;
        assert_eq!(volume(safe, &model), -10.0);
        assert_eq!(volume(other, &model), 0.0);
        assert_eq!(model.chains[0].len(), 1);
        assert!(model.profiles.contains_key(&model.chains[0][0].eq_profile_id().unwrap()));
    }
}

#[cfg(test)]
mod file_tests {
    //! Chains and scenes through real files, as the service saves and loads them.
    use super::*;

    fn folder(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("mc-files-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn model_with_effects() -> (Model, Uuid) {
        let mut model = Model::new();
        let eq = model.add_eq(0).unwrap();
        let profile = model.profiles.get_mut(&eq).unwrap();
        profile.gains = [6.0, 4.0, 2.0, 0.0, 0.0, -1.0, -2.0, 0.0, 1.0, 3.0].to_vec();
        profile.preamp = -4.5;
        let jsfx = model.add_jsfx(0, "/fx/loser/3BandEQ").unwrap();
        let slot = model.chains[0].iter_mut().find(|s| s.id == jsfx).unwrap();
        slot.bypassed = true;
        slot.wet = Some(0.4);
        slot.input_gain = -2.0;
        if let EffectKind::Jsfx { sliders, .. } = &mut slot.kind {
            sliders.insert(0, -12.0);
            sliders.insert(2, 4.5);
        }
        (model, eq)
    }

    fn check_effects(model: &Model, pair: usize) {
        let slots = &model.chains[pair];
        assert_eq!(slots.len(), 2);
        let profile = &model.profiles[&slots[0].eq_profile_id().expect("an EQ first")];
        assert_eq!(profile.gains[0], 6.0);
        assert_eq!(profile.gains[9], 3.0);
        assert_eq!(profile.preamp, -4.5);
        match &slots[1].kind {
            EffectKind::Jsfx { path, sliders } => {
                assert_eq!(path, "/fx/loser/3BandEQ");
                assert_eq!(sliders[&0], -12.0);
                assert_eq!(sliders[&2], 4.5);
            }
            other => panic!("not JSFX: {other:?}"),
        }
        assert!(slots[1].bypassed);
        assert_eq!(slots[1].wet, Some(0.4));
        assert_eq!(slots[1].input_gain, -2.0);
    }

    #[test]
    fn chain_through_a_file() {
        let dir = folder("chain");
        let (model, eq) = model_with_effects();
        model.save_chain_file(0, "Vocal / Live", &dir).unwrap();
        let path = dir.join("Vocal - Live.RfxChain");
        assert!(path.exists());
        assert!(std::fs::read_to_string(&path).unwrap().contains("BYPASS"));

        let mut other = Model::new();
        other.add_output(OutputTarget::default());
        assert_eq!(other.load_chain_file(1, &path).unwrap(), None);
        check_effects(&other, 1);
        // Its own EQ settings: a copy, not the saved model's.
        assert_ne!(other.chains[1][0].eq_profile_id(), Some(eq));

        // Saved again over the file: the same chain comes back.
        other.save_chain_file(1, "Vocal / Live", &dir).unwrap();
        let mut third = Model::new();
        third.load_chain_file(0, &path).unwrap();
        check_effects(&third, 0);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn scene_through_a_file() {
        let dir = folder("scene");
        let (mut model, _) = model_with_effects();
        model.add_output(OutputTarget { device: "Card".into(), channel: 2 });
        model.scene_name = "Live: Stage".into();
        model.volumes[1].muted = true;
        model.chain_bypassed[1] = true;
        let path = dir.join(Scene::file_name(&model.scene_name));
        write_file(&path, &model.scene()).unwrap();
        assert_eq!(path.file_name().unwrap(), "Live- Stage.mcscene");

        let mut other = Model::new();
        assert_eq!(other.load_scene_file(&path).unwrap(), None);
        assert_eq!(other.scene_name, "Live: Stage");
        check_effects(&other, 0);
        assert_eq!(other.outputs, model.outputs);
        assert_eq!(other.routes, model.routes);
        assert!(other.volumes[1].muted);
        assert_eq!(other.chain_bypassed, model.chain_bypassed);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn mac_parts_survive_a_linux_save() {
        // A scene from the Mac: its mixer, windows and display are kept when Linux saves it.
        let dir = folder("mac");
        let path = dir.join("Mac.mcscene");
        let mac = r#"{"name":"Mac","deviceName":"Scarlett","routes":[1,2],"volumes":[{"level":1,"muted":false}],"chains":[{"name":"x","slots":[]}],
            "mixer":{"mixes":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"Music","sources":[]}],"chains":[],"inputGains":{"app:x":-3}},
            "display":{"glassWindows":true},"parts":["outputs","mixer"],"channelNames":{"Scarlett":{"out1":"Monitor L"}}}"#;
        std::fs::write(&path, mac).unwrap();
        let mut model = Model::new();
        model.load_scene_file(&path).unwrap();
        write_file(&path, &model.scene()).unwrap();
        let written = std::fs::read_to_string(&path).unwrap();
        for kept in ["mixer:", "Music", "inputGains", "glassWindows", "parts:", "Monitor L"] {
            assert!(written.contains(kept), "{kept} lost:\n{written}");
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn broken_or_missing_files_fail() {
        let dir = folder("broken");
        let mut model = Model::new();
        assert!(model.load_scene_file(&dir.join("none.mcscene")).is_err());
        assert!(model.load_chain_file(0, &dir.join("none.RfxChain")).is_err());
        assert!(model.chains[0].is_empty());
        // Effects of a kind this version doesn't run (a VST from REAPER): left out, and said so.
        let reaper = dir.join("reaper.RfxChain");
        std::fs::write(&reaper, "BYPASS 0 0 0\n<VST \"VST: ReaComp (Cockos)\" reacomp.dll 0 \"\" 1<00> \"\"\n  AAAA\n>\n").unwrap();
        assert!(model.load_chain_file(0, &reaper).unwrap().is_some());
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod config_file_tests {
    use super::*;

    #[test]
    fn config_files_keep_their_layout() {
        let dir = std::env::temp_dir().join(format!("mc-config-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("settings.cson");
        // A hand edit survives the next write.
        std::fs::write(&path, "# mine\nmakeDefault: true\n").unwrap();
        #[derive(serde::Serialize)]
        #[serde(rename_all = "camelCase")]
        struct S {
            make_default: bool,
        }
        write_file(&path, &S { make_default: false }).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("# mine\nmakeDefault: false\n"), "{text}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
