//! The input mixer: mixes of sources (applications, inputs, devices) with their levels, where they
//! play, and what the mixer does to them – the same for every system. The macOS app keeps these
//! as Swift values and asks for everything worked out of them here, once per change (`facts`,
//! `edit`, `engine_plan`).
//!
//! Gains and masks are as the engine takes them: linear gains per side, a bit per output pair.

use crate::routing::ChannelSource;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

/// The most sources per mix and mixes (as the engine runs them).
pub const MAX_SOURCES: usize = 32;
pub const MAX_MIXES: usize = 16;
/// The range of a mix's volume and a source's level, in dB.
pub const VOLUME_RANGE: (f64, f64) = (-60.0, 12.0);
pub const GAIN_RANGE: (f64, f64) = (-60.0, 12.0);

/// The four points of a mix on a pair: its left or right side to the pair's left or right.
pub mod route_bit {
    pub const LEFT_TO_LEFT: i64 = 1;
    pub const LEFT_TO_RIGHT: i64 = 2;
    pub const RIGHT_TO_LEFT: i64 = 4;
    pub const RIGHT_TO_RIGHT: i64 = 8;
    /// As it is: left to left, right to right.
    pub const STRAIGHT: i64 = LEFT_TO_LEFT | RIGHT_TO_RIGHT;
    /// Swapped: its right on the pair's left and back.
    pub const SWAPPED: i64 = LEFT_TO_RIGHT | RIGHT_TO_LEFT;
}

fn zero() -> f64 {
    0.0
}

fn gain_of(db: f64, range: (f64, f64)) -> f32 {
    10f32.powf(db.clamp(range.0, range.1) as f32 / 20.0)
}

/// Linear gains of a balance (-1 … 1) for left and right: the middle leaves both at 1, turning to
/// one side lowers the other.
pub fn balance_gains(pan: f64) -> (f32, f32) {
    let pan = pan.clamp(-1.0, 1.0) as f32;
    ((1.0 - pan).min(1.0), (1.0 + pan).min(1.0))
}

/// What a mix source is (as the macOS app writes it).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SourceKind {
    /// A running application, by bundle ID (with its helper processes); `name` for display.
    App {
        #[serde(rename = "bundleID")]
        bundle_id: String,
        name: String,
    },
    /// An input channel of the interface (0-based), mono.
    Input { channel: i64 },
    /// Two input channels of the interface, from `first_channel` on (0-based), stereo.
    InputPair {
        #[serde(rename = "firstChannel")]
        first_channel: i64,
    },
    /// Whatever plays to an audio device (by UID); muted there, it plays through its mixes.
    Device { uid: String, name: String },
    /// Everything else: what plays in no mix of its own – in the main mix.
    Others {},
}

impl SourceKind {
    /// The key its chain is stored under.
    pub fn key(&self) -> String {
        match self {
            Self::App { bundle_id, .. } => format!("app:{bundle_id}"),
            Self::Input { channel } => format!("input:{channel}"),
            Self::InputPair { first_channel } => format!("inputs:{first_channel}"),
            Self::Device { uid, .. } => format!("device:{uid}"),
            Self::Others {} => "others".into(),
        }
    }

    pub fn title(&self) -> String {
        match self {
            Self::App { name, .. } | Self::Device { name, .. } => name.clone(),
            Self::Input { channel } => format!("Input {}", channel + 1),
            Self::InputPair { first_channel } => format!("Inputs {}/{}", first_channel + 1, first_channel + 2),
            Self::Others {} => "Everything else".into(),
        }
    }

    pub fn is_stereo(&self) -> bool {
        !matches!(self, Self::Input { .. })
    }
}

/// A source of an input mix.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MixSource {
    #[serde(default = "Uuid::new_v4")]
    pub id: Uuid,
    pub kind: SourceKind,
    /// Level in dB.
    #[serde(rename = "gainDB", default = "zero")]
    pub gain_db: f64,
    /// -1 (left) … 1 (right); for stereo sources the balance.
    #[serde(default)]
    pub pan: f64,
    #[serde(default)]
    pub muted: bool,
    /// Soloed in its mix: while one source of a mix is, the mix plays only its soloed ones.
    #[serde(default)]
    pub solo: bool,
    /// The effect chain it runs through: none the source's shared one (`kind.key()`), otherwise
    /// another chain of the same source (`key` + "#" + an ID). Each chain runs once.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chain: Option<String>,
    /// Its fader linked with the same source's in other mixes (those linked too).
    #[serde(default)]
    pub linked_gain: bool,
    /// How many channels it has (an application's as its tap last had them; 0: not known yet).
    #[serde(default)]
    pub channels: i64,
    /// The channels chosen for it (none: as its tap has them).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chosen_channels: Option<i64>,
    /// Per strip (channel): its level in dB after the source's (missing: 0), and the muted ones.
    #[serde(default)]
    pub strip_gains: Vec<f64>,
    #[serde(default)]
    pub muted_strips: Vec<i64>,
    /// Its strips' faders as one group, and their mutes.
    #[serde(default)]
    pub links_strip_faders: bool,
    #[serde(default)]
    pub links_strip_mutes: bool,
    /// In a stereo mix: the first of the two channels played (none: all mixed down).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stereo_pair: Option<i64>,
    /// In a multichannel mix too as two channels (mixed down, or `stereo_pair`): one strip.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub into_stereo: bool,
    /// Its (first) two channels upmixed to L, R, C and LFE: four strips (the engine's
    /// crossover splits off the LFE). In a stereo mix: L and R with the LFE on both.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub upmix: bool,
    /// How many of its channels played sound so far (the highest one's number).
    #[serde(default)]
    pub played_channels: i64,
    /// Per strip: the channel of the mix it plays on (missing: its own number).
    #[serde(default)]
    pub strip_targets: Vec<i64>,
    /// What the app keeps that the core doesn't know: handed back as it came.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl MixSource {
    pub fn new(kind: SourceKind) -> Self {
        MixSource {
            id: Uuid::new_v4(),
            kind,
            gain_db: 0.0,
            pan: 0.0,
            muted: false,
            solo: false,
            chain: None,
            linked_gain: false,
            channels: 0,
            chosen_channels: None,
            strip_gains: vec![],
            muted_strips: vec![],
            links_strip_faders: false,
            links_strip_mutes: false,
            stereo_pair: None,
            into_stereo: false,
            upmix: false,
            played_channels: 0,
            strip_targets: vec![],
            extra: Default::default(),
        }
    }

    /// The key of the effect chain it runs through.
    pub fn chain_key(&self) -> String {
        self.chain.clone().unwrap_or_else(|| self.kind.key())
    }

    /// A new key for another chain of this source.
    pub fn new_chain_key(kind: &SourceKind) -> String {
        format!("{}#{}", kind.key(), Uuid::new_v4().to_string().to_uppercase())
    }

    /// Linear gains to the mix's left and right: the level, and the pan as a balance.
    pub fn channel_gains(&self) -> (f32, f32) {
        if self.muted {
            return (0.0, 0.0);
        }
        let level = gain_of(self.gain_db, GAIN_RANGE);
        let (left, right) = balance_gains(self.pan);
        (level * left, level * right)
    }

    /// Its gains in a mix where some sources are soloed (`solo_in_mix`): silent unless it is one.
    pub fn channel_gains_soloed(&self, solo_in_mix: bool) -> (f32, f32) {
        if solo_in_mix && !self.solo { (0.0, 0.0) } else { self.channel_gains() }
    }

    /// The application's bundle ID, if this is one.
    pub fn bundle_id(&self) -> Option<&str> {
        if let SourceKind::App { bundle_id, .. } = &self.kind { Some(bundle_id) } else { None }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InputMix {
    #[serde(default = "Uuid::new_v4")]
    pub id: Uuid,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub sources: Vec<MixSource>,
    /// Volume after the chain, in dB.
    #[serde(rename = "volumeDB", default = "zero")]
    pub volume_db: f64,
    #[serde(default)]
    pub muted: bool,
    /// Soloed: while one mix is, only the soloed mixes play (the stereo mix plays on).
    #[serde(default)]
    pub solo: bool,
    /// Balance of the whole mix, -1 (left) … 1 (right).
    #[serde(default)]
    pub pan: f64,
    /// Per channel of the mix (0: left, 1: right, …): the output channels it plays on, added to
    /// what they play, before their pairs' chains.
    #[serde(default)]
    pub outputs: Vec<Vec<i64>>,
    /// The mixes it plays into (nested), after its fader, before their chains.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub into_mixes: Vec<Uuid>,
    /// Where its sides go in those mixes (mix ID → bits, see `route_bit`; missing: straight).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub into_routes: BTreeMap<String, i64>,
    /// Into those mixes beyond its first two channels' four points: per mix ID, per channel of it
    /// (as text), the channels there it plays on.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub into_channels: BTreeMap<String, BTreeMap<String, Vec<i64>>>,
    /// Its chains work on each of its channels alone (else on each pair of them).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub chains_per_channel: bool,
    /// A stereo output: its multichannel sources come in as two channels, the mix stays at two.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub stereo: bool,
    /// What the app keeps that the core doesn't know: handed back as it came.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl InputMix {
    pub fn new(name: &str) -> Self {
        InputMix {
            id: Uuid::new_v4(),
            name: name.into(),
            sources: vec![],
            volume_db: 0.0,
            muted: false,
            solo: false,
            pan: 0.0,
            outputs: vec![],
            into_mixes: vec![],
            into_routes: BTreeMap::new(),
            into_channels: BTreeMap::new(),
            chains_per_channel: false,
            stereo: false,
            extra: Default::default(),
        }
    }

    /// The key of its own chain (after its sources are summed).
    pub fn chain_key(&self) -> String {
        format!("mix:{}", self.id.to_string().to_uppercase())
    }

    /// Whether one of its sources is soloed (the mix then plays only those).
    pub fn has_soloed_source(&self) -> bool {
        self.sources.iter().any(|s| s.solo)
    }

    /// Linear gain of the whole mix.
    pub fn gain(&self) -> f32 {
        if self.muted { 0.0 } else { gain_of(self.volume_db, VOLUME_RANGE) }
    }

    /// Its gain among mixes where some are soloed (`solo_among_mixes`): silent unless it is one.
    pub fn gain_soloed(&self, solo_among_mixes: bool) -> f32 {
        if solo_among_mixes && !self.solo { 0.0 } else { self.gain() }
    }

    /// The output pairs (0 = 1/2) it plays on.
    pub fn output_pairs(&self) -> Vec<i64> {
        let mut pairs: Vec<i64> = self.outputs.iter().flatten().map(|c| c / 2).collect();
        pairs.sort_unstable();
        pairs.dedup();
        pairs
    }

    /// The output channels one of its channels plays on.
    pub fn outputs_of(&self, channel: usize) -> &[i64] {
        self.outputs.get(channel).map_or(&[], |o| o.as_slice())
    }

    /// Lets one of its channels play on an output channel or not.
    pub fn set_output(&mut self, output: i64, channel: usize, on: bool) {
        if self.outputs.len() <= channel {
            self.outputs.resize(channel + 1, vec![]);
        }
        let list = &mut self.outputs[channel];
        list.retain(|o| *o != output);
        if on {
            list.push(output);
            list.sort_unstable();
        }
    }

    /// The output channels one of its channels plays on, as the engine takes them (bit n: channel n).
    pub fn output_mask(&self, channel: usize) -> u128 {
        self.outputs_of(channel).iter().filter(|c| (0..128).contains(*c)).fold(0, |m, c| m | 1u128 << c)
    }

    /// Its left and right side's points on a pair (0: it doesn't play there).
    pub fn routes_on_pair(&self, pair: i64) -> i64 {
        PAIR_POINTS.iter().filter(|(_, side, out)| self.outputs_of(*side).contains(&(2 * pair + out))).fold(0, |b, p| b | p.0)
    }

    /// Sets its left and right side's points on a pair (0: off the pair; its other channels
    /// keep theirs).
    pub fn set_routes(&mut self, bits: i64, pair: i64) {
        // Its left and right only: its other channels keep their points.
        for list in self.outputs.iter_mut().take(2) {
            list.retain(|c| c / 2 != pair);
        }
        for (bit, side, out) in PAIR_POINTS {
            if bits & bit != 0 {
                self.set_output(2 * pair + out, side, true);
            }
        }
    }

    /// Adds a source unless the mix has it already (by kind key) or is full; whether it did.
    pub fn add(&mut self, source: MixSource) -> bool {
        if self.sources.iter().any(|s| s.kind.key() == source.kind.key()) || self.sources.len() >= MAX_SOURCES {
            return false;
        }
        self.sources.push(source);
        true
    }

    /// Plays on an output pair or not (off: its points there go too).
    pub fn set_playing(&mut self, pair: i64, on: bool) {
        if on && !self.output_pairs().contains(&pair) {
            self.set_routes(route_bit::STRAIGHT, pair);
        } else if !on {
            for list in &mut self.outputs {
                list.retain(|c| c / 2 != pair);
            }
        }
    }
}

/// A mix's left and right side on a pair's channels: (bit, side, output channel of the pair).
const PAIR_POINTS: [(i64, usize, i64); 4] =
    [(route_bit::LEFT_TO_LEFT, 0, 0), (route_bit::LEFT_TO_RIGHT, 0, 1), (route_bit::RIGHT_TO_LEFT, 1, 0), (route_bit::RIGHT_TO_RIGHT, 1, 1)];

// MARK: What the mixer does to the mixes

/// A source moved from one mix to another (with its level, pan and chain); into a mix that has it
/// already, only taken out of the first.
pub fn moving_source(mixes: &[InputMix], source: Uuid, from: Uuid, to: Uuid) -> Vec<InputMix> {
    let mut mixes = mixes.to_vec();
    if to == from {
        return mixes;
    }
    let Some(moved) = mixes.iter().find(|m| m.id == from).and_then(|m| m.sources.iter().find(|s| s.id == source)).cloned() else { return mixes };
    if let Some(mix) = mixes.iter_mut().find(|m| m.id == from) {
        mix.sources.retain(|s| s.id != source);
    }
    if let Some(mix) = mixes.iter_mut().find(|m| m.id == to) {
        mix.add(moved);
    }
    mixes
}

/// The mixes in this order (IDs not among them left out; mixes not named left out too).
pub fn ordered(mixes: &[InputMix], ids: &[Uuid]) -> Vec<InputMix> {
    ids.iter().filter_map(|id| mixes.iter().find(|m| m.id == *id).cloned()).collect()
}

/// The order with a mix moved one place left (-1) or right (+1).
pub fn order_moving_by(mixes: &[InputMix], id: Uuid, step: i64) -> Option<Vec<Uuid>> {
    let mut ids: Vec<Uuid> = mixes.iter().map(|m| m.id).collect();
    let index = ids.iter().position(|i| *i == id)? as i64;
    let other = index + step;
    if other < 0 || other >= ids.len() as i64 {
        return None;
    }
    ids.swap(index as usize, other as usize);
    Some(ids)
}

/// The order with a mix put before another (None for `before`: at the end).
pub fn order_moving_before(mixes: &[InputMix], id: Uuid, before: Option<Uuid>) -> Option<Vec<Uuid>> {
    let mut ids: Vec<Uuid> = mixes.iter().map(|m| m.id).collect();
    if Some(id) == before {
        return None;
    }
    let index = ids.iter().position(|i| *i == id)?;
    ids.remove(index);
    let at = before.and_then(|b| ids.iter().position(|i| *i == b)).unwrap_or(ids.len());
    ids.insert(at, id);
    Some(ids)
}

/// A linked fader moved: the same source's linked faders in the other mixes take its level.
pub fn following_linked_gain(mixes: &[InputMix], changed: &MixSource, mix: Uuid) -> Vec<InputMix> {
    let mut mixes = mixes.to_vec();
    if !changed.linked_gain {
        return mixes;
    }
    let key = changed.kind.key();
    for m in mixes.iter_mut().filter(|m| m.id != mix) {
        for s in m.sources.iter_mut().filter(|s| s.kind.key() == key && s.linked_gain) {
            s.gain_db = changed.gain_db;
        }
    }
    mixes
}

/// The level of a source's linked faders in other mixes (the one a fader takes when linked).
pub fn linked_gain(mixes: &[InputMix], key: &str, except: Uuid) -> Option<f64> {
    mixes.iter().flat_map(|m| &m.sources).find(|s| s.kind.key() == key && s.linked_gain && s.id != except).map(|s| s.gain_db)
}

/// The routing once mix `index` is gone: its routes off, the later mixes' one place up.
pub fn removing_mix(routes: &[u8], index: usize) -> Vec<u8> {
    routes
        .iter()
        .map(|raw| match ChannelSource::from_raw(i64::from(*raw)) {
            ChannelSource::Mix { mix, right } => {
                let mix = mix as usize;
                if mix == index {
                    0
                } else if mix > index {
                    ChannelSource::Mix { mix: (mix - 1) as u8, right }.raw()
                } else {
                    *raw
                }
            }
            _ => *raw,
        })
        .collect()
}

// MARK: Channels, strips and lanes (multichannel)

/// The most channels taken of a source (as the engine takes them of an application).
pub const MAX_CHANNELS: i64 = 16;
/// The most sources the engine runs (all mixes together, strips counted).
pub const MAX_ENGINE_SOURCES: usize = 64;
/// The most mixes the engine runs (lanes counted).
pub const MAX_ENGINE_MIXES: usize = 16;

/// A channel's name among so many: the speakers of 5.1 and 7.1 (as macOS orders them), L/R for
/// stereo, numbers otherwise.
/// An upmix's parts: L, R, C, LFE.
pub const UPMIX_PARTS: usize = 4;

/// An upmix's part in a stereo mix (left, right): L and R as they are, the LFE (the lows
/// taken off them) on both, the center left out (it is in L and R already).
pub fn upmix_stereo_gains(part: usize) -> (f32, f32) {
    [(1.0, 0.0), (0.0, 1.0), (0.0, 0.0), (1.0, 1.0)].get(part).copied().unwrap_or((0.0, 0.0))
}

pub fn channel_name(channel: usize, of: usize) -> String {
    let names: &[&str] = match of {
        2 => &["L", "R"],
        4 => &["L", "R", "C", "LFE"],
        6 => &["L", "R", "C", "LFE", "Ls", "Rs"],
        8 => &["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"],
        _ => &[],
    };
    names.get(channel).map_or_else(|| (channel + 1).to_string(), |n| n.to_string())
}

/// Where a channel is in a mix's lanes: the lane, and its side there (a channel alone in its lane
/// keeps its side, so a stereo source needs no crossing).
pub fn place(channel: usize, per_channel: bool) -> (usize, usize) {
    (if per_channel { channel } else { channel / 2 }, channel % 2)
}

/// A channel's share of left and right when a source of `count` channels is mixed down to stereo:
/// L and R as they are, the center (5 channels or more) on both at -3 dB, the LFE (6 or more) left
/// out, the others to their side at -3 dB.
pub fn downmix_gains(channel: usize, count: usize) -> (f32, f32) {
    const HALF: f32 = 0.7071;
    match channel {
        0 => (1.0, 0.0),
        1 => (0.0, 1.0),
        2 if count >= 5 => (HALF, HALF),
        3 if count >= 6 => (0.0, 0.0),
        c if c % 2 == 0 => (HALF, 0.0),
        _ => (0.0, HALF),
    }
}

impl MixSource {
    /// Its strips: one per channel when it has more than two (each with a chain of its own), else
    /// one. Not chosen: as many as play – a stereo application on a device of 16 channels is one
    /// stereo strip, 5.1 six strips.
    pub fn strips(&self) -> usize {
        if self.upmix {
            return UPMIX_PARTS;
        }
        let count = self.chosen_channels.unwrap_or(self.channels);
        if count <= 2 {
            return 1;
        }
        let most = if self.chosen_channels.is_some() { MAX_CHANNELS } else if self.played_channels > 2 { MAX_CHANNELS.min(self.played_channels) } else { 1 };
        count.min(most).max(1) as usize
    }

    /// The two channels played in a stereo mix (none: all mixed down), within its channels.
    pub fn stereo_pair_start(&self) -> Option<usize> {
        let strips = self.strips();
        let first = self.stereo_pair?;
        (strips > 1).then(|| first.clamp(0, strips as i64 - 2) as usize)
    }

    /// A strip's level in dB.
    pub fn strip_gain_db(&self, strip: usize) -> f64 {
        self.strip_gains.get(strip).copied().unwrap_or(0.0)
    }

    /// A strip's linear gain (its level and mute; the source's own comes on top).
    pub fn strip_gain(&self, strip: usize) -> f32 {
        if self.muted_strips.contains(&(strip as i64)) { 0.0 } else { gain_of(self.strip_gain_db(strip), GAIN_RANGE) }
    }

    /// Sets a strip's level in dB; linked faders: all strips.
    pub fn set_strip_gain_db(&mut self, strip: usize, db: f64) {
        let count = if self.links_strip_faders { (strip + 1).max(self.strips()).max(self.strip_gains.len()) } else { strip + 1 };
        if self.strip_gains.len() < count {
            self.strip_gains.resize(count, 0.0);
        }
        if self.links_strip_faders {
            self.strip_gains = vec![db; count];
        } else {
            self.strip_gains[strip] = db;
        }
    }

    /// Mutes a strip or turns it on again – linked mutes: all strips with it.
    pub fn toggle_strip_mute(&mut self, strip: usize) {
        let mute = !self.muted_strips.contains(&(strip as i64));
        let affected: Vec<i64> = if self.links_strip_mutes { (0..(strip + 1).max(self.strips()) as i64).collect() } else { vec![strip as i64] };
        self.muted_strips.retain(|s| !affected.contains(s));
        if mute {
            self.muted_strips.extend(affected);
        }
    }

    /// The mix channel a strip plays on.
    pub fn strip_target(&self, strip: usize) -> usize {
        self.strip_targets.get(strip).map_or(strip, |t| (*t).max(0) as usize)
    }

    /// Lets a strip play on a mix channel.
    pub fn set_strip_target(&mut self, strip: usize, channel: usize) {
        while self.strip_targets.len() <= strip {
            self.strip_targets.push(self.strip_targets.len() as i64);
        }
        self.strip_targets[strip] = channel as i64;
    }

    /// The chain key of one of its strips: the first runs through its chain, the others through
    /// their own ("…/2", "…/3").
    pub fn strip_key(&self, strip: usize) -> String {
        if strip == 0 { self.chain_key() } else { format!("{}/{}", self.chain_key(), strip + 1) }
    }

    /// What the app reads of it without working it out: its strips and gains.
    pub fn facts(&self) -> SourceFacts {
        let strips = self.strips();
        let (left, right) = self.channel_gains();
        SourceFacts { strips, stereo_pair_start: self.stereo_pair_start(), gains: [left, right], strip_gains: (0..strips).map(|s| self.strip_gain(s)).collect() }
    }
}

/// What the app reads of a source (worked out here once per change).
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceFacts {
    pub strips: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub stereo_pair_start: Option<usize>,
    /// Linear gains to the mix's left and right (level, balance, mute).
    pub gains: [f32; 2],
    /// Per strip: its linear gain.
    pub strip_gains: Vec<f32>,
}

/// What the app reads of a mix (worked out here once per change).
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MixFacts {
    pub channels: usize,
    pub lanes: usize,
    pub plays_stereo: bool,
    /// Its linear gain (volume, mute).
    pub gain: f32,
    /// Per channel: its lane and side.
    pub places: Vec<[usize; 2]>,
    /// Per channel: its name.
    pub channel_names: Vec<String>,
    /// The output pairs it plays on, and its points on each.
    pub output_pairs: Vec<i64>,
    pub pair_routes: BTreeMap<String, i64>,
    /// Per mix it plays into (by ID): its points there, and per channel the channels there it
    /// plays on (whatever that mix has; the app leaves out the ones beyond).
    pub routes_into: BTreeMap<String, i64>,
    pub targets: BTreeMap<String, Vec<Vec<usize>>>,
}

impl InputMix {
    /// Plays as stereo: chosen so, or no multichannel support (`multichannel`).
    pub fn plays_stereo(&self, multichannel: bool) -> bool {
        self.stereo || !multichannel
    }

    /// Its channels: as many as its widest source has, or the highest one a strip plays on (at
    /// least two).
    pub fn channels(&self, multichannel: bool) -> usize {
        if self.plays_stereo(multichannel) {
            return 2;
        }
        self.sources
            .iter()
            .map(|s| {
                let strips = s.strips();
                if strips > 1 && !s.into_stereo { strips.max((0..strips).map(|k| s.strip_target(k) + 1).max().unwrap_or(0)) } else { 2 }
            })
            .max()
            .unwrap_or(2)
            .max(2)
    }

    /// The engine runs it as stereo lanes: one per pair of its channels, or per channel.
    pub fn lanes(&self, multichannel: bool) -> usize {
        let channels = self.channels(multichannel);
        if self.chains_per_channel { channels } else { channels.div_ceil(2) }
    }

    /// Its points into another mix (0: not into it).
    pub fn routes_into(&self, target: Uuid) -> i64 {
        if !self.into_mixes.contains(&target) {
            return 0;
        }
        self.into_routes.get(&key_of(target)).copied().unwrap_or(route_bit::STRAIGHT)
    }

    /// Sets its points into another mix (0: not into it any more, unless channels beyond the first
    /// two play there).
    pub fn set_routes_into(&mut self, target: Uuid, bits: i64) {
        let key = key_of(target);
        if bits == 0 && self.into_channels.get(&key).is_some_and(|c| c.values().any(|l| !l.is_empty())) {
            self.into_routes.insert(key, 0);
        } else if bits == 0 {
            self.into_mixes.retain(|m| *m != target);
            self.into_routes.remove(&key);
            self.into_channels.remove(&key);
        } else {
            if !self.into_mixes.contains(&target) {
                self.into_mixes.push(target);
            }
            if bits == route_bit::STRAIGHT {
                self.into_routes.remove(&key);
            } else {
                self.into_routes.insert(key, bits);
            }
        }
    }

    /// The channels of another mix (of `count`) one of its channels plays on.
    pub fn targets(&self, channel: usize, target: Uuid, count: usize) -> Vec<usize> {
        if !self.into_mixes.contains(&target) {
            return vec![];
        }
        let bits = self.routes_into(target);
        let mut list: Vec<usize> = if channel < 2 { PAIR_POINTS.iter().filter(|p| bits & p.0 != 0 && p.1 == channel).map(|p| p.2 as usize).collect() } else { vec![] };
        if let Some(more) = self.into_channels.get(&key_of(target)).and_then(|c| c.get(&channel.to_string())) {
            list.extend(more.iter().filter(|c| **c >= 0).map(|c| *c as usize));
        }
        list.retain(|c| *c < count);
        list
    }

    /// Into another mix (of `count` channels) with linked channels: its channels from 3 on onto
    /// the same ones there.
    pub fn link_channels(&mut self, target: Uuid, count: usize, multichannel: bool) {
        if !self.into_mixes.contains(&target) {
            return;
        }
        let key = key_of(target);
        for channel in 2..self.channels(multichannel).min(count).max(2) {
            self.into_channels.entry(key.clone()).or_default().insert(channel.to_string(), vec![channel as i64]);
        }
    }

    /// Lets one of its channels play on a channel of another mix (of `count`), or not.
    pub fn set_target(&mut self, to: usize, channel: usize, target: Uuid, count: usize, on: bool) {
        if channel < 2 && to < 2 {
            let point = PAIR_POINTS.iter().find(|p| p.1 == channel && p.2 as usize == to).map_or(0, |p| p.0);
            let bits = self.routes_into(target);
            return self.set_routes_into(target, if on { bits | point } else { bits & !point });
        }
        let key = key_of(target);
        if !self.into_mixes.contains(&target) {
            self.into_mixes.push(target);
            self.into_routes.insert(key.clone(), 0);
        }
        let mut list: Vec<usize> = self.targets(channel, target, count).into_iter().filter(|c| channel >= 2 || *c >= 2).collect();
        list.retain(|c| *c != to);
        if on {
            list.push(to);
            list.sort_unstable();
        }
        self.into_channels.entry(key).or_default().insert(channel.to_string(), list.into_iter().map(|c| c as i64).collect());
        if self.routes_into(target) == 0 {
            self.set_routes_into(target, 0);
        }
    }

    /// Sets the output pairs it plays on: new ones as they are, ones left out off.
    pub fn set_output_pairs(&mut self, pairs: &[i64]) {
        for pair in self.output_pairs() {
            if !pairs.contains(&pair) {
                for list in &mut self.outputs {
                    list.retain(|c| c / 2 != pair);
                }
            }
        }
        for pair in pairs {
            if *pair >= 0 && !self.output_pairs().contains(pair) {
                self.set_routes(route_bit::STRAIGHT, *pair);
            }
        }
    }

    /// What the app reads of it without working it out.
    pub fn facts(&self, multichannel: bool) -> MixFacts {
        let channels = self.channels(multichannel);
        MixFacts {
            channels,
            lanes: self.lanes(multichannel),
            plays_stereo: self.plays_stereo(multichannel),
            gain: self.gain(),
            places: (0..channels).map(|c| { let (l, s) = place(c, self.chains_per_channel); [l, s] }).collect(),
            channel_names: (0..channels).map(|c| channel_name(c, channels)).collect(),
            output_pairs: self.output_pairs(),
            pair_routes: self.output_pairs().into_iter().map(|p| (p.to_string(), self.routes_on_pair(p))).collect(),
            routes_into: self.into_mixes.iter().map(|m| (key_of(*m), self.routes_into(*m))).collect(),
            targets: self.into_mixes.iter().map(|m| (key_of(*m), (0..channels).map(|c| self.targets(c, *m, usize::MAX)).collect())).collect(),
        }
    }
}

/// A mix ID as the app keys it (upper case, as Swift writes UUIDs).
fn key_of(id: Uuid) -> String {
    id.to_string().to_uppercase()
}

/// A mix as JSON with what the app reads of it and its sources (`facts`).
pub fn with_facts(mix: &InputMix, multichannel: bool) -> serde_json::Value {
    let mut value = serde_json::to_value(mix).unwrap_or_default();
    if let Some(object) = value.as_object_mut() {
        object.insert("facts".into(), serde_json::to_value(mix.facts(multichannel)).unwrap_or_default());
        if let Some(sources) = object.get_mut("sources").and_then(|s| s.as_array_mut()) {
            for (json, source) in sources.iter_mut().zip(&mix.sources) {
                if let Some(o) = json.as_object_mut() {
                    o.insert("facts".into(), serde_json::to_value(source.facts()).unwrap_or_default());
                }
            }
        }
    }
    value
}

/// A source as JSON with what the app reads of it (`facts`).
pub fn source_with_facts(source: &MixSource) -> serde_json::Value {
    let mut value = serde_json::to_value(source).unwrap_or_default();
    if let Some(o) = value.as_object_mut() {
        o.insert("facts".into(), serde_json::to_value(source.facts()).unwrap_or_default());
    }
    value
}

/// A change to one mix (the app's mutating calls), by name and arguments; `None`: not understood.
pub fn edit(mix: &mut InputMix, op: &str, args: &serde_json::Value, multichannel: bool) -> Option<()> {
    let u = |k: &str| args.get(k).and_then(|v| v.as_u64()).map(|v| v as usize);
    let i = |k: &str| args.get(k).and_then(|v| v.as_i64());
    let b = |k: &str| args.get(k).and_then(|v| v.as_bool());
    let id = |k: &str| args.get(k).and_then(|v| v.as_str()).and_then(|t| Uuid::parse_str(t).ok());
    match op {
        "setOutput" => mix.set_output(i("output")?, u("channel")?, b("on")?),
        "setOutputPairs" => mix.set_output_pairs(&serde_json::from_value::<Vec<i64>>(args.get("pairs")?.clone()).ok()?),
        "setRoutesOnPair" => mix.set_routes(i("bits")?, i("pair")?),
        "setRoutesIntoMix" => mix.set_routes_into(id("target")?, i("bits")?),
        "setTarget" => mix.set_target(u("to")?, u("channel")?, id("target")?, u("count")?, b("on")?),
        "linkChannels" => mix.link_channels(id("target")?, u("count")?, multichannel),
        "setPlaying" => mix.set_playing(i("pair")?, b("on")?),
        "add" => {
            let source: MixSource = serde_json::from_value(args.get("source")?.clone()).ok()?;
            mix.add(source);
        }
        _ => return None,
    }
    Some(())
}

/// A change to one source (the app's mutating calls); `None`: not understood.
pub fn edit_source(source: &mut MixSource, op: &str, args: &serde_json::Value) -> Option<()> {
    let u = |k: &str| args.get(k).and_then(|v| v.as_u64()).map(|v| v as usize);
    match op {
        "setStripGainDB" => source.set_strip_gain_db(u("strip")?, args.get("db")?.as_f64()?),
        "toggleStripMute" => source.toggle_strip_mute(u("strip")?),
        "setStripTarget" => source.set_strip_target(u("strip")?, u("channel")?),
        _ => return None,
    }
    Some(())
}

/// Each mix's lanes in the engine: its own index first, then the rest after all first lanes (as
/// many as there are places).
pub fn engine_lanes(mixes: &[InputMix], multichannel: bool) -> Vec<Vec<usize>> {
    let mut next = mixes.len();
    mixes
        .iter()
        .enumerate()
        .map(|(m, mix)| {
            let mut lanes = vec![m];
            for _ in 1..mix.lanes(multichannel).max(1) {
                if next < MAX_ENGINE_MIXES {
                    lanes.push(next);
                    next += 1;
                }
            }
            lanes
        })
        .collect()
}

/// The mixes' indices in the order they are worked out: a mix after every mix that plays into it.
pub fn nesting_order(mixes: &[InputMix]) -> Vec<usize> {
    fn put(mixes: &[InputMix], index: usize, depth: usize, placed: &mut BTreeSet<usize>, order: &mut Vec<usize>) {
        if placed.contains(&index) || depth > mixes.len() {
            return;
        }
        let id = mixes[index].id;
        for (child, other) in mixes.iter().enumerate() {
            if other.into_mixes.contains(&id) {
                put(mixes, child, depth + 1, placed, order);
            }
        }
        if placed.insert(index) {
            order.push(index);
        }
    }
    let (mut placed, mut order) = (BTreeSet::new(), vec![]);
    for index in 0..mixes.len() {
        put(mixes, index, 0, &mut placed, &mut order);
    }
    order
}

/// Whether `mix` playing into `target` would close a circle, or is the mix itself.
pub fn would_nest(mixes: &[InputMix], mix: Uuid, target: Uuid) -> bool {
    if mix == target {
        return true;
    }
    let (mut seen, mut stack) = (BTreeSet::new(), vec![target]);
    while let Some(current) = stack.pop() {
        if !seen.insert(current) {
            continue;
        }
        let Some(found) = mixes.iter().find(|m| m.id == current) else { continue };
        if found.into_mixes.contains(&mix) {
            return true;
        }
        stack.extend(&found.into_mixes);
    }
    false
}

/// A source in an engine mix: its index among the engine's sources, its gains to the lane's sides.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct LaneSource {
    pub source: usize,
    pub left: f32,
    pub right: f32,
}

/// One engine mix (a lane of a mix) as the engine takes it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct EngineMix {
    /// The engine's mix index.
    pub index: usize,
    pub gain: f32,
    /// The balance on its sides.
    pub balance: [f32; 2],
    pub sources: Vec<LaneSource>,
    /// Per side: the output channels (bit n: channel n; low and high 64 bits).
    pub outputs: [[u64; 2]; 2],
    /// Per side: the engine mix sides it plays into (bit 2 × mix + side).
    pub into: [[u64; 2]; 2],
}

/// What the engine runs of the mixes: its sources, its mixes (lanes), their order.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct EnginePlan {
    pub sources: Vec<EngineSource>,
    pub mixes: Vec<EngineMix>,
    pub lanes: Vec<Vec<usize>>,
    pub order: Vec<usize>,
}

/// Everything the engine takes of the mixes, worked out at once.
pub fn engine_plan(mixes: &[InputMix], multichannel: bool) -> EnginePlan {
    let mixes = &mixes[..mixes.len().min(MAX_ENGINE_MIXES)];
    let sources = engine_sources(mixes);
    let index: BTreeMap<&str, usize> = sources.iter().enumerate().rev().map(|(k, s)| (s.chain_key.as_str(), k)).collect();
    let lanes = engine_lanes(mixes, multichannel);
    let any_solo = mixes.iter().any(|m| m.solo);
    let mut plan = vec![];
    for (m, mix) in mixes.iter().enumerate() {
        let per_channel = mix.chains_per_channel;
        let solo_in_mix = mix.has_soloed_source();
        let channels = mix.channels(multichannel);
        let lane_count = lanes[m].len();
        let mut entries: Vec<Vec<LaneSource>> = vec![vec![]; lane_count];
        let (first, second) = (place(0, per_channel), place(1, per_channel));
        let both = |entries: &mut Vec<Vec<LaneSource>>, k: usize, l: f32, r: f32| {
            if first.0 == second.0 {
                entries[first.0].push(LaneSource { source: k, left: l, right: r });
            } else {
                entries[first.0].push(LaneSource { source: k, left: l, right: 0.0 });
                if let Some(lane) = entries.get_mut(second.0) {
                    lane.push(LaneSource { source: k, left: 0.0, right: r });
                }
            }
        };
        for source in mix.sources.iter().take(MAX_SOURCES) {
            let (gl, gr) = source.channel_gains_soloed(solo_in_mix);
            let strips = source.strips();
            if strips > 1 && (mix.plays_stereo(multichannel) || source.into_stereo) {
                let pair = if source.upmix { None } else { source.stereo_pair_start() };
                let range = pair.map_or(0..strips, |p| p..p + 2);
                for strip in range {
                    let Some(&k) = index.get(source.strip_key(strip).as_str()) else { continue };
                    let share = if source.upmix {
                        upmix_stereo_gains(strip)
                    } else {
                        pair.map_or_else(|| downmix_gains(strip, strips), |p| if strip == p { (1.0, 0.0) } else { (0.0, 1.0) })
                    };
                    if share.0 > 0.0 || share.1 > 0.0 {
                        both(&mut entries, k, share.0 * gl, share.1 * gr);
                    }
                }
            } else if strips > 1 {
                let level = gl.max(gr);
                for strip in 0..strips {
                    let Some(&k) = index.get(source.strip_key(strip).as_str()) else { continue };
                    let level = level * source.strip_gain(strip);
                    let (lane, side) = place(source.strip_target(strip).min(channels - 1), per_channel);
                    if lane < lane_count {
                        entries[lane].push(LaneSource { source: k, left: if side == 0 { level } else { 0.0 }, right: if side == 1 { level } else { 0.0 } });
                    }
                }
            } else if let Some(&k) = index.get(source.chain_key().as_str()) {
                both(&mut entries, k, gl, gr);
            }
        }
        let mut outputs = vec![[[0u64; 2]; 2]; lane_count];
        let mut into = outputs.clone();
        for channel in 0..channels {
            let (lane, side) = place(channel, per_channel);
            if lane >= lane_count {
                continue;
            }
            let mask = mix.output_mask(channel);
            outputs[lane][side][0] |= mask as u64;
            outputs[lane][side][1] |= (mask >> 64) as u64;
        }
        for target in &mix.into_mixes {
            let Some(t) = mixes.iter().position(|o| o.id == *target) else { continue };
            for from in 0..channels {
                for to in mix.targets(from, *target, mixes[t].channels(multichannel)) {
                    let (lane, side) = place(from, per_channel);
                    let (goal_lane, goal_side) = place(to, mixes[t].chains_per_channel);
                    if lane >= lane_count || goal_lane >= lanes[t].len() {
                        continue;
                    }
                    let bit = 2 * lanes[t][goal_lane] + goal_side;
                    into[lane][side][bit / 64] |= 1 << (bit % 64);
                }
            }
        }
        let (bl, br) = balance_gains(mix.pan);
        for (lane, &engine_mix) in lanes[m].iter().enumerate() {
            plan.push(EngineMix {
                index: engine_mix,
                gain: mix.gain_soloed(any_solo),
                balance: [if lane == first.0 { bl } else { 1.0 }, if lane == second.0 { br } else { 1.0 }],
                sources: std::mem::take(&mut entries[lane]),
                outputs: outputs[lane],
                into: into[lane],
            });
        }
    }
    let order = nesting_order(mixes).into_iter().filter(|i| *i < lanes.len()).flat_map(|i| lanes[i].clone()).collect();
    EnginePlan { sources, mixes: plan, lanes, order }
}

// MARK: Levels alone (a fader drag)

/// The mixes' levels as the app sends them on a fader drag, a flat list of numbers: per mix its
/// volume (dB), mute, solo (1/0), pan and the number of its sources; per source its level (dB),
/// pan, mute, solo, then its strips' levels (their number, then each) and its muted strips
/// (their number, then each). Taken into `mixes` if it fits them (the same mixes and sources),
/// else `None` and nothing changes.
pub fn take_levels(mixes: &mut [InputMix], levels: &[f64]) -> Option<()> {
    let mut at = 0;
    let mut next = || -> Option<f64> {
        let v = *levels.get(at)?;
        at += 1;
        Some(v)
    };
    let mut taken = mixes.to_vec();
    for mix in &mut taken {
        mix.volume_db = next()?;
        mix.muted = next()? != 0.0;
        mix.solo = next()? != 0.0;
        mix.pan = next()?;
        if next()? as usize != mix.sources.len() {
            return None;
        }
        for source in &mut mix.sources {
            source.gain_db = next()?;
            source.pan = next()?;
            source.muted = next()? != 0.0;
            source.solo = next()? != 0.0;
            let n = next()? as usize;
            source.strip_gains = (0..n).map(|_| next()).collect::<Option<_>>()?;
            let n = next()? as usize;
            source.muted_strips = (0..n).map(|_| next().map(|v| v as i64)).collect::<Option<_>>()?;
        }
    }
    if next().is_some() {
        return None;
    }
    mixes.clone_from_slice(&taken);
    Some(())
}

// MARK: What is saved, and what the engine runs

/// A source as the engine runs it: one source (or one channel of it, a strip) through one chain.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct EngineSource {
    pub kind: SourceKind,
    #[serde(rename = "chainKey")]
    pub chain_key: String,
    /// The channel of a strip (none: the whole source).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub channel: Option<usize>,
    /// `channel` is a part of its upmix (0 L, 1 R, 2 C, 3 LFE), not one of its own channels.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub upmix: bool,
    /// The whole source's chain key (its input gain and polarity are for all its strips).
    #[serde(rename = "sourceKey")]
    pub source_key: String,
}

/// The sources of all mixes with their chains, each chain once, in order of first use (a source
/// of several strips one per strip): the engine runs each once; its index here is its index in
/// the engine.
pub fn engine_sources(mixes: &[InputMix]) -> Vec<EngineSource> {
    let mut seen = BTreeSet::new();
    mixes
        .iter()
        .flat_map(|m| &m.sources)
        .filter(|s| seen.insert(s.chain_key()))
        .flat_map(|s| {
            let strips = s.strips();
            if strips == 1 {
                vec![EngineSource { kind: s.kind.clone(), chain_key: s.chain_key(), channel: None, upmix: false, source_key: s.chain_key() }]
            } else {
                (0..strips)
                    .map(|k| EngineSource { kind: s.kind.clone(), chain_key: s.strip_key(k), channel: Some(k), upmix: s.upmix, source_key: s.chain_key() })
                    .collect()
            }
        })
        .take(MAX_ENGINE_SOURCES)
        .collect()
}

/// What all mixes capture on their own (each once, in order of first use): applications and
/// devices, by kind key. Their index here is the engine's application index.
pub fn captures(mixes: &[InputMix]) -> Vec<String> {
    let mut seen = BTreeSet::new();
    engine_sources(mixes)
        .into_iter()
        .filter(|s| matches!(s.kind, SourceKind::App { .. } | SourceKind::Device { .. }))
        .map(|s| s.kind.key())
        .filter(|key| seen.insert(key.clone()))
        .collect()
}

/// The applications all mixes take (each once, in order of first use): the ones captured on their
/// own, by bundle ID.
pub fn captured_apps(mixes: &[InputMix]) -> Vec<String> {
    let mut seen = BTreeSet::new();
    engine_sources(mixes)
        .into_iter()
        .filter_map(|s| if let SourceKind::App { bundle_id, .. } = s.kind { Some(bundle_id) } else { None })
        .filter(|id| seen.insert(id.clone()))
        .collect()
}

/// Whether a process (its bundle ID) belongs to an application: the app itself or one of its
/// helpers (bundle IDs below the app's, e.g. com.google.Chrome.helper).
pub fn process_belongs_to(process: &str, app: &str) -> bool {
    process == app || process.starts_with(&format!("{app}."))
}

/// Mixes as saved: no more than the engine runs.
pub fn limited(mut mixes: Vec<InputMix>) -> Vec<InputMix> {
    mixes.truncate(MAX_MIXES);
    mixes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fields_of_the_app_pass_through() {
        let json = r#"{"id":"00000000-0000-0000-0000-000000000001","sources":[{"kind":{"input":{"channel":0}},"channels":6,"stripGains":[1.5]}],"chainsPerChannel":true}"#;
        let mix: InputMix = serde_json::from_str(json).unwrap();
        let back = serde_json::to_value(&mix).unwrap();
        assert_eq!(back["chainsPerChannel"], true);
        assert_eq!(back["sources"][0]["channels"], 6);
        assert_eq!(back["sources"][0]["stripGains"][0], 1.5);
    }

    fn app(id: &str) -> MixSource {
        MixSource::new(SourceKind::App { bundle_id: id.into(), name: id.into() })
    }

    fn mix(name: &str, sources: Vec<MixSource>) -> InputMix {
        InputMix { sources, ..InputMix::new(name) }
    }

    fn surround(played: i64) -> MixSource {
        MixSource { channels: 6, played_channels: played, ..app("mpv") }
    }

    #[test]
    fn strips_follow_the_channels_played() {
        assert_eq!(surround(0).strips(), 1);
        assert_eq!(surround(2).strips(), 1);
        assert_eq!(surround(6).strips(), 6);
        assert_eq!(MixSource { chosen_channels: Some(4), ..surround(0) }.strips(), 4);
        assert_eq!(MixSource { channels: 2, ..app("a") }.strips(), 1);
        assert_eq!(MixSource { stereo_pair: Some(9), ..surround(6) }.stereo_pair_start(), Some(4));
    }

    #[test]
    fn channels_lanes_and_names() {
        let m = mix("5.1", vec![surround(6)]);
        assert_eq!((m.channels(true), m.lanes(true)), (6, 3));
        assert_eq!((m.channels(false), m.lanes(false)), (2, 1));
        let per = InputMix { chains_per_channel: true, ..m.clone() };
        assert_eq!(per.lanes(true), 6);
        let mut s = surround(6);
        s.set_strip_target(1, 9);
        assert_eq!(mix("x", vec![s]).channels(true), 10);
        assert_eq!(channel_name(3, 6), "LFE");
        assert_eq!(channel_name(5, 4), "6");
        assert_eq!(place(3, true), (3, 1));
        assert_eq!(place(3, false), (1, 1));
        let f = m.facts(true);
        assert_eq!(f.places[5], [2, 1]);
        let mut into = m.clone();
        let other = Uuid::new_v4();
        into.set_target(3, 3, other, 6, true);
        into.set_playing(1, true);
        let f = into.facts(true);
        assert_eq!(f.targets[&key_of(other)][3], vec![3]);
        assert_eq!(f.routes_into[&key_of(other)], 0);
        assert_eq!((f.output_pairs.clone(), f.pair_routes["1"]), (vec![1], route_bit::STRAIGHT));
        assert_eq!(f.channel_names[2], "C");
    }

    #[test]
    fn strip_levels_and_mutes() {
        let mut s = surround(6);
        s.set_strip_gain_db(2, -6.0);
        assert_eq!(s.strip_gains, vec![0.0, 0.0, -6.0]);
        s.links_strip_faders = true;
        s.set_strip_gain_db(0, -3.0);
        assert_eq!(s.strip_gains, vec![-3.0; 6]);
        s.toggle_strip_mute(1);
        assert_eq!(s.strip_gain(1), 0.0);
        s.links_strip_mutes = true;
        s.toggle_strip_mute(0);
        assert_eq!(s.muted_strips.len(), 6);
        assert_eq!(s.facts().strip_gains, vec![0.0; 6]);
        assert_eq!(s.strip_key(2), "app:mpv/3");
    }

    #[test]
    fn into_other_mixes_by_channel() {
        let target = Uuid::new_v4();
        let mut m = mix("5.1", vec![surround(6)]);
        m.set_routes_into(target, route_bit::STRAIGHT);
        assert_eq!(m.targets(0, target, 6), vec![0]);
        m.link_channels(target, 6, true);
        assert_eq!(m.targets(4, target, 6), vec![4]);
        m.set_target(1, 4, target, 6, true);
        assert_eq!(m.targets(4, target, 6), vec![1, 4]);
        m.set_routes_into(target, 0);
        assert!(m.into_mixes.contains(&target), "channels beyond two still play there");
        assert_eq!(m.targets(0, target, 6), Vec::<usize>::new());
        m.set_target(0, 0, target, 6, true);
        assert_eq!(m.routes_into(target), route_bit::LEFT_TO_LEFT);
        let mut n = mix("n", vec![]);
        n.set_target(0, 0, target, 2, true);
        n.set_target(0, 0, target, 2, false);
        assert!(n.into_mixes.is_empty());
    }

    #[test]
    fn output_pairs_set_and_left() {
        let mut m = mix("m", vec![]);
        m.set_output_pairs(&[0, 2]);
        assert_eq!(m.output_pairs(), vec![0, 2]);
        assert_eq!(m.routes_on_pair(2), route_bit::STRAIGHT);
        m.set_output_pairs(&[2]);
        assert_eq!(m.outputs, vec![vec![4], vec![5]]);
    }

    #[test]
    fn engine_plan_of_a_surround_mix() {
        let a = Uuid::new_v4();
        let mut main = InputMix { id: a, ..mix("Main", vec![app("music")]) };
        main.set_playing(0, true);
        let mut wide = mix("5.1", vec![surround(6)]);
        wide.set_output_pairs(&[1]);
        wide.set_routes_into(a, route_bit::STRAIGHT);
        let plan = engine_plan(&[main.clone(), wide.clone()], true);
        assert_eq!(plan.sources.len(), 7);
        assert_eq!(plan.lanes, vec![vec![0], vec![1, 2, 3]]);
        assert_eq!(plan.order, vec![1, 2, 3, 0]);
        let first = plan.mixes.iter().find(|m| m.index == 1).unwrap();
        assert_eq!(first.sources.len(), 2);
        assert_eq!(first.outputs[0][0], 1 << 2);
        assert_eq!(first.into[0][0], 1 << 0);
        assert_eq!(first.into[1][0], 1 << 1);
        let lfe = plan.mixes.iter().find(|m| m.index == 2).unwrap();
        assert_eq!(lfe.sources.iter().map(|s| s.source).collect::<Vec<_>>(), vec![3, 4]);
        // As stereo: mixed down, the LFE left out.
        let down = engine_plan(&[InputMix { stereo: true, ..wide }], true);
        assert_eq!(down.mixes.len(), 1);
        assert_eq!(down.mixes[0].sources.len(), 5);
    }

    #[test]
    fn a_stereo_source_upmixed() {
        let source = MixSource { upmix: true, ..app("vlc") };
        assert_eq!(source.strips(), 4);
        let wide = mix("4.0", vec![source.clone()]);
        assert_eq!(wide.channels(true), 4);
        assert_eq!(channel_name(3, 4), "LFE");
        let plan = engine_plan(&[wide.clone()], true);
        assert_eq!(plan.sources.iter().map(|s| (s.channel, s.upmix)).collect::<Vec<_>>(), (0..4).map(|k| (Some(k), true)).collect::<Vec<_>>());
        assert_eq!(plan.lanes, vec![vec![0, 1]]);
        // In a stereo mix: L, R and the LFE on both (the center is in L and R).
        let stereo = engine_plan(&[InputMix { stereo: true, ..wide }], true);
        let gains: Vec<_> = stereo.mixes[0].sources.iter().map(|s| (s.source, s.left, s.right)).collect();
        assert_eq!(gains, vec![(0, 1.0, 0.0), (1, 0.0, 1.0), (3, 1.0, 1.0)]);
    }

    #[test]
    fn a_surround_source_into_stereo_in_a_wide_mix() {
        let source = MixSource { into_stereo: true, ..surround(6) };
        let wide = mix("5.1", vec![source]);
        assert_eq!(wide.channels(true), 2);
        let plan = engine_plan(&[wide], true);
        assert_eq!(plan.mixes.len(), 1);
        // Mixed down (the LFE left out), as in a stereo mix.
        assert_eq!(plan.mixes[0].sources.len(), 5);
    }


    #[test]
    fn levels_alone_from_a_flat_list() {
        let mut mixes = vec![mix("a", vec![app("x")])];
        let levels = [-6.0, 0.0, 1.0, 0.5, 1.0, -3.0, -1.0, 1.0, 0.0, 2.0, -1.5, -2.0, 1.0, 1.0];
        take_levels(&mut mixes, &levels).unwrap();
        assert_eq!((mixes[0].volume_db, mixes[0].solo, mixes[0].pan), (-6.0, true, 0.5));
        let s = &mixes[0].sources[0];
        assert_eq!((s.gain_db, s.pan, s.muted, s.strip_gains.clone(), s.muted_strips.clone()), (-3.0, -1.0, true, vec![-1.5, -2.0], vec![1]));
        assert!(take_levels(&mut mixes, &levels[..5]).is_none(), "too short");
        assert!(take_levels(&mut mixes, &[0.0, 0.0, 0.0, 0.0, 2.0]).is_none(), "other sources");
        assert_eq!(mixes[0].volume_db, -6.0, "left as it was");
    }
    #[test]
    fn facts_ride_along_in_the_json() {
        let v = with_facts(&mix("5.1", vec![surround(6)]), true);
        assert_eq!(v["facts"]["channels"], 6);
        assert_eq!(v["sources"][0]["facts"]["strips"], 6);
        let back: InputMix = serde_json::from_value(v).unwrap();
        assert!(back.extra.contains_key("facts"), "the app strips them itself");
    }

    #[test]
    fn gains_pan_and_solo() {
        let mut s = app("a");
        s.gain_db = -6.0;
        s.pan = 0.5;
        let (l, r) = s.channel_gains();
        assert!((l - 10f32.powf(-6.0 / 20.0) * 0.5).abs() < 1e-6 && (r - 10f32.powf(-6.0 / 20.0)).abs() < 1e-6);
        assert_eq!(s.channel_gains_soloed(true), (0.0, 0.0));
        s.solo = true;
        assert_eq!(s.channel_gains_soloed(true), s.channel_gains());
        s.muted = true;
        assert_eq!(s.channel_gains(), (0.0, 0.0));
        let mut m = InputMix::new("m");
        m.volume_db = 40.0; // clamped to +12 dB
        assert!((m.gain() - 10f32.powf(12.0 / 20.0)).abs() < 1e-4);
        assert_eq!(m.gain_soloed(true), 0.0);
        assert_eq!(balance_gains(-1.0), (1.0, 0.0));
    }

    #[test]
    fn routes_and_masks() {
        let mut m = InputMix::new("m");
        m.set_playing(1, true);
        m.set_playing(0, true);
        assert_eq!(m.output_pairs(), vec![0, 1]);
        assert_eq!(m.routes_on_pair(0), route_bit::STRAIGHT);
        m.set_routes(route_bit::SWAPPED, 1);
        assert_eq!(m.routes_on_pair(1), route_bit::SWAPPED);
        assert_eq!(m.outputs, vec![vec![0, 3], vec![1, 2]]);
        assert_eq!(m.output_mask(0), 0b1001);
        m.set_routes(0, 0);
        assert_eq!(m.output_pairs(), vec![1]);
        m.set_playing(1, false);
        assert_eq!(m.routes_on_pair(1), 0);
    }

    #[test]
    fn a_source_is_added_once_and_limited() {
        let mut m = InputMix::new("m");
        assert!(m.add(app("a")));
        assert!(!m.add(app("a")));
        for i in 0..40 {
            m.add(app(&format!("x{i}")));
        }
        assert_eq!(m.sources.len(), MAX_SOURCES);
    }

    #[test]
    fn sources_move_and_mixes_are_ordered() {
        let (a, b) = (mix("A", vec![app("x"), app("y")]), mix("B", vec![app("y")]));
        let moved = moving_source(&[a.clone(), b.clone()], a.sources[0].id, a.id, b.id);
        assert_eq!(moved[0].sources.len(), 1);
        assert_eq!(moved[1].sources.len(), 2);
        // into a mix that has it already: only taken out
        let again = moving_source(&[a.clone(), b.clone()], a.sources[1].id, a.id, b.id);
        assert_eq!((again[0].sources.len(), again[1].sources.len()), (1, 1));
        assert_eq!(order_moving_by(&[a.clone(), b.clone()], a.id, 1), Some(vec![b.id, a.id]));
        assert_eq!(order_moving_by(&[a.clone(), b.clone()], a.id, -1), None);
        assert_eq!(order_moving_before(&[a.clone(), b.clone()], b.id, Some(a.id)), Some(vec![b.id, a.id]));
        assert_eq!(order_moving_before(&[a.clone(), b.clone()], a.id, None), Some(vec![b.id, a.id]));
        assert_eq!(ordered(&[a.clone(), b.clone()], &[b.id]).len(), 1);
    }

    #[test]
    fn linked_faders_follow() {
        let (mut x, mut y) = (app("x"), app("x"));
        x.linked_gain = true;
        y.linked_gain = true;
        let (a, b) = (mix("A", vec![x.clone()]), mix("B", vec![y.clone()]));
        x.gain_db = -9.0;
        let followed = following_linked_gain(&[a.clone(), b.clone()], &x, a.id);
        assert_eq!(followed[1].sources[0].gain_db, -9.0);
        assert_eq!(linked_gain(&[a.clone(), b], "app:x", x.id), Some(0.0));
    }

    #[test]
    fn what_the_engine_runs() {
        let mut shared = app("com.a");
        shared.chain = Some("app:com.a#1".into());
        let device = MixSource::new(SourceKind::Device { uid: "u".into(), name: "D".into() });
        let input = MixSource::new(SourceKind::Input { channel: 0 });
        let mixes = vec![mix("A", vec![app("com.a"), input.clone(), device.clone()]), mix("B", vec![shared, app("com.a"), app("com.b")])];
        let sources = engine_sources(&mixes);
        // com.a's shared chain once, its own chain once, the input, the device, com.b
        assert_eq!(sources.len(), 5);
        assert_eq!(captures(&mixes), vec!["app:com.a", "device:u", "app:com.b"]);
        assert_eq!(captured_apps(&mixes), vec!["com.a", "com.b"]);
        assert!(process_belongs_to("com.google.Chrome.helper.renderer", "com.google.Chrome"));
        assert!(!process_belongs_to("com.google.Chromecast", "com.google.Chrome"));
    }

    #[test]
    fn routing_after_a_mix_is_removed() {
        let routes = [1u8, ChannelSource::Mix { mix: 0, right: false }.raw(), ChannelSource::Mix { mix: 1, right: true }.raw(), ChannelSource::Mix { mix: 2, right: false }.raw()];
        let after = removing_mix(&routes, 1);
        assert_eq!(after[0], 1);
        assert_eq!(after[1], routes[1]);
        assert_eq!(after[2], 0);
        assert_eq!(after[3], ChannelSource::Mix { mix: 1, right: false }.raw());
    }

    #[test]
    fn mixes_as_the_app_writes_them_decode() {
        let text = r#"{"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F11","name":"A","volumeDB":-3,"outputPairs":[0],"sources":[{"kind":{"app":{"bundleID":"x","name":"X"}},"gainDB":-6},{"kind":{"others":{}}}]}"#;
        let mix: InputMix = crate::json::from_str(text).unwrap();
        assert_eq!(mix.sources[0].kind.key(), "app:x");
        assert_eq!(mix.sources[1].kind.key(), "others");
        assert!(mix.sources[0].kind.is_stereo() && !SourceKind::Input { channel: 0 }.is_stereo());
        assert_eq!(limited(vec![mix.clone(); 20]).len(), MAX_MIXES);
    }
}
