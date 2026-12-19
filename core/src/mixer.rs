//! The input mixer: mixes of sources (applications, inputs, devices) with their levels, where they
//! play, and what the mixer does to them – the same for every system. The macOS app keeps these
//! as Swift values and asks for this where the rules are not trivial; REAPER's tracks are made
//! from them (`reaper.rs`).
//!
//! Gains and masks are as the engine takes them: linear gains per side, a bit per output pair.

use crate::routing::ChannelSource;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

/// The most sources per mix and mixes (as the engine runs them).
pub const MAX_SOURCES: usize = 32;
pub const MAX_MIXES: usize = 16;
/// The most engine sources (all mixes together, strips counted).
pub const MAX_ENGINE_SOURCES: usize = 64;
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

fn is_zero(n: &usize) -> bool {
    *n == 0
}

fn is_false(b: &bool) -> bool {
    !*b
}

/// A mix ID as a key (as Swift writes UUIDs).
fn key_of(id: Uuid) -> String {
    id.to_string().to_uppercase()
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
    /// How many channels it has (as its stream last had them; 0: not known yet, as its kind
    /// has: an input one, the others two).
    #[serde(default, skip_serializing_if = "is_zero")]
    pub channels: usize,
    /// The channels chosen for it (none: as its stream has them).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chosen_channels: Option<usize>,
    /// Per strip (channel): its level in dB after the source's (missing: 0).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub strip_gains: Vec<f64>,
    /// The muted strips.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub muted_strips: Vec<usize>,
    /// Its strips' faders as one group (moving one sets all to its level).
    #[serde(default, skip_serializing_if = "is_false")]
    pub links_strip_faders: bool,
    /// Its strips' mutes as one group.
    #[serde(default, skip_serializing_if = "is_false")]
    pub links_strip_mutes: bool,
    /// In a stereo mix: only its first two channels, else all mixed down.
    #[serde(default, skip_serializing_if = "is_false")]
    pub first_two_only: bool,
    /// How many of its channels played sound so far (the highest one's number).
    #[serde(default, skip_serializing_if = "is_zero")]
    pub played_channels: usize,
    /// Per strip: the channel of the mix it plays on (missing: its own number).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub strip_targets: Vec<usize>,
    /// What the app keeps that the core doesn't know: handed back as it came.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl MixSource {
    pub fn new(kind: SourceKind) -> Self {
        MixSource { id: Uuid::new_v4(), kind, gain_db: 0.0, pan: 0.0, muted: false, solo: false, chain: None, linked_gain: false,
            channels: 0, chosen_channels: None, strip_gains: vec![], muted_strips: vec![], links_strip_faders: false,
            links_strip_mutes: false, first_two_only: false, played_channels: 0, strip_targets: vec![], extra: Default::default() }
    }

    /// Strips shown of a source without a choice, unless more channels play.
    pub const SHOWN_STRIPS: usize = 6;
    /// The most channels taken of a source.
    pub const MAX_CHANNELS: usize = 16;

    /// Its strips: one per channel when it has more than two (each with a chain of its own,
    /// `strip_key`), else one. At most `SHOWN_STRIPS`, unless sound played on more channels.
    pub fn strips(&self) -> usize {
        let count = self.chosen_channels.unwrap_or(self.channels);
        if count <= 2 {
            return 1;
        }
        let shown = if self.chosen_channels.is_some() { Self::MAX_CHANNELS } else { Self::SHOWN_STRIPS.max(self.played_channels) };
        count.min(Self::MAX_CHANNELS).min(shown)
    }

    /// The chain key of one of its strips: the first runs through its chain, the others
    /// through their own ("…/2", "…/3").
    pub fn strip_key(&self, strip: usize) -> String {
        if strip == 0 { self.chain_key() } else { format!("{}/{}", self.chain_key(), strip + 1) }
    }

    /// A strip's level in dB.
    pub fn strip_gain_db(&self, strip: usize) -> f64 {
        self.strip_gains.get(strip).copied().unwrap_or(0.0)
    }

    /// Sets a strip's level in dB (linked faders: all strips).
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

    /// Mutes a strip or turns it on again (linked mutes: all strips with it).
    pub fn set_strip_muted(&mut self, strip: usize, mute: bool) {
        let affected: Vec<usize> = if self.links_strip_mutes { (0..(strip + 1).max(self.strips())).collect() } else { vec![strip] };
        self.muted_strips.retain(|s| !affected.contains(s));
        if mute {
            self.muted_strips.extend(affected);
            self.muted_strips.sort_unstable();
        }
    }

    /// A strip's linear gain (its level and mute; the source's own comes on top).
    pub fn strip_gain(&self, strip: usize) -> f32 {
        if self.muted_strips.contains(&strip) { 0.0 } else { gain_of(self.strip_gain_db(strip), GAIN_RANGE) }
    }

    /// The mix channel a strip plays on.
    pub fn strip_target(&self, strip: usize) -> usize {
        self.strip_targets.get(strip).copied().unwrap_or(strip)
    }

    /// Lets a strip play on a mix channel.
    pub fn set_strip_target(&mut self, strip: usize, channel: usize) {
        while self.strip_targets.len() <= strip {
            self.strip_targets.push(self.strip_targets.len());
        }
        self.strip_targets[strip] = channel;
    }

    /// A channel's share of left and right when its source of `count` channels is mixed down
    /// to stereo: L and R as they are, the center (5 channels or more) on both at -3 dB, the
    /// LFE (6 or more) left out, the others to their side at -3 dB.
    pub fn downmix_gains(channel: usize, count: usize) -> (f32, f32) {
        let half = 0.7071;
        match channel {
            0 => (1.0, 0.0),
            1 => (0.0, 1.0),
            2 if count >= 5 => (half, half),
            3 if count >= 6 => (0.0, 0.0),
            _ if channel % 2 == 0 => (half, 0.0),
            _ => (0.0, half),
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
    /// Into those mixes beyond its first two channels' four points: per mix ID, per channel of
    /// it (as text), the channels there it plays on.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub into_channels: BTreeMap<String, BTreeMap<String, Vec<usize>>>,
    /// Its chains work on each of its channels alone (else on each pair of them).
    #[serde(default, skip_serializing_if = "is_false")]
    pub chains_per_channel: bool,
    /// A stereo output: its multichannel sources come in as two channels, the mix stays at two.
    #[serde(default, skip_serializing_if = "is_false")]
    pub stereo: bool,
    /// What the app keeps that the core doesn't know: handed back as it came.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl InputMix {
    pub fn new(name: &str) -> Self {
        InputMix { id: Uuid::new_v4(), name: name.into(), sources: vec![], volume_db: 0.0, muted: false, solo: false, pan: 0.0, outputs: vec![], into_mixes: vec![], into_routes: BTreeMap::new(), into_channels: BTreeMap::new(), chains_per_channel: false, stereo: false, extra: Default::default() }
    }

    /// Its channels: as many as its widest source has, or the highest one a strip plays on
    /// (at least two; two when stereo).
    pub fn channels(&self) -> usize {
        if self.stereo {
            return 2;
        }
        self.sources
            .iter()
            .map(|s| {
                let n = s.strips();
                if n > 1 { n.max((0..n).map(|k| s.strip_target(k) + 1).max().unwrap_or(0)) } else { 2 }
            })
            .max()
            .unwrap_or(2)
            .max(2)
    }

    /// The engine runs it as stereo lanes: one per pair of its channels, or per channel.
    pub fn lanes(&self) -> usize {
        let c = self.channels();
        if self.chains_per_channel { c } else { c.div_ceil(2) }
    }

    /// Where one of its channels is in its lanes: (lane, side).
    pub fn place(channel: usize, per_channel: bool) -> (usize, usize) {
        (if per_channel { channel } else { channel / 2 }, channel % 2)
    }

    /// A channel's name in a mix of so many: the speakers of 5.1 and 7.1, L/R for stereo,
    /// numbers otherwise.
    pub fn channel_name(channel: usize, channels: usize) -> String {
        let names: &[&str] = match channels {
            2 => &["L", "R"],
            6 => &["L", "R", "C", "LFE", "Ls", "Rs"],
            8 => &["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"],
            _ => &[],
        };
        names.get(channel).map_or_else(|| (channel + 1).to_string(), |n| n.to_string())
    }

    /// The channels of another mix (of `count`) one of its channels plays on.
    pub fn targets(&self, channel: usize, target: Uuid, count: usize) -> Vec<usize> {
        if !self.into_mixes.contains(&target) {
            return vec![];
        }
        let bits = routes_into(self, target);
        let mut list: Vec<usize> = if channel < 2 {
            PAIR_POINTS.iter().filter(|p| bits & p.0 != 0 && p.1 == channel).map(|p| p.2 as usize).collect()
        } else {
            vec![]
        };
        if let Some(more) = self.into_channels.get(&key_of(target)).and_then(|m| m.get(&channel.to_string())) {
            list.extend(more);
        }
        list.retain(|t| *t < count);
        list
    }

    /// Lets one of its channels play on a channel of another mix (of `count`), or not.
    pub fn set_target(&mut self, to: usize, channel: usize, target: Uuid, count: usize, on: bool) {
        if channel < 2 && to < 2 {
            let point = PAIR_POINTS.iter().find(|p| p.1 == channel && p.2 as usize == to).map_or(0, |p| p.0);
            let bits = routes_into(self, target);
            return set_routes_into(self, target, if on { bits | point } else { bits & !point });
        }
        let key = key_of(target);
        if !self.into_mixes.contains(&target) {
            self.into_mixes.push(target);
            self.into_routes.insert(key.clone(), 0);
        }
        let mut list: Vec<usize> = self.targets(channel, target, count).into_iter().filter(|t| (channel >= 2 || *t >= 2) && *t != to).collect();
        if on {
            list.push(to);
            list.sort_unstable();
        }
        self.into_channels.entry(key).or_default().insert(channel.to_string(), list);
        if routes_into(self, target) == 0 {
            set_routes_into(self, target, 0);
        }
    }

    /// Into another mix (of `count` channels) with linked channels: its channels from 3 on onto
    /// the same ones there.
    pub fn link_channels(&mut self, target: Uuid, count: usize) {
        if !self.into_mixes.contains(&target) {
            return;
        }
        for channel in 2..self.channels().min(count).max(2) {
            self.into_channels.entry(key_of(target)).or_default().insert(channel.to_string(), vec![channel]);
        }
    }

    /// The key of its own chain (after its sources are summed).
    pub fn chain_key(&self) -> String {
        format!("mix:{}", self.id.to_string().to_uppercase())
    }

    /// The key of its post-fader chain (after its volume and balance).
    pub fn post_chain_key(&self) -> String {
        format!("mixpost:{}", self.id.to_string().to_uppercase())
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
    /// leave it too).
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

// MARK: What is saved, and what the engine runs

/// A source as the engine runs it: one source through one chain.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct EngineSource {
    pub kind: SourceKind,
    #[serde(rename = "chainKey")]
    pub chain_key: String,
    /// The channel of a strip (none: the whole source).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub channel: Option<usize>,
}

/// The sources of all mixes with their chains, each chain once, in order of first use: the engine
/// runs each once; its index here is its index in the engine.
pub fn engine_sources(mixes: &[InputMix]) -> Vec<EngineSource> {
    let mut seen = BTreeSet::new();
    mixes
        .iter()
        .flat_map(|m| &m.sources)
        .filter(|s| seen.insert(s.chain_key()))
        .flat_map(|s| {
            let n = s.strips();
            if n == 1 {
                vec![EngineSource { kind: s.kind.clone(), chain_key: s.chain_key(), channel: None }]
            } else {
                (0..n).map(|k| EngineSource { kind: s.kind.clone(), chain_key: s.strip_key(k), channel: Some(k) }).collect()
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

/// Where a mix's sides go in another mix (`route_bit`; none set: straight).
pub fn routes_into(mix: &InputMix, target: Uuid) -> i64 {
    if !mix.into_mixes.contains(&target) {
        return 0;
    }
    mix.into_routes.get(&target.to_string().to_uppercase()).or_else(|| mix.into_routes.get(&target.to_string())).copied().unwrap_or(route_bit::STRAIGHT)
}

/// Sets where a mix's sides go in another mix (0: not into it).
pub fn set_routes_into(mix: &mut InputMix, target: Uuid, bits: i64) {
    let key = target.to_string().to_uppercase();
    mix.into_routes.remove(&target.to_string());
    if bits == 0 && mix.into_channels.get(&key).is_some_and(|m| m.values().any(|l| !l.is_empty())) {
        // Channels beyond the first two still play there.
        mix.into_routes.insert(key, 0);
        return;
    }
    if bits == 0 {
        mix.into_mixes.retain(|m| *m != target);
        mix.into_routes.remove(&key);
        mix.into_channels.remove(&key);
        return;
    }
    if !mix.into_mixes.contains(&target) {
        mix.into_mixes.push(target);
    }
    if bits == route_bit::STRAIGHT {
        mix.into_routes.remove(&key);
    } else {
        mix.into_routes.insert(key, bits);
    }
}

/// Whether `from` playing into `to` would make a circle (`to` plays into `from`, directly or
/// through others).
pub fn would_loop(mixes: &[InputMix], from: Uuid, to: Uuid) -> bool {
    if from == to {
        return true;
    }
    let mut stack = vec![to];
    let mut seen = BTreeSet::new();
    while let Some(id) = stack.pop() {
        if !seen.insert(id) {
            continue;
        }
        let Some(mix) = mixes.iter().find(|m| m.id == id) else { continue };
        for next in &mix.into_mixes {
            if *next == from {
                return true;
            }
            stack.push(*next);
        }
    }
    false
}

/// The mixes' indices in an order where each comes after the ones playing into it.
pub fn nesting_order(mixes: &[InputMix]) -> Vec<usize> {
    let mut order = Vec::new();
    let mut placed = vec![false; mixes.len()];
    fn visit(i: usize, mixes: &[InputMix], placed: &mut Vec<bool>, order: &mut Vec<usize>, depth: usize) {
        if placed[i] || depth > mixes.len() {
            return;
        }
        // The mixes playing into it first.
        for (j, other) in mixes.iter().enumerate() {
            if other.into_mixes.contains(&mixes[i].id) {
                visit(j, mixes, placed, order, depth + 1);
            }
        }
        if !placed[i] {
            placed[i] = true;
            order.push(i);
        }
    }
    for i in 0..mixes.len() {
        visit(i, mixes, &mut placed, &mut order, 0);
    }
    order
}

/// A group of mixes (as the Mac's `MixerGroup`): a mute group (an extra mute button in each
/// member's strip, muting them all) or a fader link (their faders move together).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct MixerGroup {
    #[serde(default = "Uuid::new_v4")]
    pub id: Uuid,
    #[serde(default)]
    pub name: String,
    pub kind: GroupKind,
    #[serde(default)]
    pub members: Vec<Uuid>,
    /// A mute group's mute.
    #[serde(default)]
    pub muted: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GroupKind {
    Link,
    Mute,
}

impl MixerGroup {
    /// Short label for its button in the strips ("M1", …).
    pub fn short_name(&self) -> String {
        if self.name.chars().count() <= 3 {
            return self.name.clone();
        }
        let first: String = self.name.chars().take(1).collect();
        first + self.name.split(' ').next_back().unwrap_or("")
    }
}

/// The mixes whose faders move with this one's (itself not included).
pub fn linked_mixes(groups: &[MixerGroup], mix: Uuid) -> BTreeSet<Uuid> {
    groups.iter().filter(|g| g.kind == GroupKind::Link && g.members.contains(&mix)).flat_map(|g| g.members.iter().copied()).filter(|m| *m != mix).collect()
}

/// Whether one of its mute groups mutes the mix.
pub fn group_mutes(groups: &[MixerGroup], mix: Uuid) -> bool {
    groups.iter().any(|g| g.kind == GroupKind::Mute && g.muted && g.members.contains(&mix))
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

    #[test]
    fn multichannel_sources_have_strips_and_lanes() {
        let mut surround = app("org.videolan.vlc");
        surround.channels = 6;
        assert_eq!(surround.strips(), 6);
        assert_eq!(surround.strip_key(2), "app:org.videolan.vlc/3");
        let mut mix = mix("Movie", vec![surround.clone(), app("a")]);
        assert_eq!((mix.channels(), mix.lanes()), (6, 3));
        mix.chains_per_channel = true;
        assert_eq!(mix.lanes(), 6);
        mix.stereo = true;
        assert_eq!((mix.channels(), mix.lanes()), (2, 2));
        // Strips as engine sources, each with its channel.
        let sources = engine_sources(&[mix.clone()]);
        assert_eq!(sources.len(), 7);
        assert_eq!(sources[3].channel, Some(3));
        assert_eq!(InputMix::channel_name(3, 6), "LFE");
        assert_eq!(MixSource::downmix_gains(3, 6), (0.0, 0.0));
        // Linked faders and mutes.
        surround.links_strip_faders = true;
        surround.set_strip_gain_db(1, -6.0);
        assert_eq!(surround.strip_gains, vec![-6.0; 6]);
        surround.links_strip_mutes = true;
        surround.set_strip_muted(0, true);
        assert_eq!(surround.muted_strips.len(), 6);
        assert_eq!(surround.strip_gain(4), 0.0);
        // Saved as Swift writes it.
        let json = serde_json::to_value(&surround).unwrap();
        assert_eq!(json["linksStripFaders"], true);
        assert_eq!(json["channels"], 6);
    }

    #[test]
    fn channels_beyond_two_play_into_another_mix() {
        let target = mix("Bus", vec![]);
        let mut wide = app("x");
        wide.channels = 6;
        let mut from = mix("Wide", vec![wide]);
        from.set_target(4, 4, target.id, 6, true);
        assert!(from.into_mixes.contains(&target.id));
        assert_eq!(routes_into(&from, target.id), 0);
        assert_eq!(from.targets(4, target.id, 6), vec![4]);
        assert!(from.targets(0, target.id, 6).is_empty());
        from.set_target(0, 0, target.id, 6, true);
        assert_eq!(from.targets(0, target.id, 6), vec![0]);
        from.set_target(4, 4, target.id, 6, false);
        from.set_target(0, 0, target.id, 6, false);
        assert!(!from.into_mixes.contains(&target.id));
    }
}
