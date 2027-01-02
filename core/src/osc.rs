//! OSC: the wire format (messages and bundles over UDP), and REAPER's pattern config files
//! (`.ReaperOSC`), which say which OSC addresses do what – MasterChain reads them the way REAPER
//! does, so controller layouts made for REAPER (TouchOSC, Open Stage Control …) work with it, and
//! a custom `.ReaperOSC` can be used as it is.
//!
//! Pattern config: each line is an action in capitals followed by patterns; a pattern starts with
//! its argument type – `n` normalized (0…1, a fader's position), `f` raw number, `i` integer,
//! `b` binary (0/1), `t` trigger/toggle, `r` rotary, `s` string – and may contain `@`, the
//! action's target (a track, an effect, a parameter: 1-based).

use std::collections::BTreeMap;

// ---- Wire format -------------------------------------------------------------------------

/// An argument of an OSC message.
#[derive(Clone, Debug, PartialEq)]
pub enum Arg {
    Int(i32),
    Float(f32),
    Str(String),
    Blob(Vec<u8>),
    True,
    False,
    Double(f64),
    Long(i64),
}

impl Arg {
    /// As a number (booleans 0/1), if it is one.
    pub fn number(&self) -> Option<f64> {
        match self {
            Arg::Int(v) => Some(f64::from(*v)),
            Arg::Float(v) => Some(f64::from(*v)),
            Arg::Double(v) => Some(*v),
            Arg::Long(v) => Some(*v as f64),
            Arg::True => Some(1.0),
            Arg::False => Some(0.0),
            Arg::Str(s) => s.trim().parse().ok(),
            Arg::Blob(_) => None,
        }
    }

    pub fn text(&self) -> Option<String> {
        match self {
            Arg::Str(s) => Some(s.clone()),
            other => other.number().map(|n| n.to_string()),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Message {
    pub address: String,
    pub args: Vec<Arg>,
}

impl Message {
    pub fn new(address: impl Into<String>, args: Vec<Arg>) -> Self {
        Self { address: address.into(), args }
    }
}

fn pad(out: &mut Vec<u8>) {
    while !out.len().is_multiple_of(4) {
        out.push(0);
    }
}

fn put_str(out: &mut Vec<u8>, s: &str) {
    out.extend_from_slice(s.as_bytes());
    out.push(0);
    pad(out);
}

/// A message as an OSC packet.
pub fn encode(message: &Message) -> Vec<u8> {
    let mut out = Vec::new();
    put_str(&mut out, &message.address);
    let mut tags = String::from(",");
    for arg in &message.args {
        tags.push(match arg {
            Arg::Int(_) => 'i',
            Arg::Float(_) => 'f',
            Arg::Str(_) => 's',
            Arg::Blob(_) => 'b',
            Arg::True => 'T',
            Arg::False => 'F',
            Arg::Double(_) => 'd',
            Arg::Long(_) => 'h',
        });
    }
    put_str(&mut out, &tags);
    for arg in &message.args {
        match arg {
            Arg::Int(v) => out.extend_from_slice(&v.to_be_bytes()),
            Arg::Float(v) => out.extend_from_slice(&v.to_be_bytes()),
            Arg::Double(v) => out.extend_from_slice(&v.to_be_bytes()),
            Arg::Long(v) => out.extend_from_slice(&v.to_be_bytes()),
            Arg::Str(s) => put_str(&mut out, s),
            Arg::Blob(b) => {
                out.extend_from_slice(&(b.len() as u32).to_be_bytes());
                out.extend_from_slice(b);
                pad(&mut out);
            }
            Arg::True | Arg::False => {}
        }
    }
    out
}

/// Several messages as one bundle (time tag: immediately).
pub fn encode_bundle(messages: &[Message]) -> Vec<u8> {
    let mut out = Vec::new();
    put_str(&mut out, "#bundle");
    out.extend_from_slice(&1u64.to_be_bytes());
    for m in messages {
        let packet = encode(m);
        out.extend_from_slice(&(packet.len() as u32).to_be_bytes());
        out.extend_from_slice(&packet);
    }
    out
}

struct Reader<'a> {
    data: &'a [u8],
    at: usize,
}

impl Reader<'_> {
    fn take(&mut self, n: usize) -> Option<&[u8]> {
        let slice = self.data.get(self.at..self.at + n)?;
        self.at += n;
        Some(slice)
    }

    fn string(&mut self) -> Option<String> {
        let rest = self.data.get(self.at..)?;
        let end = rest.iter().position(|&b| b == 0)?;
        let text = String::from_utf8_lossy(&rest[..end]).into_owned();
        self.at += (end + 4) & !3;
        Some(text)
    }

    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_be_bytes(self.take(4)?.try_into().ok()?))
    }

    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_be_bytes(self.take(8)?.try_into().ok()?))
    }
}

/// The messages in an OSC packet (a message, or a bundle of them, nested bundles too); empty
/// if it isn't one.
pub fn decode(packet: &[u8]) -> Vec<Message> {
    let mut out = Vec::new();
    decode_into(packet, &mut out, 0);
    out
}

fn decode_into(packet: &[u8], out: &mut Vec<Message>, depth: usize) {
    if depth > 8 {
        return;
    }
    let mut r = Reader { data: packet, at: 0 };
    let Some(address) = r.string() else { return };
    if address == "#bundle" {
        if r.u64().is_none() {
            return;
        }
        while let Some(size) = r.u32() {
            let Some(element) = r.take(size as usize) else { return };
            decode_into(element, out, depth + 1);
        }
        return;
    }
    if !address.starts_with('/') {
        return;
    }
    let tags = if r.at < packet.len() { r.string().unwrap_or_default() } else { String::new() };
    let mut args = Vec::new();
    for tag in tags.chars().skip_while(|c| *c == ',') {
        let arg = match tag {
            'i' => r.u32().map(|v| Arg::Int(v as i32)),
            'f' => r.u32().map(|v| Arg::Float(f32::from_bits(v))),
            'd' => r.u64().map(|v| Arg::Double(f64::from_bits(v))),
            'h' => r.u64().map(|v| Arg::Long(v as i64)),
            's' | 'S' => r.string().map(Arg::Str),
            'b' => r.u32().and_then(|n| {
                let bytes = r.take(n as usize)?.to_vec();
                r.at = (r.at + 3) & !3;
                Some(Arg::Blob(bytes))
            }),
            'T' => Some(Arg::True),
            'F' => Some(Arg::False),
            'N' | 'I' => continue,
            _ => None,
        };
        match arg {
            Some(a) => args.push(a),
            None => break,
        }
    }
    out.push(Message { address, args });
}

// ---- Pattern config (.ReaperOSC) ---------------------------------------------------------

/// A name as an address part: spaces as `_`, slashes as `-` (the app matches names that way,
/// ignoring case).
pub fn address_name(name: &str) -> String {
    name.trim().replace(' ', "_").replace('/', "-")
}

/// One pattern of an action: its argument type and its address parts (`@`: a target by number,
/// `$`: one by name – any part that isn't a number).
#[derive(Clone, Debug, PartialEq)]
pub struct Pattern {
    pub kind: char,
    pub parts: Vec<String>,
}

impl Pattern {
    fn parse(text: &str) -> Option<Self> {
        let mut chars = text.chars();
        let kind = chars.next()?;
        let path: String = chars.collect();
        if !"nfibtrs".contains(kind) || !path.starts_with('/') {
            return None;
        }
        Some(Self { kind, parts: path.split('/').skip(1).map(str::to_string).collect() })
    }

    /// The targets (`@`) if an address matches, 1-based; for several targets at once
    /// (`/track/1,2,5/mute`) the first of each.
    pub fn matches(&self, address: &str) -> Option<Vec<u32>> {
        self.matches_named(address).map(|(targets, _)| targets)
    }

    /// The targets by number (`@`) and by name (`$`) if an address matches.
    pub fn matches_named(&self, address: &str) -> Option<(Vec<u32>, Vec<String>)> {
        let parts: Vec<&str> = address.split('/').skip(1).collect();
        if parts.len() != self.parts.len() {
            return None;
        }
        let mut targets = Vec::new();
        let mut names = Vec::new();
        for (want, got) in self.parts.iter().zip(&parts) {
            if want == "@" {
                targets.push(got.split(',').next()?.parse().ok()?);
            } else if want == "$" {
                if got.is_empty() || got.chars().all(|c| c.is_ascii_digit() || c == ',') {
                    return None;
                }
                names.push(got.to_string());
            } else if want != got {
                return None;
            }
        }
        Some((targets, names))
    }

    /// The address for targets.
    pub fn address(&self, targets: &[u32]) -> String {
        self.address_named(targets, &[])
    }

    /// The address for targets by number and by name (spaces as `_`, slashes as `-`).
    pub fn address_named(&self, targets: &[u32], names: &[String]) -> String {
        let mut next = targets.iter();
        let mut next_name = names.iter();
        let parts: Vec<String> = self
            .parts
            .iter()
            .map(|p| match p.as_str() {
                "@" => next.next().map_or("1".into(), u32::to_string),
                "$" => next_name.next().map_or(String::new(), |n| address_name(n)),
                _ => p.clone(),
            })
            .collect();
        format!("/{}", parts.join("/"))
    }

    pub fn targets(&self) -> usize {
        self.parts.iter().filter(|p| *p == "@").count()
    }

    pub fn names(&self) -> usize {
        self.parts.iter().filter(|p| *p == "$").count()
    }
}

/// A pattern config: actions and their patterns, and the device settings.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Config {
    pub actions: BTreeMap<String, Vec<Pattern>>,
    pub settings: BTreeMap<String, String>,
}

impl Config {
    /// Reads a pattern config (`.ReaperOSC`). Lines it doesn't understand are skipped, as REAPER
    /// does.
    pub fn parse(text: &str) -> Self {
        let mut config = Config::default();
        for line in text.lines() {
            let line = line.split('#').next().unwrap_or("").trim();
            let mut words = line.split_whitespace();
            let Some(action) = words.next() else { continue };
            let rest: Vec<&str> = words.collect();
            if action.starts_with("DEVICE_") || action.starts_with("REAPER_") {
                if let Some(value) = rest.first() {
                    config.settings.insert(action.into(), value.to_string());
                }
                continue;
            }
            let patterns = config.actions.entry(action.into()).or_default();
            patterns.extend(rest.iter().filter_map(|p| Pattern::parse(p)));
        }
        config
    }

    /// MasterChain's default: REAPER's default patterns for what MasterChain has (tracks,
    /// master, effects), and MasterChain's own (`MC_…`: output pairs, scenes, chains).
    pub fn default_config() -> Self {
        Self::parse(DEFAULT_CONFIG)
    }

    /// A user's config with MasterChain's own actions added where it has none of them.
    pub fn with_masterchain_actions(mut self) -> Self {
        for (action, patterns) in Self::default_config().actions {
            if action.starts_with("MC_") {
                self.actions.entry(action).or_insert(patterns);
            }
        }
        self
    }

    /// The action and pattern an address belongs to, with its targets.
    pub fn find(&self, address: &str) -> Option<(&str, &Pattern, Vec<u32>)> {
        self.find_named(address).map(|(a, p, t, _)| (a, p, t))
    }

    /// The action and pattern an address belongs to, with its targets by number and by name.
    pub fn find_named(&self, address: &str) -> Option<(&str, &Pattern, Vec<u32>, Vec<String>)> {
        self.actions.iter().find_map(|(action, patterns)| {
            patterns.iter().find_map(|p| p.matches_named(address).map(|(t, n)| (action.as_str(), p, t, n)))
        })
    }

    /// The patterns of an action with a given number of targets (and none by name).
    pub fn patterns(&self, action: &str, targets: usize) -> impl Iterator<Item = &Pattern> {
        self.patterns_named(action, targets, 0)
    }

    /// The patterns of an action with so many targets by number and by name.
    pub fn patterns_named(&self, action: &str, targets: usize, names: usize) -> impl Iterator<Item = &Pattern> {
        self.actions.get(action).into_iter().flatten().filter(move |p| p.targets() == targets && p.names() == names)
    }
}

/// MasterChain's default pattern config, in REAPER's format. The REAPER actions use REAPER's own
/// default addresses.
pub const DEFAULT_CONFIG: &str = "\
# MasterChain's OSC pattern config, in REAPER's .ReaperOSC format: the REAPER actions with
# REAPER's default addresses, MasterChain's own actions (MC_…) after them.
# Tracks are numbered as MasterChain's mixer lists them: each mix, then its sources. The master
# is outputs 1/2.
# Feedback goes to every track (MasterChain: Settings → Remote control → OSC → Feedback for
# tracks); a DEVICE_TRACK_COUNT line here would limit it.
DEVICE_FX_COUNT 8
DEVICE_FX_PARAM_COUNT 16
DEVICE_ROTARY_CENTER 0

MASTER_VOLUME n/master/volume s/master/volume/str
MASTER_PAN n/master/pan s/master/pan/str
MASTER_VU n/master/vu
MASTER_VU_L n/master/vu/L
MASTER_VU_R n/master/vu/R

TRACK_NAME s/track/@/name
TRACK_NUMBER s/track/@/number/str
TRACK_MUTE b/track/@/mute t/track/@/mute/toggle
TRACK_SOLO b/track/@/solo t/track/@/solo/toggle
TRACK_VU n/track/@/vu
TRACK_VU_L n/track/@/vu/L
TRACK_VU_R n/track/@/vu/R
TRACK_VOLUME n/track/@/volume
TRACK_VOLUME s/track/@/volume/str
TRACK_VOLUME f/track/@/volume/db
TRACK_PAN n/track/@/pan s/track/@/pan/str

FX_NAME s/track/@/fx/@/name
FX_NUMBER s/track/@/fx/@/number/str
FX_BYPASS b/track/@/fx/@/bypass
FX_OPEN_UI b/track/@/fx/@/openui
FX_PRESET s/track/@/fx/@/preset
FX_PREV_PRESET t/track/@/fx/@/preset-
FX_NEXT_PRESET t/track/@/fx/@/preset+
FX_WETDRY n/track/@/fx/@/wetdry
FX_WETDRY s/track/@/fx/@/wetdry/str
FX_PARAM_VALUE n/track/@/fx/@/fxparam/@/value
FX_PARAM_VALUE s/track/@/fx/@/fxparam/@/value/str
FX_PARAM_NAME s/track/@/fx/@/fxparam/@/name

MC_OUTPUT_NAME s/masterchain/output/@/name
MC_OUTPUT_VOLUME n/masterchain/output/@/volume
MC_OUTPUT_VOLUME s/masterchain/output/@/volume/str
MC_OUTPUT_MUTE b/masterchain/output/@/mute t/masterchain/output/@/mute/toggle
MC_OUTPUT_VU n/masterchain/output/@/vu
MC_OUTPUT_VU_L n/masterchain/output/@/vu/L
MC_OUTPUT_VU_R n/masterchain/output/@/vu/R
MC_OUTPUT_FX_NAME s/masterchain/output/@/fx/@/name
MC_OUTPUT_FX_BYPASS b/masterchain/output/@/fx/@/bypass
MC_OUTPUT_FX_WETDRY n/masterchain/output/@/fx/@/wetdry
MC_OUTPUT_FX_PARAM_VALUE n/masterchain/output/@/fx/@/fxparam/@/value
MC_OUTPUT_CHAIN_BYPASS b/masterchain/output/@/bypass t/masterchain/output/@/bypass/toggle
MC_OUTPUT_CHAIN s/masterchain/output/@/chain
MC_SCENE s/masterchain/scene
MC_REFRESH t/masterchain/refresh
MC_OVERLAY s/masterchain/overlay
MC_VOLUME_KEYS_VOLUME n/masterchain/volumekeys/volume
MC_VOLUME_KEYS_MUTE b/masterchain/volumekeys/mute t/masterchain/volumekeys/mute/toggle
MC_VOLUME_KEYS_NAME s/masterchain/volumekeys/name
MC_VOLUME_KEYS_COLOR s/masterchain/volumekeys/color
TRACK_COLOR s/masterchain/track/@/color
MC_OUTPUT_COLOR s/masterchain/output/@/color
MC_SAFETY_MUTE b/masterchain/mute t/masterchain/mute/toggle
MC_MUTE_GROUP b/masterchain/group/@/mute t/masterchain/group/@/mute/toggle

# Mixes and their sources of their own, besides the tracks: by number (the mixer's order; a
# source by its place in its mix) or by name (spaces as _, any case).
MC_MIX_NAME s/masterchain/mix/@/name
MC_MIX_COLOR s/masterchain/mix/@/color
MC_MIX_VOLUME n/masterchain/mix/@/volume f/masterchain/mix/@/volume/db s/masterchain/mix/@/volume/str
MC_MIX_VOLUME n/masterchain/mix/$/volume f/masterchain/mix/$/volume/db
MC_MIX_PAN n/masterchain/mix/@/pan n/masterchain/mix/$/pan
MC_MIX_MUTE b/masterchain/mix/@/mute t/masterchain/mix/@/mute/toggle b/masterchain/mix/$/mute t/masterchain/mix/$/mute/toggle
MC_MIX_SOLO b/masterchain/mix/@/solo t/masterchain/mix/@/solo/toggle b/masterchain/mix/$/solo t/masterchain/mix/$/solo/toggle
MC_MIX_VU n/masterchain/mix/@/vu n/masterchain/mix/$/vu
MC_MIX_VU_L n/masterchain/mix/@/vu/L
MC_MIX_VU_R n/masterchain/mix/@/vu/R
MC_MIX_FX_NAME s/masterchain/mix/@/fx/@/name
MC_MIX_FX_BYPASS b/masterchain/mix/@/fx/@/bypass b/masterchain/mix/$/fx/@/bypass
MC_MIX_FX_WETDRY n/masterchain/mix/@/fx/@/wetdry
MC_MIX_FX_PARAM_VALUE n/masterchain/mix/@/fx/@/fxparam/@/value
MC_SOURCE_NAME s/masterchain/mix/@/source/@/name
MC_SOURCE_COLOR s/masterchain/mix/@/source/@/color
MC_SOURCE_VOLUME n/masterchain/mix/@/source/@/volume f/masterchain/mix/@/source/@/volume/db s/masterchain/mix/@/source/@/volume/str
MC_SOURCE_VOLUME n/masterchain/mix/$/source/$/volume f/masterchain/mix/$/source/$/volume/db
MC_SOURCE_PAN n/masterchain/mix/@/source/@/pan n/masterchain/mix/$/source/$/pan
MC_SOURCE_MUTE b/masterchain/mix/@/source/@/mute t/masterchain/mix/@/source/@/mute/toggle b/masterchain/mix/$/source/$/mute t/masterchain/mix/$/source/$/mute/toggle
MC_SOURCE_SOLO b/masterchain/mix/@/source/@/solo t/masterchain/mix/@/source/@/solo/toggle b/masterchain/mix/$/source/$/solo t/masterchain/mix/$/source/$/solo/toggle
MC_SOURCE_VU n/masterchain/mix/@/source/@/vu n/masterchain/mix/$/source/$/vu
MC_SOURCE_VU_L n/masterchain/mix/@/source/@/vu/L
MC_SOURCE_VU_R n/masterchain/mix/@/source/@/vu/R
MC_SOURCE_FX_NAME s/masterchain/mix/@/source/@/fx/@/name
MC_SOURCE_FX_BYPASS b/masterchain/mix/@/source/@/fx/@/bypass
MC_SOURCE_FX_WETDRY n/masterchain/mix/@/source/@/fx/@/wetdry
MC_SOURCE_FX_PARAM_VALUE n/masterchain/mix/@/source/@/fx/@/fxparam/@/value
";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packets_round_trip() {
        let m = Message::new("/track/3/volume", vec![Arg::Float(0.5), Arg::Int(-2), Arg::Str("vox".into()), Arg::True, Arg::Blob(vec![1, 2, 3])]);
        let bytes = encode(&m);
        assert_eq!(bytes.len() % 4, 0);
        assert_eq!(decode(&bytes), vec![m.clone()]);
        let bundle = encode_bundle(&[m.clone(), Message::new("/play", vec![])]);
        assert_eq!(decode(&bundle), vec![m, Message::new("/play", vec![])]);
        assert!(decode(b"garbage").is_empty());
        assert!(decode(&[]).is_empty());
    }

    #[test]
    fn reads_a_packet_from_another_implementation() {
        // "/track/1/mute" ",i" 1, as liblo sends it
        let mut p = b"/track/1/mute\0\0\0,i\0\0".to_vec();
        p.extend_from_slice(&1i32.to_be_bytes());
        assert_eq!(decode(&p), vec![Message::new("/track/1/mute", vec![Arg::Int(1)])]);
        // without a type tag string (old senders): no arguments
        assert_eq!(decode(b"/play\0\0\0"), vec![Message::new("/play", vec![])]);
    }

    #[test]
    fn reads_reaper_pattern_configs() {
        let config = Config::parse("DEVICE_TRACK_COUNT 16\n# comment\nTRACK_VOLUME n/track/volume n/track/@/volume\nTRACK_VOLUME f/track/@/volume/db\nNOT A PATTERN x/y\n");
        assert_eq!(config.settings["DEVICE_TRACK_COUNT"], "16");
        assert_eq!(config.actions["TRACK_VOLUME"].len(), 3);
        let (action, pattern, targets) = config.find("/track/3/volume").unwrap();
        assert_eq!((action, pattern.kind, targets), ("TRACK_VOLUME", 'n', vec![3]));
        assert_eq!(config.find("/track/2,4/volume/db").unwrap().2, vec![2]);
        assert!(config.find("/track/x/volume").is_none());
        assert_eq!(config.patterns("TRACK_VOLUME", 1).next().unwrap().address(&[7]), "/track/7/volume");
    }

    #[test]
    fn a_users_config_keeps_masterchains_own_actions() {
        let config = Config::parse("TRACK_MUTE b/strip/@/mute").with_masterchain_actions();
        assert!(config.find("/strip/2/mute").is_some());
        assert!(config.find("/track/2/mute").is_none());
        assert!(config.find("/masterchain/scene").is_some());
        let default = Config::default_config();
        assert_eq!(default.find("/track/1/fx/2/fxparam/3/value").unwrap().2, vec![1, 2, 3]);
    }
}
