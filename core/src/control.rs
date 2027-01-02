//! Remote control: one command set, several ways in – OSC (with REAPER's addresses, see `osc`),
//! MIDI (controls learned onto those same addresses), and `masterchain://` URLs. Commands go to
//! the app as `Command`s; the app's state comes back as OSC/MIDI feedback (levels, names, mutes …
//! for motor faders, LEDs and displays).
//!
//! Tracks are numbered as the mixer lists them: each mix, then its sources. The master is outputs 1/2; outputs are numbered by pair.

use crate::osc::{Arg, Config, Message};
use crate::reaper::Mixer;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// What a command is about.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Target {
    /// A track, 1-based.
    Track(u32),
    /// Outputs 1/2.
    Master,
    /// An output pair, 1-based (1 = 1/2).
    Output(u32),
    /// Everything the volume keys change (output pairs and mixes ticked for them).
    VolumeKeys,
    /// A mix, 1-based in the mixer's order.
    Mix(u32),
    /// A source, 1-based in its mix.
    Source { mix: u32, source: u32 },
    /// A mix by its name (as in an address: spaces as `_`; any case).
    MixNamed(String),
    /// A source by its mix's name and its own.
    SourceNamed { mix: String, source: String },
}

/// A command from outside. `None` for on/off: toggle. Positions are 0…1 as the control in the
/// window shows them (a fader's position).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "command", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum Command {
    Volume { target: Target, #[serde(skip_serializing_if = "Option::is_none")] position: Option<f64>, #[serde(skip_serializing_if = "Option::is_none")] db: Option<f64> },
    /// -1 (left) … 1 (right).
    Pan { target: Target, pan: f64 },
    Mute { target: Target, on: Option<bool> },
    Solo { target: Target, on: Option<bool> },
    Rename { target: Target, name: String },
    /// Effects are 1-based.
    FxBypass { target: Target, fx: u32, bypassed: Option<bool> },
    FxWet { target: Target, fx: u32, wet: f64 },
    FxParam { target: Target, fx: u32, param: u32, position: f64 },
    FxPreset { target: Target, fx: u32, name: String },
    FxPresetStep { target: Target, fx: u32, step: i32 },
    FxWindow { target: Target, fx: u32, open: bool },
    ChainBypass { output: u32, on: Option<bool> },
    LoadChain { output: u32, name: String },
    Scene { name: String },
    SafetyMute { on: Option<bool> },
    /// A mute group, 1-based among the mute groups (as the mixer lists them).
    MuteGroup { group: u32, on: Option<bool> },
    /// Send all feedback again (a controller that just started and knows nothing yet).
    Refresh,
    /// Show a fader's volume overlay without moving it (a controller chose it): the fader as its
    /// volume address names it.
    Overlay { target: Target },
}

fn value(message: &Message) -> Option<f64> {
    message.args.first().and_then(Arg::number)
}

/// On/off from a binary (`b`) or toggle (`t`) pattern: toggle when a `t` comes without an
/// argument or with 1; a `t` with 0 (a button released) does nothing.
fn switch(kind: char, message: &Message) -> Option<Option<bool>> {
    let v = value(message);
    match kind {
        't' => match v {
            None => Some(None),
            Some(v) if v >= 0.5 => Some(None),
            _ => None,
        },
        _ => v.map(|v| Some(v >= 0.5)),
    }
}

/// The command an OSC message gives under a pattern config (`None`: none, or feedback-only).
pub fn command(config: &Config, message: &Message) -> Option<Command> {
    let (action, pattern, t, names) = config.find_named(&message.address)?;
    let kind = pattern.kind;
    let text = || message.args.first().and_then(Arg::text);
    // A mix's or source's own action: as a track's, on it (its targets after it as a track's
    // after the track: an effect, a parameter).
    let mut own: Option<Target> = None;
    let mut t = t;
    let owned_action;
    let action = if let Some((rest, source)) = action.strip_prefix("MC_MIX_").map(|r| (r, false)).or_else(|| action.strip_prefix("MC_SOURCE_").map(|r| (r, true))) {
        let (target, taken) = match (source, names.as_slice()) {
            (false, [name]) => (Target::MixNamed(name.clone()), 0),
            (true, [mix, name]) => (Target::SourceNamed { mix: mix.clone(), source: name.clone() }, 0),
            (false, _) => (Target::Mix(*t.first()?), 1),
            (true, _) => (Target::Source { mix: *t.first()?, source: *t.get(1)? }, 2),
        };
        own = Some(target);
        t = std::iter::once(0).chain(t.into_iter().skip(taken)).collect();
        owned_action = if rest.starts_with("FX_") { rest.to_string() } else { format!("TRACK_{rest}") };
        owned_action.as_str()
    } else {
        action
    };
    let track = |i: usize| if i == 0 && own.is_some() { own.clone() } else { t.get(i).copied().map(Target::Track) };
    let output = |i: usize| t.get(i).copied().map(Target::Output);
    let fx_target = |action: &str| if action.starts_with("MC_OUTPUT") { output(0) } else { track(0) };
    Some(match action {
        "MASTER_VOLUME" | "TRACK_VOLUME" | "MC_OUTPUT_VOLUME" | "MC_VOLUME_KEYS_VOLUME" => {
            let target = match action {
                "MASTER_VOLUME" => Target::Master,
                "MC_VOLUME_KEYS_VOLUME" => Target::VolumeKeys,
                "TRACK_VOLUME" => track(0)?,
                _ => output(0)?,
            };
            match kind {
                'n' => Command::Volume { target, position: Some(value(message)?.clamp(0.0, 1.0)), db: None },
                'f' => Command::Volume { target, position: None, db: Some(value(message)?) },
                _ => return None,
            }
        }
        "MASTER_PAN" | "TRACK_PAN" if kind == 'n' => {
            let target = if action == "MASTER_PAN" { Target::Master } else { track(0)? };
            Command::Pan { target, pan: value(message)?.clamp(0.0, 1.0) * 2.0 - 1.0 }
        }
        "TRACK_MUTE" => Command::Mute { target: track(0)?, on: switch(kind, message)? },
        "MC_OUTPUT_MUTE" => Command::Mute { target: output(0)?, on: switch(kind, message)? },
        "MC_VOLUME_KEYS_MUTE" => Command::Mute { target: Target::VolumeKeys, on: switch(kind, message)? },
        "TRACK_SOLO" => Command::Solo { target: track(0)?, on: switch(kind, message)? },
        "TRACK_NAME" if kind == 's' => Command::Rename { target: track(0)?, name: text()? },
        // REAPER's FX_BYPASS is the effect's "enabled" state: 1 plays it, 0 bypasses it.
        "FX_BYPASS" | "MC_OUTPUT_FX_BYPASS" => {
            let on = switch(kind, message)?;
            Command::FxBypass { target: fx_target(action)?, fx: *t.get(1)?, bypassed: on.map(|enabled| !enabled) }
        }
        "FX_WETDRY" | "MC_OUTPUT_FX_WETDRY" if kind == 'n' => {
            Command::FxWet { target: fx_target(action)?, fx: *t.get(1)?, wet: value(message)?.clamp(0.0, 1.0) }
        }
        "FX_PARAM_VALUE" | "MC_OUTPUT_FX_PARAM_VALUE" if kind == 'n' => Command::FxParam {
            target: fx_target(action)?,
            fx: *t.get(1)?,
            param: *t.get(2)?,
            position: value(message)?.clamp(0.0, 1.0),
        },
        "FX_PRESET" if kind == 's' => Command::FxPreset { target: track(0)?, fx: *t.get(1)?, name: text()? },
        "FX_PREV_PRESET" | "FX_NEXT_PRESET" => {
            switch('t', message)?;
            Command::FxPresetStep { target: track(0)?, fx: *t.get(1)?, step: if action == "FX_NEXT_PRESET" { 1 } else { -1 } }
        }
        "FX_OPEN_UI" => Command::FxWindow { target: track(0)?, fx: *t.get(1)?, open: switch('b', message)?.unwrap_or(true) },
        "MC_OUTPUT_CHAIN_BYPASS" => Command::ChainBypass { output: *t.first()?, on: switch(kind, message)? },
        "MC_OUTPUT_CHAIN" if kind == 's' => Command::LoadChain { output: *t.first()?, name: text()? },
        "MC_REFRESH" => Command::Refresh,
        // The fader by its volume address ("/masterchain/output/3/volume", "/track/2/volume").
        "MC_OVERLAY" if kind == 's' => match command(config, &Message::new(text()?, vec![Arg::Float(0.0)]))? {
            Command::Volume { target, .. } => Command::Overlay { target },
            _ => return None,
        },
        "MC_SCENE" if kind == 's' => Command::Scene { name: text()? },
        "MC_SAFETY_MUTE" => Command::SafetyMute { on: switch(kind, message)? },
        "MC_MUTE_GROUP" => Command::MuteGroup { group: *t.first()?, on: switch(kind, message)? },
        _ => return None,
    })
}

// ---- Tracks --------------------------------------------------------------------------------

/// A track: a mix, or a source in it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackRef {
    pub mix: Uuid,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<Uuid>,
}

/// The tracks of a mixer, in the order of its REAPER export: each mix, then its sources.
pub fn tracks(mixer: &Mixer) -> Vec<TrackRef> {
    mixer
        .mixes
        .iter()
        .flat_map(|mix| {
            std::iter::once(TrackRef { mix: mix.id, source: None })
                .chain(mix.sources.iter().map(move |s| TrackRef { mix: mix.id, source: Some(s.id) }))
        })
        .collect()
}

// ---- Feedback ------------------------------------------------------------------------------

/// What a strip (track, master, output) shows, for feedback.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Strip {
    pub name: String,
    /// The fader's position, 0…1.
    pub position: f64,
    pub db: f64,
    /// -1 … 1.
    pub pan: f64,
    pub muted: bool,
    pub solo: bool,
    /// The level meter, 0…1 (as the meter shows it): both sides, left, right.
    pub vu: f64,
    pub vu_left: f64,
    pub vu_right: f64,
    pub fx: Vec<FxState>,
    /// Its colour in MasterChain ("#RRGGBB"; empty: none).
    pub color: String,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct FxState {
    pub name: String,
    pub bypassed: bool,
    pub wet: f64,
}

/// A mix's strip and its sources', for feedback.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct MixStrips {
    pub strip: Strip,
    pub sources: Vec<Strip>,
}

/// The state the app reports.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct State {
    pub tracks: Vec<Strip>,
    pub outputs: Vec<Strip>,
    pub chain_bypassed: Vec<bool>,
    pub safety_muted: bool,
    /// The mute groups (as the mixer lists them): whether each is muted.
    pub mute_groups: Vec<bool>,
    /// What the volume keys change, as one strip: their names, the loudest level, muted if all are.
    pub volume_keys: Strip,
    /// The mixes in the mixer's order, each with its sources: for the mixes' and sources' own
    /// addresses (by number and by name).
    pub mixes: Vec<MixStrips>,
}

fn db_text(db: f64) -> String {
    if db <= -60.0 {
        "-inf dB".into()
    } else {
        format!("{db:+.1} dB")
    }
}

fn pan_text(pan: f64) -> String {
    let p = (pan * 100.0).round() as i32;
    match p {
        0 => "center".into(),
        p if p < 0 => format!("{}%L", -p),
        p => format!("{p}%R"),
    }
}

/// Feedback for one strip: each value whose action has patterns for `targets` (one more for
/// effects), when it changed since `old`.
fn strip_feedback(config: &Config, out: &mut Vec<Message>, kind: &str, targets: &[u32], new: &Strip, old: Option<&Strip>) {
    named_strip_feedback(config, out, kind, targets, &[], new, old);
}

/// The same, to addresses with names (`$`) too.
fn named_strip_feedback(config: &Config, out: &mut Vec<Message>, kind: &str, targets: &[u32], names: &[String], new: &Strip, old: Option<&Strip>) {
    let action = |name: &str| match kind {
        "MASTER" => format!("MASTER_{name}"),
        "MC_VOLUME_KEYS" => format!("MC_VOLUME_KEYS_{name}"),
        "TRACK" => format!("TRACK_{name}"),
        "MC_MIX" | "MC_SOURCE" => format!("{kind}_{name}"),
        _ => format!("MC_OUTPUT_{name}"),
    };
    let fx_action = |name: &str| match kind {
        "MC_OUTPUT" | "MC_MIX" | "MC_SOURCE" => format!("{kind}_FX_{name}"),
        _ => format!("FX_{name}"),
    };
    let mut send = |action: String, targets: &[u32], f: &dyn Fn(char) -> Option<Arg>| {
        for p in config.patterns_named(&action, targets.len(), names.len()) {
            if let Some(arg) = f(p.kind) {
                out.push(Message::new(p.address_named(targets, names), vec![arg]));
            }
        }
    };
    let changed = |f: &dyn Fn(&Strip) -> bool| old.is_none_or(|o| f(o) != f(new));
    if old.is_none_or(|o| o.name != new.name) {
        send(action("NAME"), targets, &|k| (k == 's').then(|| Arg::Str(new.name.clone())));
    }
    if old.is_none_or(|o| o.color != new.color) {
        send(action("COLOR"), targets, &|k| (k == 's').then(|| Arg::Str(new.color.clone())));
    }
    if old.is_none_or(|o| o.position != new.position || o.db != new.db) {
        send(action("VOLUME"), targets, &|k| match k {
            'n' => Some(Arg::Float(new.position as f32)),
            'f' => Some(Arg::Float(new.db as f32)),
            's' => Some(Arg::Str(db_text(new.db))),
            _ => None,
        });
    }
    if old.is_none_or(|o| o.pan != new.pan) {
        send(action("PAN"), targets, &|k| match k {
            'n' => Some(Arg::Float(((new.pan + 1.0) / 2.0) as f32)),
            's' => Some(Arg::Str(pan_text(new.pan))),
            _ => None,
        });
    }
    if changed(&|s| s.muted) {
        send(action("MUTE"), targets, &|k| "bt".contains(k).then_some(Arg::Int(new.muted as i32)));
    }
    if changed(&|s| s.solo) {
        send(action("SOLO"), targets, &|k| "bt".contains(k).then_some(Arg::Int(new.solo as i32)));
    }
    // meters: when they moved visibly
    for (name, now, before) in [("VU", new.vu, old.map(|o| o.vu)), ("VU_L", new.vu_left, old.map(|o| o.vu_left)), ("VU_R", new.vu_right, old.map(|o| o.vu_right))] {
        if before.is_none_or(|b| (b - now).abs() > 0.005) {
            send(action(name), targets, &|k| (k == 'n').then_some(Arg::Float(now as f32)));
        }
    }
    for (i, fx) in new.fx.iter().enumerate() {
        let before = old.and_then(|o| o.fx.get(i));
        let mut t = targets.to_vec();
        t.push(i as u32 + 1);
        if before.is_none_or(|b| b.name != fx.name) {
            send(fx_action("NAME"), &t, &|k| (k == 's').then(|| Arg::Str(fx.name.clone())));
        }
        if before.is_none_or(|b| b.bypassed != fx.bypassed) {
            send(fx_action("BYPASS"), &t, &|k| "bt".contains(k).then_some(Arg::Int(!fx.bypassed as i32)));
        }
        if before.is_none_or(|b| b.wet != fx.wet) {
            send(fx_action("WETDRY"), &t, &|k| match k {
                'n' => Some(Arg::Float(fx.wet as f32)),
                's' => Some(Arg::Str(format!("{:.0}%", fx.wet * 100.0))),
                _ => None,
            });
        }
    }
    // effects gone: their names cleared
    if let Some(o) = old {
        for i in new.fx.len()..o.fx.len() {
            let mut t = targets.to_vec();
            t.push(i as u32 + 1);
            send(fx_action("NAME"), &t, &|k| (k == 's').then(|| Arg::Str(String::new())));
        }
    }
}

/// The feedback messages for the state: everything (`old` empty) or what changed. Tracks
/// beyond `DEVICE_TRACK_COUNT` are left out.
pub fn feedback(config: &Config, old: Option<&State>, new: &State) -> Vec<Message> {
    let mut out = Vec::new();
    let track_count = config.settings.get("DEVICE_TRACK_COUNT").and_then(|v| v.parse::<usize>().ok()).unwrap_or(usize::MAX);
    for (i, strip) in new.tracks.iter().enumerate().take(track_count.max(1)) {
        strip_feedback(config, &mut out, "TRACK", &[i as u32 + 1], strip, old.and_then(|o| o.tracks.get(i)));
    }
    // tracks gone: cleared
    if let Some(o) = old {
        for i in new.tracks.len()..o.tracks.len().min(track_count) {
            strip_feedback(config, &mut out, "TRACK", &[i as u32 + 1], &Strip::default(), None);
        }
    }
    for (i, strip) in new.outputs.iter().enumerate() {
        let before = old.and_then(|o| o.outputs.get(i));
        if i == 0 {
            strip_feedback(config, &mut out, "MASTER", &[], strip, before);
        }
        strip_feedback(config, &mut out, "MC_OUTPUT", &[i as u32 + 1], strip, before);
    }
    strip_feedback(config, &mut out, "MC_VOLUME_KEYS", &[], &new.volume_keys, old.map(|o| &o.volume_keys));
    // The mixes and sources of their own: by number, and by name (a renamed one: all anew).
    for (m, mix) in new.mixes.iter().enumerate() {
        let before = old.and_then(|o| o.mixes.get(m));
        let number = m as u32 + 1;
        strip_feedback(config, &mut out, "MC_MIX", &[number], &mix.strip, before.map(|b| &b.strip));
        let renamed = before.is_none_or(|b| b.strip.name != mix.strip.name);
        let mix_name = [mix.strip.name.clone()];
        named_strip_feedback(config, &mut out, "MC_MIX", &[], &mix_name, &mix.strip, if renamed { None } else { before.map(|b| &b.strip) });
        for (s, source) in mix.sources.iter().enumerate() {
            let was = before.and_then(|b| b.sources.get(s));
            strip_feedback(config, &mut out, "MC_SOURCE", &[number, s as u32 + 1], source, was);
            let names = [mix.strip.name.clone(), source.name.clone()];
            let fresh = renamed || was.is_none_or(|w| w.name != source.name);
            named_strip_feedback(config, &mut out, "MC_SOURCE", &[], &names, source, if fresh { None } else { was });
        }
        // sources gone: their names cleared
        if let Some(b) = before {
            for s in mix.sources.len()..b.sources.len() {
                strip_feedback(config, &mut out, "MC_SOURCE", &[number, s as u32 + 1], &Strip::default(), None);
            }
        }
    }
    for (i, on) in new.chain_bypassed.iter().enumerate() {
        if old.is_none_or(|o| o.chain_bypassed.get(i) != Some(on)) {
            for p in config.patterns("MC_OUTPUT_CHAIN_BYPASS", 1) {
                out.push(Message::new(p.address(&[i as u32 + 1]), vec![Arg::Int(*on as i32)]));
            }
        }
    }
    for (i, on) in new.mute_groups.iter().enumerate() {
        if old.is_none_or(|o| o.mute_groups.get(i) != Some(on)) {
            for p in config.patterns("MC_MUTE_GROUP", 1) {
                out.push(Message::new(p.address(&[i as u32 + 1]), vec![Arg::Int(*on as i32)]));
            }
        }
    }
    if old.is_none_or(|o| o.safety_muted != new.safety_muted) {
        for p in config.patterns("MC_SAFETY_MUTE", 0) {
            out.push(Message::new(p.address(&[]), vec![Arg::Int(new.safety_muted as i32)]));
        }
    }
    out
}

// ---- MIDI ----------------------------------------------------------------------------------

/// A MIDI control: a controller (CC), a note, or pitch bend, on a channel (1–16).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MidiControl {
    Cc { channel: u8, number: u8 },
    Note { channel: u8, number: u8 },
    PitchBend { channel: u8 },
}

/// A learned control: what it moves (an OSC address of the pattern config, e.g.
/// `/track/1/volume`).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MidiBinding {
    pub control: MidiControl,
    pub address: String,
}

/// A MIDI message's control and its value as 0…1 (note off: 0).
pub fn midi_control(bytes: &[u8]) -> Option<(MidiControl, f64)> {
    let status = *bytes.first()?;
    let channel = (status & 0x0f) + 1;
    match status & 0xf0 {
        0xb0 => Some((MidiControl::Cc { channel, number: *bytes.get(1)? }, f64::from(*bytes.get(2)?) / 127.0)),
        0x90 => {
            let velocity = *bytes.get(2)?;
            Some((MidiControl::Note { channel, number: *bytes.get(1)? }, if velocity > 0 { 1.0 } else { 0.0 }))
        }
        0x80 => Some((MidiControl::Note { channel, number: *bytes.get(1)? }, 0.0)),
        0xe0 => {
            let value = u16::from(*bytes.get(1)?) | (u16::from(*bytes.get(2)?) << 7);
            Some((MidiControl::PitchBend { channel }, f64::from(value) / 16383.0))
        }
        _ => None,
    }
}

/// The OSC message a MIDI message stands for under the learned controls.
pub fn midi_message(bindings: &[MidiBinding], bytes: &[u8]) -> Option<Message> {
    let (control, value) = midi_control(bytes)?;
    let binding = bindings.iter().find(|b| b.control == control)?;
    Some(Message::new(binding.address.clone(), vec![Arg::Float(value as f32)]))
}

/// MIDI feedback for OSC feedback: the bound controls of those addresses, with their values
/// (a motor fader's position, a button's LED).
pub fn midi_feedback(bindings: &[MidiBinding], messages: &[Message]) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    for m in messages {
        let Some(value) = m.args.first().and_then(|a| match a {
            Arg::Str(_) => None,
            other => other.number(),
        }) else {
            continue;
        };
        let value = value.clamp(0.0, 1.0);
        for b in bindings.iter().filter(|b| b.address == m.address) {
            out.push(match b.control {
                MidiControl::Cc { channel, number } => vec![0xb0 | (channel - 1), number, (value * 127.0).round() as u8],
                MidiControl::Note { channel, number } => vec![0x90 | (channel - 1), number, if value >= 0.5 { 127 } else { 0 }],
                MidiControl::PitchBend { channel } => {
                    let v = (value * 16383.0).round() as u16;
                    vec![0xe0 | (channel - 1), (v & 0x7f) as u8, (v >> 7) as u8]
                }
            });
        }
    }
    out
}

/// A learned control as its file holds it.
#[derive(Serialize, Deserialize)]
struct FileBinding {
    /// "cc", "note" or "pitch" (pitch bend).
    midi: String,
    channel: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    number: Option<u8>,
    address: String,
}

#[derive(Serialize, Deserialize, Default)]
struct BindingsFile {
    #[serde(default)]
    controls: Vec<FileBinding>,
}

/// The learned controls as their CSON file:
///
/// ```text
/// controls: [
///   {
///     midi: "cc"
///     channel: 1
///     number: 7
///     address: "/track/1/volume"
///   }
/// ]
/// ```
pub fn write_bindings(bindings: &[MidiBinding]) -> String {
    let controls = bindings
        .iter()
        .map(|b| {
            let (midi, channel, number) = match b.control {
                MidiControl::Cc { channel, number } => ("cc", channel, Some(number)),
                MidiControl::Note { channel, number } => ("note", channel, Some(number)),
                MidiControl::PitchBend { channel } => ("pitch", channel, None),
            };
            FileBinding { midi: midi.into(), channel, number, address: b.address.clone() }
        })
        .collect();
    crate::json::to_cson(&BindingsFile { controls }).unwrap_or_default()
}

/// The learned controls from their file (CSON); what isn't a control is left out.
pub fn read_bindings(text: &str) -> Vec<MidiBinding> {
    let file: BindingsFile = crate::json::from_str(text).unwrap_or_default();
    file.controls
        .into_iter()
        .filter_map(|b| {
            let control = match (b.midi.as_str(), b.number) {
                ("cc", Some(number)) => MidiControl::Cc { channel: b.channel, number },
                ("note", Some(number)) => MidiControl::Note { channel: b.channel, number },
                ("pitch", _) => MidiControl::PitchBend { channel: b.channel },
                _ => return None,
            };
            ((1..=16).contains(&b.channel) && b.address.starts_with('/')).then_some(MidiBinding { control, address: b.address })
        })
        .collect()
}

/// A learned control as the settings list it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Learned {
    pub title: String,
    pub address: String,
}

pub fn learned(bindings: &[MidiBinding]) -> Vec<Learned> {
    bindings.iter().map(|b| Learned { title: control_title(b.control), address: b.address.clone() }).collect()
}

/// A control as people read it: "CC 7 (channel 1)", "Note 16 (channel 1)", "Pitch bend (channel 2)".
pub fn control_title(control: MidiControl) -> String {
    match control {
        MidiControl::Cc { channel, number } => format!("CC {number} (channel {channel})"),
        MidiControl::Note { channel, number } => format!("Note {number} (channel {channel})"),
        MidiControl::PitchBend { channel } => format!("Pitch bend (channel {channel})"),
    }
}

/// Learns a control: binds it to an address (replacing what the control or the address had).
pub fn learn(bindings: &mut Vec<MidiBinding>, control: MidiControl, address: &str) {
    bindings.retain(|b| b.control != control && b.address != address);
    bindings.push(MidiBinding { control, address: address.into() });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::osc::Config;

    fn msg(address: &str, args: Vec<Arg>) -> Message {
        Message::new(address, args)
    }

    #[test]
    fn reaper_addresses_become_commands() {
        let c = Config::default_config();
        assert_eq!(command(&c, &msg("/track/2/volume", vec![Arg::Float(0.5)])), Some(Command::Volume { target: Target::Track(2), position: Some(0.5), db: None }));
        assert_eq!(command(&c, &msg("/track/2/volume/db", vec![Arg::Float(-6.0)])), Some(Command::Volume { target: Target::Track(2), position: None, db: Some(-6.0) }));
        assert_eq!(command(&c, &msg("/master/volume", vec![Arg::Float(1.0)])), Some(Command::Volume { target: Target::Master, position: Some(1.0), db: None }));
        assert_eq!(command(&c, &msg("/track/1/pan", vec![Arg::Float(0.25)])), Some(Command::Pan { target: Target::Track(1), pan: -0.5 }));
        assert_eq!(command(&c, &msg("/track/3/mute", vec![Arg::Int(1)])), Some(Command::Mute { target: Target::Track(3), on: Some(true) }));
        assert_eq!(command(&c, &msg("/track/3/mute/toggle", vec![])), Some(Command::Mute { target: Target::Track(3), on: None }));
        // a toggle button released: nothing
        assert_eq!(command(&c, &msg("/track/3/mute/toggle", vec![Arg::Float(0.0)])), None);
        // REAPER's bypass is "enabled": 0 bypasses
        assert_eq!(command(&c, &msg("/track/1/fx/2/bypass", vec![Arg::Int(0)])), Some(Command::FxBypass { target: Target::Track(1), fx: 2, bypassed: Some(true) }));
        assert_eq!(command(&c, &msg("/track/1/fx/2/fxparam/5/value", vec![Arg::Float(0.75)])), Some(Command::FxParam { target: Target::Track(1), fx: 2, param: 5, position: 0.75 }));
        assert_eq!(command(&c, &msg("/track/1/fx/2/preset+", vec![])), Some(Command::FxPresetStep { target: Target::Track(1), fx: 2, step: 1 }));
        assert_eq!(command(&c, &msg("/masterchain/scene", vec![Arg::Str("Live".into())])), Some(Command::Scene { name: "Live".into() }));
        assert_eq!(command(&c, &msg("/masterchain/output/2/volume", vec![Arg::Float(0.75)])), Some(Command::Volume { target: Target::Output(2), position: Some(0.75), db: None }));
        assert_eq!(command(&c, &msg("/masterchain/output/2/fx/1/bypass", vec![Arg::Int(1)])), Some(Command::FxBypass { target: Target::Output(2), fx: 1, bypassed: Some(false) }));
        // feedback-only and unknown addresses: nothing
        assert_eq!(command(&c, &msg("/track/1/vu", vec![Arg::Float(0.5)])), None);
        assert_eq!(command(&c, &msg("/nothing", vec![])), None);
        // as JSON for the app
        let json = crate::json::to_string(&Command::Mute { target: Target::Track(3), on: None }).unwrap();
        assert!(json.contains("\"command\": \"mute\"") && json.contains("\"track\": 3"), "{json}");
    }

    #[test]
    fn feedback_sends_what_changed() {
        let c = Config::default_config();
        let strip = |name: &str, position: f64| Strip { name: name.into(), position, db: -6.0, fx: vec![FxState { name: "EQ".into(), bypassed: false, wet: 1.0 }], ..Default::default() };
        let state = State { tracks: vec![strip("Stream", 0.7), strip("Mic", 0.5)], outputs: vec![strip("Monitors", 0.9)], chain_bypassed: vec![false], safety_muted: false, mute_groups: vec![true], volume_keys: Strip::default(), mixes: vec![] };
        let all = feedback(&c, None, &state);
        let has = |m: &[Message], a: &str| m.iter().any(|m| m.address == a);
        assert!(has(&all, "/track/1/name") && has(&all, "/track/2/volume") && has(&all, "/track/2/fx/1/name"));
        assert!(has(&all, "/master/volume") && has(&all, "/masterchain/output/1/volume"));
        assert!(all.iter().any(|m| m.address == "/track/1/fx/1/bypass" && m.args == vec![Arg::Int(1)]));
        assert!(all.iter().any(|m| m.address == "/track/1/volume/str" && m.args == vec![Arg::Str("-6.0 dB".into())]));
        // nothing changed: nothing sent
        assert!(feedback(&c, Some(&state), &state).is_empty());
        // one fader moved: only it
        let mut moved = state.clone();
        moved.tracks[1].position = 0.6;
        let changes = feedback(&c, Some(&state), &moved);
        // meters, left and right too
        let mut loud = state.clone();
        loud.tracks[0].vu = 0.8;
        loud.tracks[0].vu_left = 0.8;
        loud.outputs[0].vu_right = 0.5;
        let meters = feedback(&c, Some(&state), &loud);
        for a in ["/track/1/vu", "/track/1/vu/L", "/master/vu/R", "/masterchain/output/1/vu/R"] {
            assert!(meters.iter().any(|m| m.address == a), "{a} missing: {meters:?}");
        }
        assert!(changes.iter().all(|m| m.address.starts_with("/track/2/volume")), "{changes:?}");
        assert!(!changes.is_empty());
        // a track gone: cleared
        let mut fewer = state.clone();
        fewer.tracks.pop();
        assert!(feedback(&c, Some(&state), &fewer).iter().any(|m| m.address == "/track/2/name" && m.args == vec![Arg::Str(String::new())]));
    }

    #[test]
    fn tracks_in_the_order_of_the_reaper_export() {
        let json = r#"{"mixes":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"A","sources":[{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A11","kind":{"input":{"channel":0}}}]},{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A12","name":"B"}]}"#;
        let mixer: Mixer = crate::json::from_str(json).unwrap();
        let t = tracks(&mixer);
        assert_eq!(t.len(), 3);
        assert_eq!(t[1].source, Some(mixer.mixes[0].sources[0].id));
        assert_eq!(t[2], TrackRef { mix: mixer.mixes[1].id, source: None });
    }

    #[test]
    fn midi_moves_osc_addresses_and_gets_feedback() {
        let mut bindings = Vec::new();
        learn(&mut bindings, MidiControl::Cc { channel: 1, number: 7 }, "/track/1/volume");
        learn(&mut bindings, MidiControl::Note { channel: 1, number: 16 }, "/track/1/mute/toggle");
        learn(&mut bindings, MidiControl::PitchBend { channel: 2 }, "/master/volume");
        // the same control learned again: moved to the new address
        learn(&mut bindings, MidiControl::Cc { channel: 1, number: 7 }, "/track/2/volume");
        assert_eq!(bindings.len(), 3);
        let c = Config::default_config();
        let m = midi_message(&bindings, &[0xb0, 7, 127]).unwrap();
        assert_eq!(command(&c, &m), Some(Command::Volume { target: Target::Track(2), position: Some(1.0), db: None }));
        let note = midi_message(&bindings, &[0x90, 16, 100]).unwrap();
        assert_eq!(command(&c, &note), Some(Command::Mute { target: Target::Track(1), on: None }));
        assert_eq!(command(&c, &midi_message(&bindings, &[0x80, 16, 0]).unwrap()), None);
        let bend = midi_message(&bindings, &[0xe1, 0x7f, 0x7f]).unwrap();
        assert_eq!(command(&c, &bend), Some(Command::Volume { target: Target::Master, position: Some(1.0), db: None }));
        assert!(midi_message(&bindings, &[0xb0, 8, 1]).is_none());
        // feedback: the fader's position back to the controller
        let out = midi_feedback(&bindings, &[Message::new("/track/2/volume", vec![Arg::Float(0.5)])]);
        assert_eq!(out, vec![vec![0xb0, 7, 64]]);
        // stored as text and read back
        assert_eq!(read_bindings(&write_bindings(&bindings)), bindings);
        assert!(write_bindings(&bindings).starts_with("controls: ["));
        assert!(read_bindings("controls: [\n  { midi: \"cc\", channel: 17, number: 1, address: \"/x\" }\n  { midi: \"cc\", channel: 1, number: 2, address: \"nope\" }\n]").is_empty());
        assert!(read_bindings("junk").is_empty());
    }

    #[test]
    fn mute_groups_by_osc() {
        let config = Config::parse(crate::osc::DEFAULT_CONFIG);
        let toggle = Message::new("/masterchain/group/2/mute/toggle", vec![]);
        assert_eq!(command(&config, &toggle), Some(Command::MuteGroup { group: 2, on: None }));
        assert_eq!(command(&config, &Message::new("/masterchain/refresh", vec![])), Some(Command::Refresh));
        let overlay = |a: &str| command(&config, &Message::new("/masterchain/overlay", vec![Arg::Str(a.into())]));
        assert_eq!(overlay("/masterchain/output/3/volume"), Some(Command::Overlay { target: Target::Output(3) }));
        assert_eq!(overlay("/track/2/volume"), Some(Command::Overlay { target: Target::Track(2) }));
        assert_eq!(overlay("/masterchain/volumekeys/volume"), Some(Command::Overlay { target: Target::VolumeKeys }));
        assert_eq!(overlay("/masterchain/refresh"), None);
        // every track gets feedback unless a pattern file limits it
        let many = State { tracks: (0..20).map(|_| Strip { name: "x".into(), ..Default::default() }).collect(), ..Default::default() };
        assert!(feedback(&config, None, &many).iter().any(|m| m.address == "/track/20/name"));
        let keys = Message::new("/masterchain/volumekeys/volume", vec![Arg::Float(0.5)]);
        assert_eq!(command(&config, &keys), Some(Command::Volume { target: Target::VolumeKeys, position: Some(0.5), db: None }));
        let mute = Message::new("/masterchain/volumekeys/mute/toggle", vec![]);
        assert_eq!(command(&config, &mute), Some(Command::Mute { target: Target::VolumeKeys, on: None }));
        let state = State { volume_keys: Strip { name: "Monitors".into(), position: 0.25, ..Default::default() }, ..Default::default() };
        let out = feedback(&config, None, &state);
        assert!(out.iter().any(|m| m.address == "/masterchain/volumekeys/volume" && m.args == vec![Arg::Float(0.25)]));
        assert!(out.iter().any(|m| m.address == "/masterchain/volumekeys/name" && m.args == vec![Arg::Str("Monitors".into())]));
        let set = Message::new("/masterchain/group/1/mute", vec![Arg::Int(1)]);
        assert_eq!(command(&config, &set), Some(Command::MuteGroup { group: 1, on: Some(true) }));
        let red = Strip { color: "#FF3B30".into(), ..Default::default() };
        let state = State { tracks: vec![red.clone()], outputs: vec![red], mute_groups: vec![false, true], ..Default::default() };
        let out = feedback(&config, None, &state);
        assert!(out.iter().any(|m| m.address == "/masterchain/track/1/color" && m.args == vec![Arg::Str("#FF3B30".into())]));
        assert!(out.iter().any(|m| m.address == "/masterchain/output/1/color" && m.args == vec![Arg::Str("#FF3B30".into())]));
        assert!(out.iter().any(|m| m.address == "/masterchain/group/2/mute" && m.args == vec![Arg::Int(1)]));
    }

    #[test]
    fn mixes_and_sources_by_number_and_by_name() {
        let c = Config::default_config();
        let m = |a: &str, args: Vec<Arg>| command(&c, &msg(a, args));
        assert_eq!(m("/masterchain/mix/2/volume", vec![Arg::Float(0.5)]), Some(Command::Volume { target: Target::Mix(2), position: Some(0.5), db: None }));
        assert_eq!(m("/masterchain/mix/Music/volume/db", vec![Arg::Float(-6.0)]), Some(Command::Volume { target: Target::MixNamed("Music".into()), position: None, db: Some(-6.0) }));
        assert_eq!(m("/masterchain/mix/1/source/3/mute/toggle", vec![]), Some(Command::Mute { target: Target::Source { mix: 1, source: 3 }, on: None }));
        assert_eq!(
            m("/masterchain/mix/Stream/source/Spotify/solo", vec![Arg::Int(1)]),
            Some(Command::Solo { target: Target::SourceNamed { mix: "Stream".into(), source: "Spotify".into() }, on: Some(true) })
        );
        assert_eq!(m("/masterchain/mix/2/fx/3/bypass", vec![Arg::Int(0)]), Some(Command::FxBypass { target: Target::Mix(2), fx: 3, bypassed: Some(true) }));
        assert_eq!(m("/masterchain/mix/Music/fx/1/bypass", vec![Arg::Int(1)]), Some(Command::FxBypass { target: Target::MixNamed("Music".into()), fx: 1, bypassed: Some(false) }));
        assert_eq!(
            m("/masterchain/mix/1/source/2/fx/1/fxparam/4/value", vec![Arg::Float(0.5)]),
            Some(Command::FxParam { target: Target::Source { mix: 1, source: 2 }, fx: 1, param: 4, position: 0.5 })
        );
        // tracks as before
        assert_eq!(m("/track/2/volume", vec![Arg::Float(0.5)]), Some(Command::Volume { target: Target::Track(2), position: Some(0.5), db: None }));
        // as JSON for the app
        let json = crate::json::to_string(&Command::Mute { target: Target::SourceNamed { mix: "A".into(), source: "B".into() }, on: None }).unwrap();
        assert!(json.contains("sourceNamed"), "{json}");
        // feedback to both
        let strip = |name: &str| Strip { name: name.into(), position: 0.5, db: -6.0, ..Default::default() };
        let state = State { mixes: vec![MixStrips { strip: strip("Stream Mix"), sources: vec![strip("Spotify")] }], ..Default::default() };
        let all = feedback(&c, None, &state);
        for a in ["/masterchain/mix/1/volume", "/masterchain/mix/1/name", "/masterchain/mix/Stream_Mix/volume", "/masterchain/mix/1/source/1/volume/db", "/masterchain/mix/Stream_Mix/source/Spotify/mute"] {
            assert!(all.iter().any(|m| m.address == a), "{a} missing");
        }
        assert!(feedback(&c, Some(&state), &state).is_empty());
    }
}
