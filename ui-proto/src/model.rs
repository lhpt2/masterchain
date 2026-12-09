//! A simulated MasterChain: the state the interface shows and the actions it calls
//! (docs/ui-spec/state-and-actions.md), without any audio. Meters move by themselves.

use std::collections::BTreeMap;

pub type Id = u64;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, PartialOrd, Ord)]
pub enum ChainKey {
    Pair(usize),
    Mix(Id),
    Source(Id),
    /// After an output pair's volume (its post-fader chain).
    PairPost(usize),
    /// After a mix's fader.
    MixPost(Id),
}

#[derive(Clone, PartialEq, Debug)]
pub enum SourceKind {
    App { name: String },
    Input(usize),
    InputPair(usize),
    Device { name: String },
    EverythingElse,
}

impl SourceKind {
    pub fn is_stereo(&self) -> bool {
        !matches!(self, SourceKind::Input(_))
    }
}

#[derive(Clone, Debug)]
pub struct Source {
    pub id: Id,
    pub kind: SourceKind,
    pub gain_db: f32,
    pub pan: f32,
    pub muted: bool,
    pub solo: bool,
    pub linked: bool,
}

#[derive(Clone, Debug)]
pub struct Mix {
    pub id: Id,
    pub name: String,
    pub sources: Vec<Source>,
    pub volume_db: f32,
    pub pan: f32,
    pub muted: bool,
    pub solo: bool,
    /// Per output pair its routing bits (see `ROUTE_*`); a pair not in here: off.
    pub routes: BTreeMap<usize, u8>,
    pub color: Option<egui_color::Rgb>,
}

pub const LL: u8 = 1;
pub const LR: u8 = 2;
pub const RL: u8 = 4;
pub const RR: u8 = 8;
pub const STRAIGHT: u8 = LL | RR;
pub const SWAPPED: u8 = LR | RL;

#[derive(Clone, Debug)]
pub struct Pair {
    pub name: Option<String>,
    pub level: f32,
    pub muted: bool,
    pub mono: bool,
    pub follows_keys: bool,
    pub safety_muted: bool,
    pub color: Option<egui_color::Rgb>,
    /// Brickwall limiter ceiling in dBFS (None: off).
    pub limit_db: Option<f32>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum EffectKind {
    Eq { gains: [f32; 10], qs: [f32; 10], preamp: f32 },
    Jsfx { name: String, author: String, path: String, sliders: Vec<(String, f32, f32, f32)>, graphics: bool },
    AudioUnit { name: String, maker: String, params: Vec<(String, f32)> },
}

#[derive(Clone, Debug)]
pub struct Slot {
    pub id: Id,
    pub kind: EffectKind,
    pub bypassed: bool,
    pub input_db: f32,
    pub output_db: f32,
    pub wet: f32,
    pub latency_ms: f32,
    pub shows_view: bool,
}

impl Slot {
    pub fn name(&self) -> String {
        match &self.kind {
            EffectKind::Eq { .. } => "10-band EQ".into(),
            EffectKind::Jsfx { name, .. } => name.clone(),
            EffectKind::AudioUnit { name, .. } => name.clone(),
        }
    }
    pub fn has_interface(&self) -> bool {
        match &self.kind {
            EffectKind::Eq { .. } => true,
            EffectKind::Jsfx { graphics, .. } => *graphics,
            EffectKind::AudioUnit { .. } => true,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Rule {
    pub app: String,
    pub enabled: bool,
    /// None: leave out of MasterChain.
    pub into: Option<Id>,
    pub chain: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum MenuEffects {
    Compact,
    List,
    Single,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum DetailMode {
    Interface,
    Controls,
    Both,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum MixerTab {
    Mixer,
    Matrix,
    Effects,
    Graph,
    Rules,
}

/// Colors as plain bytes (no egui type in the model).
pub mod egui_color {
    pub type Rgb = [u8; 3];
}

pub struct Model {
    next_id: Id,
    pub running: bool,
    pub starting_until: Option<f64>,
    pub error: Option<String>,
    pub interfaces: Vec<String>,
    pub channels: usize,
    pub input_names: Vec<String>,
    pub pairs: Vec<Pair>,
    pub mixes: Vec<Mix>,
    pub new_app_mixes: Vec<Id>,
    pub docked_mix: Option<Id>,
    pub chains: BTreeMap<ChainKey, Vec<Slot>>,
    pub chain_bypassed: BTreeMap<ChainKey, bool>,
    pub auto_gain: BTreeMap<ChainKey, bool>,
    pub source_input_gain: BTreeMap<Id, f32>,
    pub inverted: Vec<Id>,
    pub running_apps: Vec<String>,
    pub devices: Vec<String>,
    pub capture: String,
    pub rules: Vec<Rule>,
    pub scenes: Vec<String>,
    pub current_scene: Option<String>,
    pub saved_chains: Vec<String>,
    // settings and view
    pub menu_effects: MenuEffects,
    pub show_all_outputs: bool,
    pub unlinked: bool,
    pub color_by_pair: bool,
    pub distinct_colors: bool,
    pub glass: bool,
    pub reduce_graphics: bool,
    pub minimal_titles: bool,
    pub volume_keys: bool,
    pub launch_at_login: bool,
    pub show_gain_staging: bool,
    pub detail_mode: DetailMode,
    pub controls_collapsed: bool,
    pub mixer_shows_outputs: bool,
    pub mixer_shows_loudness: bool,
    pub fader_share: f32,
    /// Mixes folded in the mixer: only their own strip.
    pub collapsed: std::collections::BTreeSet<Id>,
    /// Recall Safe: outputs ("pair-N") and mixes ("mix-ID") a scene leaves as they are.
    pub recall_safe: std::collections::BTreeSet<String>,
    /// Applications in a mix that play nothing are shown.
    pub shows_idle_sources: bool,
    /// Scene crossfade in seconds (0: off).
    pub scene_crossfade: f32,
    /// Mute groups and fader links: name and the mixes in it.
    pub mute_groups: Vec<(String, Vec<Id>)>,
    pub fader_links: Vec<(String, Vec<Id>)>,
    /// Nested mixes: a mix plays into these mixes (after its fader, before their chains).
    pub mix_into: BTreeMap<Id, Vec<Id>>,
    /// Defaults (Rules/Defaults): saved chains new mixes and outputs get, and a new output's limiter.
    pub default_mix_chain: Option<String>,
    pub default_output_chain: Option<String>,
    pub default_output_post_chain: Option<String>,
    pub default_output_limit: Option<f32>,
    /// Delay compensation: per interface, aligned or not, and its extra delay in ms.
    pub delays: Vec<(bool, f32)>,
    /// Combined interfaces: what is added when an interface is added (0 nothing, 1 outputs, 2 inputs, 3 both).
    pub then_add: u8,
    pub own_output_volume: bool,
    pub silence_while_starting: bool,
    pub limit_after_post: bool,
    /// MIDI learn: control → what it moves.
    pub midi_learned: Vec<(String, String)>,
    pub midi_learning: Option<String>,
    /// The menu's effects: a view per output (else the common one), and which chains (0 pre, 1 post, 2 both).
    pub menu_view_per_pair: BTreeMap<usize, MenuEffects>,
    pub menu_chains: u8,
    /// Undo as a history: each step with its name and the setup after it; `history_pos` is the
    /// step shown (undo goes back, redo forward, a click in the list jumps).
    pub history: Vec<(String, Snapshot)>,
    pub history_pos: usize,
    /// A/B per effect: the other setting (A or B) and whether B is shown.
    pub ab: BTreeMap<Id, (Slot, bool)>,
    pub safety_mute: bool,
    pub safety_limit_db: f32,
    pub realtime: bool,
    pub buffer: u32,
    pub sample_rate: u32,
    // live
    pub clips: Vec<String>,
    pub peak_hold: BTreeMap<String, (f32, f64)>,
}

fn slot(id: Id, kind: EffectKind) -> Slot {
    Slot { id, kind, bypassed: false, input_db: 0.0, output_db: 0.0, wet: 1.0, latency_ms: 0.0, shows_view: true }
}

/// What undo keeps: the setup (not the plugins' own states, not the windows).
#[derive(Clone, Debug)]
pub struct Snapshot {
    pub mixes: Vec<Mix>,
    pub pairs: Vec<Pair>,
    pub chains: BTreeMap<ChainKey, Vec<Slot>>,
    pub chain_bypassed: BTreeMap<ChainKey, bool>,
}

impl Snapshot {
    fn same(&self, other: &Snapshot) -> bool {
        format!("{self:?}") == format!("{other:?}")
    }
}

impl Model {
    pub fn snapshot(&self) -> Snapshot {
        Snapshot { mixes: self.mixes.clone(), pairs: self.pairs.clone(), chains: self.chains.clone(), chain_bypassed: self.chain_bypassed.clone() }
    }
    fn restore(&mut self, s: &Snapshot) {
        self.mixes = s.mixes.clone();
        self.pairs = s.pairs.clone();
        self.chains = s.chains.clone();
        self.chain_bypassed = s.chain_bypassed.clone();
    }
    /// After an edit (nothing held any more): a step in the history when the setup changed,
    /// named after what changed. Steps after the one shown go.
    pub fn record_if_changed(&mut self) {
        let now = self.snapshot();
        if self.history.is_empty() {
            self.history.push(("Start".into(), now));
            self.history_pos = 0;
            return;
        }
        let before = &self.history[self.history_pos].1;
        if before.same(&now) {
            return;
        }
        let name = if format!("{:?}", before.chains) != format!("{:?}", now.chains) || format!("{:?}", before.chain_bypassed) != format!("{:?}", now.chain_bypassed) {
            "Effects"
        } else if before.mixes.len() != now.mixes.len() {
            if now.mixes.len() > before.mixes.len() { "New mix" } else { "Delete mix" }
        } else if format!("{:?}", before.mixes) != format!("{:?}", now.mixes) {
            "Mixer"
        } else {
            "Outputs"
        };
        self.history.truncate(self.history_pos + 1);
        self.history.push((name.into(), now));
        if self.history.len() > 100 {
            self.history.remove(0);
        }
        self.history_pos = self.history.len() - 1;
    }
    pub fn jump_to(&mut self, step: usize) {
        if let Some((_, s)) = self.history.get(step).cloned() {
            self.restore(&s);
            self.history_pos = step;
        }
    }
    pub fn undo(&mut self) {
        if self.history_pos > 0 { self.jump_to(self.history_pos - 1); }
    }
    pub fn redo(&mut self) {
        if self.history_pos + 1 < self.history.len() { self.jump_to(self.history_pos + 1); }
    }
    /// A/B: switches the effect to its other setting (the first time B is a copy of A).
    pub fn toggle_ab(&mut self, key: ChainKey, id: Id) {
        let Some(current) = self.slot_mut(key, id).map(|s| s.clone()) else { return };
        let (other, b_shown) = self.ab.remove(&id).unwrap_or((current.clone(), false));
        if let Some(slot) = self.slot_mut(key, id) {
            // only the settings switch: the slot stays where and as it is (bypass, gain staging)
            let (bypassed, input, output) = (slot.bypassed, slot.input_db, slot.output_db);
            *slot = other;
            slot.bypassed = bypassed;
            slot.input_db = input;
            slot.output_db = output;
        }
        self.ab.insert(id, (current, !b_shown));
    }

    pub fn demo() -> Self {
        let mut m = Model {
            next_id: 100,
            running: false,
            starting_until: None,
            error: None,
            interfaces: vec!["Scarlett 4i4 USB".into()],
            channels: 8,
            input_names: vec!["Mic".into(), "Instrument".into(), "Line 3".into(), "Line 4".into()],
            pairs: (0..4)
                .map(|p| Pair { name: (p == 1).then(|| "Monitor L/R".to_string()), level: 0.8, muted: false, mono: false, follows_keys: p == 0, safety_muted: false, color: None, limit_db: None })
                .collect(),
            mixes: Vec::new(),
            new_app_mixes: Vec::new(),
            docked_mix: None,
            chains: BTreeMap::new(),
            chain_bypassed: BTreeMap::new(),
            auto_gain: BTreeMap::new(),
            source_input_gain: BTreeMap::new(),
            inverted: Vec::new(),
            running_apps: vec!["Music".into(), "Firefox".into(), "Zoom".into(), "Logic Pro".into()],
            devices: vec!["Scarlett 4i4 USB".into(), "BlackHole 2ch".into(), "MacBook Pro Speakers".into()],
            capture: "System output".into(),
            rules: vec![Rule { app: "Zoom".into(), enabled: true, into: None, chain: None }],
            scenes: vec!["Live".into(), "Studio".into(), "Podcast (settings only)".into()],
            current_scene: Some("Live".into()),
            saved_chains: vec!["Vocal".into(), "Master warm".into(), "Podcast voice".into()],
            menu_effects: MenuEffects::List,
            show_all_outputs: false,
            unlinked: false,
            color_by_pair: true,
            distinct_colors: true,
            glass: false,
            reduce_graphics: false,
            minimal_titles: false,
            volume_keys: true,
            launch_at_login: true,
            show_gain_staging: false,
            detail_mode: DetailMode::Interface,
            controls_collapsed: false,
            mixer_shows_outputs: true,
            mixer_shows_loudness: true,
            collapsed: Default::default(),
            recall_safe: Default::default(),
            shows_idle_sources: true,
            scene_crossfade: 0.0,
            mute_groups: Vec::new(),
            fader_links: Vec::new(),
            mix_into: BTreeMap::new(),
            default_mix_chain: None,
            default_output_chain: None,
            default_output_post_chain: None,
            default_output_limit: None,
            delays: vec![(true, 0.0); 4],
            then_add: 0,
            own_output_volume: true,
            silence_while_starting: true,
            limit_after_post: false,
            midi_learned: vec![("CC 7 ch 1".into(), "Mix 1 – volume".into())],
            midi_learning: None,
            menu_view_per_pair: BTreeMap::new(),
            menu_chains: 0,
            history: Vec::new(),
            history_pos: 0,
            ab: BTreeMap::new(),
            fader_share: 0.6,
            safety_mute: true,
            safety_limit_db: 6.0,
            realtime: false,
            buffer: 256,
            sample_rate: 48_000,
            clips: Vec::new(),
            peak_hold: BTreeMap::new(),
        };
        let music = m.id();
        let recording = m.id();
        let (s1, s2, s3, s4, s5) = (m.id(), m.id(), m.id(), m.id(), m.id());
        m.mixes.push(Mix {
            id: music,
            name: "Music".into(),
            sources: vec![
                Source { id: s1, kind: SourceKind::EverythingElse, gain_db: 0.0, pan: 0.0, muted: false, solo: false, linked: false },
                Source { id: s2, kind: SourceKind::App { name: "Music".into() }, gain_db: -3.0, pan: 0.0, muted: false, solo: false, linked: false },
                Source { id: s3, kind: SourceKind::App { name: "Firefox".into() }, gain_db: -6.0, pan: 0.0, muted: false, solo: false, linked: false },
            ],
            volume_db: 0.0,
            pan: 0.0,
            muted: false,
            solo: false,
            routes: [(0, STRAIGHT), (1, STRAIGHT)].into_iter().collect(),
            color: Some([120, 200, 90]),
        });
        m.mixes.push(Mix {
            id: recording,
            name: "Recording".into(),
            sources: vec![
                Source { id: s4, kind: SourceKind::Input(0), gain_db: 0.0, pan: 0.0, muted: false, solo: false, linked: false },
                Source { id: s5, kind: SourceKind::Input(1), gain_db: -2.0, pan: 0.2, muted: false, solo: false, linked: false },
            ],
            volume_db: -1.5,
            pan: 0.0,
            muted: false,
            solo: false,
            routes: [(0, STRAIGHT), (1, STRAIGHT)].into_iter().collect(),
            color: Some([190, 100, 220]),
        });
        m.new_app_mixes = vec![music];
        m.docked_mix = Some(music);
        let eq = EffectKind::Eq { gains: [2.0, 1.5, 0.5, 0.0, -1.0, -0.5, 0.0, 1.0, 2.0, 3.0], qs: [1.41; 10], preamp: -2.0 };
        let (a, b, c, d, e) = (m.id(), m.id(), m.id(), m.id(), m.id());
        m.chains.insert(ChainKey::Pair(0), vec![
            slot(a, eq.clone()),
            Slot { latency_ms: 2.0, ..slot(b, EffectKind::Jsfx { name: "ReEQ – Parametric Graphic Equalizer".into(), author: "Geraint Luff".into(), path: "~/Library/Application Support/REAPER/Effects/Geraint/ReEQ.jsfx".into(),
                sliders: vec![("Output (dB)".into(), 0.0, -24.0, 24.0), ("Spectrum".into(), 1.0, 0.0, 1.0)], graphics: true }) },
        ]);
        m.chains.insert(ChainKey::Source(s4), vec![
            slot(c, EffectKind::AudioUnit { name: "BritChannel".into(), maker: "Softube".into(), params: vec![("Gain".into(), 0.4), ("HF".into(), 0.6), ("LF".into(), 0.5), ("Output".into(), 0.7)] }),
            slot(d, EffectKind::Jsfx { name: "Lexikan 2 (Tukan)".into(), author: "Tukan Studios".into(), path: "~/Effects/Tukan/Lexikan2.jsfx".into(),
                sliders: vec![("Size".into(), 0.6, 0.0, 1.0), ("Decay".into(), 2.4, 0.1, 10.0), ("Mix".into(), 30.0, 0.0, 100.0)], graphics: true }),
        ]);
        m.chains.insert(ChainKey::Mix(recording), vec![slot(e, EffectKind::Jsfx { name: "Loudness Meter".into(), author: "Geraint Luff".into(), path: "~/Effects/Geraint/Loudness.jsfx".into(), sliders: vec![], graphics: true })]);
        m.source_input_gain.insert(s4, 5.1);
        m
    }

    pub fn id(&mut self) -> Id {
        self.next_id += 1;
        self.next_id
    }

    // ---- labels -------------------------------------------------------------------------

    pub fn pair_count(&self) -> usize {
        self.channels.div_ceil(2)
    }
    pub fn pair_label(&self, pair: usize) -> String {
        let first = pair * 2 + 1;
        if first < self.channels { format!("{}/{}", first, first + 1) } else { format!("{first}") }
    }
    pub fn pair_title(&self, pair: usize) -> String {
        self.pairs.get(pair).and_then(|p| p.name.clone()).unwrap_or_else(|| format!("Outputs {}", self.pair_label(pair)))
    }
    pub fn mix_name(&self, id: Id) -> String {
        let index = self.mixes.iter().position(|m| m.id == id).unwrap_or(0);
        let name = self.mixes.get(index).map(|m| m.name.trim().to_string()).unwrap_or_default();
        if name.is_empty() { format!("Mix {}", index + 1) } else { name }
    }
    pub fn source_name(&self, kind: &SourceKind) -> String {
        let input = |c: usize| self.input_names.get(c).map(|n| format!("Input {}: {n}", c + 1)).unwrap_or(format!("Input {}", c + 1));
        match kind {
            SourceKind::App { name } => name.clone(),
            SourceKind::Input(c) => input(*c),
            SourceKind::InputPair(c) => format!("{} + {}", input(*c), input(c + 1)),
            SourceKind::Device { name } => name.clone(),
            SourceKind::EverythingElse => "Everything else".into(),
        }
    }
    pub fn chain_title(&self, key: ChainKey) -> String {
        match key {
            ChainKey::Pair(p) => self.pair_title(p),
            ChainKey::Mix(id) => self.mix_name(id),
            ChainKey::Source(id) => self.source(id).map(|s| self.source_name(&s.kind)).unwrap_or_default(),
            ChainKey::PairPost(p) => format!("{} (post-fader)", self.pair_title(p)),
            ChainKey::MixPost(id) => format!("{} (post-fader)", self.mix_name(id)),
        }
    }
    pub fn source(&self, id: Id) -> Option<&Source> {
        self.mixes.iter().flat_map(|m| &m.sources).find(|s| s.id == id)
    }
    /// The chain a source runs through: shared by the same source in every mix (by kind).
    pub fn source_chain(&self, id: Id) -> ChainKey {
        let kind = self.source(id).map(|s| s.kind.clone());
        let first = self.mixes.iter().flat_map(|m| &m.sources).find(|s| Some(&s.kind) == kind.as_ref()).map(|s| s.id).unwrap_or(id);
        ChainKey::Source(first)
    }
    pub fn chain(&self, key: ChainKey) -> &[Slot] {
        self.chains.get(&key).map(Vec::as_slice).unwrap_or(&[])
    }
    pub fn latency(&self, key: ChainKey) -> f32 {
        self.chain(key).iter().filter(|s| !s.bypassed).map(|s| s.latency_ms).sum()
    }
    pub fn plays_everything_else(&self, mix: Id) -> bool {
        self.mixes.iter().find(|m| m.id == mix).is_some_and(|m| m.sources.iter().any(|s| s.kind == SourceKind::EverythingElse))
    }
    pub fn everything_else_mixes(&self) -> usize {
        self.mixes.iter().filter(|m| self.plays_everything_else(m.id)).count()
    }
    pub fn mixes_on_pair(&self, pair: usize) -> Vec<Id> {
        self.mixes.iter().filter(|m| m.routes.contains_key(&pair)).map(|m| m.id).collect()
    }
    pub fn mix_color(&self, id: Id) -> Option<egui_color::Rgb> {
        self.mixes.iter().find(|m| m.id == id).and_then(|m| m.color)
    }
    pub fn pair_color(&self, pair: usize) -> Option<egui_color::Rgb> {
        const PALETTE: [[u8; 3]; 4] = [[230, 150, 60], [100, 200, 230], [230, 220, 90], [100, 100, 230]];
        self.pairs.get(pair).and_then(|p| p.color).or(Some(PALETTE[pair % 4]))
    }

    // ---- actions ------------------------------------------------------------------------

    pub fn start(&mut self, now: f64) {
        self.starting_until = Some(now + 1.0);
    }
    pub fn stop(&mut self) {
        self.running = false;
        self.starting_until = None;
    }
    pub fn tick(&mut self, now: f64) {
        if let Some(until) = self.starting_until {
            if now >= until {
                self.running = true;
                self.starting_until = None;
            }
        }
    }
    pub fn add_mix(&mut self) {
        if self.mixes.len() < 16 {
            let id = self.id();
            self.mixes.push(Mix { id, name: String::new(), sources: vec![], volume_db: 0.0, pan: 0.0, muted: false, solo: false, routes: BTreeMap::new(), color: None });
        }
    }
    /// Whether `from` plays (directly or through others) into `to`.
    pub fn plays_into(&self, from: Id, to: Id) -> bool {
        let mut todo = vec![from];
        let mut seen = Vec::new();
        while let Some(m) = todo.pop() {
            if m == to { return true; }
            if seen.contains(&m) { continue; }
            seen.push(m);
            todo.extend(self.mix_into.get(&m).cloned().unwrap_or_default());
        }
        false
    }
    pub fn remove_mix(&mut self, id: Id) {
        if self.mixes.len() > 1 {
            self.mixes.retain(|m| m.id != id);
            self.new_app_mixes.retain(|m| *m != id);
            if self.new_app_mixes.is_empty() {
                self.new_app_mixes.push(self.mixes[0].id);
            }
            if self.everything_else_mixes() == 0 {
                let first = self.mixes[0].id;
                self.set_plays_everything_else(first, true);
            }
        }
    }
    pub fn move_mix(&mut self, id: Id, by: isize) {
        if let Some(i) = self.mixes.iter().position(|m| m.id == id) {
            let j = (i as isize + by).clamp(0, self.mixes.len() as isize - 1) as usize;
            let m = self.mixes.remove(i);
            self.mixes.insert(j, m);
        }
    }
    pub fn mix_mut(&mut self, id: Id) -> Option<&mut Mix> {
        self.mixes.iter_mut().find(|m| m.id == id)
    }
    pub fn add_source(&mut self, mix: Id, kind: SourceKind) {
        if kind == SourceKind::EverythingElse {
            return self.set_plays_everything_else(mix, true);
        }
        let id = self.id();
        if let Some(m) = self.mix_mut(mix) {
            if !m.sources.iter().any(|s| s.kind == kind) && m.sources.len() < 32 {
                m.sources.push(Source { id, kind, gain_db: 0.0, pan: 0.0, muted: false, solo: false, linked: false });
            }
        }
    }
    pub fn remove_source(&mut self, mix: Id, kind: &SourceKind) {
        if *kind == SourceKind::EverythingElse {
            return self.set_plays_everything_else(mix, false);
        }
        if let Some(m) = self.mix_mut(mix) {
            m.sources.retain(|s| &s.kind != kind);
        }
    }
    pub fn set_plays_everything_else(&mut self, mix: Id, on: bool) {
        if !on && self.everything_else_mixes() <= 1 {
            return;
        }
        let id = self.id();
        if let Some(m) = self.mix_mut(mix) {
            if on && !m.sources.iter().any(|s| s.kind == SourceKind::EverythingElse) {
                m.sources.insert(0, Source { id, kind: SourceKind::EverythingElse, gain_db: 0.0, pan: 0.0, muted: false, solo: false, linked: false });
            } else if !on {
                m.sources.retain(|s| s.kind != SourceKind::EverythingElse);
            }
        }
    }
    pub fn set_new_app_mix(&mut self, mix: Id, on: bool) {
        if on && !self.new_app_mixes.contains(&mix) {
            self.new_app_mixes.push(mix);
        } else if !on && self.new_app_mixes.len() > 1 {
            self.new_app_mixes.retain(|m| *m != mix);
        }
    }
    pub fn set_mix_routes(&mut self, mix: Id, pair: usize, bits: u8) {
        if let Some(m) = self.mix_mut(mix) {
            if bits == 0 { m.routes.remove(&pair); } else { m.routes.insert(pair, bits); }
        }
    }
    pub fn add_effect(&mut self, key: ChainKey, kind: EffectKind) -> Id {
        let id = self.id();
        self.chains.entry(key).or_default().push(slot(id, kind));
        id
    }
    pub fn remove_slot(&mut self, key: ChainKey, id: Id) {
        if let Some(c) = self.chains.get_mut(&key) {
            c.retain(|s| s.id != id);
        }
    }
    pub fn move_slot(&mut self, key: ChainKey, id: Id, by: isize) {
        if let Some(c) = self.chains.get_mut(&key) {
            if let Some(i) = c.iter().position(|s| s.id == id) {
                let j = (i as isize + by).clamp(0, c.len() as isize - 1) as usize;
                let s = c.remove(i);
                c.insert(j, s);
            }
        }
    }
    pub fn slot_mut(&mut self, key: ChainKey, id: Id) -> Option<&mut Slot> {
        self.chains.get_mut(&key)?.iter_mut().find(|s| s.id == id)
    }
    /// Every chain there is, with its key: outputs, mixes, sources.
    pub fn all_chains(&self) -> Vec<ChainKey> {
        let mut keys: Vec<ChainKey> = (0..self.pair_count()).map(ChainKey::Pair).collect();
        keys.extend(self.mixes.iter().map(|m| ChainKey::Mix(m.id)));
        let mut seen = Vec::new();
        for s in self.mixes.iter().flat_map(|m| &m.sources) {
            let key = self.source_chain(s.id);
            if !seen.contains(&key) {
                seen.push(key);
                keys.push(key);
            }
        }
        keys
    }

    // ---- simulated levels ---------------------------------------------------------------

    /// A level 0…1 (linear) that moves with time, steady per key.
    pub fn level(&self, key: u64, now: f64) -> f32 {
        if !self.running {
            return 0.0;
        }
        let k = key as f64 * 0.731;
        let v = 0.45 + 0.25 * (now * 1.7 + k).sin() + 0.15 * (now * 5.3 + k * 2.0).sin() + 0.08 * (now * 13.0 + k).sin();
        (v.clamp(0.0, 1.2)) as f32
    }
}
