//! The virtual output every application plays to: a PipeWire null sink ("MasterChain Input"),
//! made the default output while MasterChain runs. Its monitor feeds the engine's inputs, so
//! the system mix reaches MasterChain once, with no duplicate path to the hardware.
//!
//! Uses `pactl` (pipewire-pulse), which every PipeWire desktop has.

use std::process::Command;

pub const SINK_NAME: &str = "masterchain_input";
pub const SINK_DESCRIPTION: &str = "MasterChain Input";

pub struct VirtualSink {
    module: Option<String>,
    previous_default: Option<String>,
}

fn pactl(args: &[&str]) -> Result<String, String> {
    let output = Command::new("pactl").args(args).output().map_err(|e| format!("pactl: {e}"))?;
    if output.status.success() {
        Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
    } else {
        Err(String::from_utf8_lossy(&output.stderr).trim().to_string())
    }
}

/// The current default output (sink name).
pub fn default_source() -> Option<String> {
    pactl(&["get-default-source"]).ok().filter(|s| !s.is_empty())
}

/// A sink's channel volumes (fractions, 1: 100 %) and whether it is muted.
pub fn sink_volume(name: &str) -> Option<(Vec<f64>, bool)> {
    let volume = pactl(&["get-sink-volume", name]).ok()?;
    let first = volume.lines().next()?;
    // "Volume: front-left: 65536 / 100% / 0.00 dB,   front-right: …"
    let levels: Vec<f64> = first.split('/').filter_map(|part| part.trim().strip_suffix('%')?.trim().parse::<f64>().ok()).map(|p| p / 100.0).collect();
    let muted = pactl(&["get-sink-mute", name]).ok()?.contains("yes");
    (!levels.is_empty()).then_some((levels, muted))
}

/// Sets a sink's channel volumes (fractions; one per channel) – in a thread of its own.
pub fn set_sink_volumes(name: &str, levels: &[f64]) {
    let mut args = vec!["set-sink-volume".to_string(), name.to_string()];
    args.extend(levels.iter().map(|l| format!("{:.0}%", (l * 100.0).max(0.0))));
    std::thread::spawn(move || {
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        let _ = pactl(&args);
    });
}

pub fn set_sink_mute(name: &str, muted: bool) {
    let _ = pactl(&["set-sink-mute", name, if muted { "1" } else { "0" }]);
}

/// Shows a volume on the desktop's notifications (as volume OSDs do): replacing the last one.
pub fn volume_notice(title: &str, percent: u32, muted: bool) {
    let body = if muted { "Muted".to_string() } else { format!("{percent} %") };
    let value = format!("int:value:{}", if muted { 0 } else { percent });
    let _ = Command::new("notify-send")
        .args(["-a", "MasterChain", "-i", if muted { "audio-volume-muted" } else { "audio-volume-high" }, "-t", "1500", "-h", &value, "-h", "string:x-canonical-private-synchronous:masterchain-volume", "-h", "string:synchronous:masterchain-volume", title, &body])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
}

/// What a stream's application is called in the mixer (its key there): the program's binary,
/// else the application's name.
pub fn app_id(properties: &std::collections::BTreeMap<String, String>) -> Option<String> {
    properties.get("application.process.binary").or_else(|| properties.get("application.name")).filter(|v| !v.is_empty()).cloned()
}

pub fn default_sink() -> Option<String> {
    pactl(&["get-default-sink"]).ok().filter(|s| !s.is_empty())
}

/// Watches the server for changes – PipeWire announces a new default output through its
/// metadata, which pipewire-pulse passes on as a "change on server" event – and raises `flag`
/// on each. Runs `pactl subscribe` in a thread of its own (started again if it ends).
pub fn watch_server(flag: std::sync::Arc<std::sync::atomic::AtomicBool>, sinks: std::sync::Arc<std::sync::atomic::AtomicBool>) {
    std::thread::Builder::new()
        .name("pactl-subscribe".into())
        .spawn(move || loop {
            let child = Command::new("pactl").arg("subscribe").stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::null()).spawn();
            if let Ok(mut child) = child {
                if let Some(out) = child.stdout.take() {
                    use std::io::BufRead;
                    for line in std::io::BufReader::new(out).lines().map_while(Result::ok) {
                        // e.g. "Event 'change' on server #4294967295"
                        if line.contains("on server") {
                            flag.store(true, std::sync::atomic::Ordering::Relaxed);
                        }
                        // A sink's volume or mute (the volume keys reach MasterChain's input).
                        if line.contains("'change' on sink #") {
                            sinks.store(true, std::sync::atomic::Ordering::Relaxed);
                        }
                    }
                }
                let _ = child.wait();
            }
            std::thread::sleep(std::time::Duration::from_secs(5));
        })
        .ok();
}

/// An application's playback stream.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Stream {
    pub id: u32,
    /// The sink (index) it plays to.
    pub sink: u32,
    /// Its channels (as it plays them).
    pub channels: usize,
    pub properties: std::collections::BTreeMap<String, String>,
}

impl Stream {
    /// MasterChain's own (never moved).
    pub fn is_ours(&self) -> bool {
        ["application.name", "node.name", "client.name"].iter().any(|k| self.properties.get(*k).is_some_and(|v| v.contains("MasterChain")))
    }
}

/// The applications' playback streams with their properties.
pub fn streams() -> Vec<Stream> {
    pactl(&["list", "sink-inputs"]).map(|text| parse_streams(&text)).unwrap_or_default()
}

fn parse_streams(text: &str) -> Vec<Stream> {
    let mut streams: Vec<Stream> = Vec::new();
    for line in text.lines().map(str::trim) {
        if let Some(id) = line.strip_prefix("Sink Input #") {
            streams.push(Stream { id: id.parse().unwrap_or(0), ..Default::default() });
            continue;
        }
        let Some(stream) = streams.last_mut() else { continue };
        if let Some(spec) = line.strip_prefix("Sample Specification: ") {
            stream.channels = spec.split_whitespace().find_map(|w| w.strip_suffix("ch")?.parse().ok()).unwrap_or(0);
        } else if let Some(sink) = line.strip_prefix("Sink: ") {
            stream.sink = sink.trim().parse().unwrap_or(u32::MAX);
        } else if let Some((key, value)) = line.split_once(" = ") {
            stream.properties.insert(key.to_string(), value.trim_matches('"').to_string());
        }
    }
    streams
}

/// Sinks by index (name), for where streams play.
pub fn sink_names() -> std::collections::HashMap<u32, String> {
    pactl(&["list", "short", "sinks"])
        .unwrap_or_default()
        .lines()
        .filter_map(|l| {
            let mut fields = l.split('\t');
            Some((fields.next()?.parse().ok()?, fields.next()?.to_string()))
        })
        .collect()
}

pub fn move_stream(id: u32, sink: &str) {
    let _ = pactl(&["move-sink-input", &id.to_string(), sink]);
}

/// A channel map of so many channels and its monitor ports' suffixes, in the order MasterChain
/// counts channels (as macOS does: L R C LFE Ls Rs Lrs Rrs); numbered (AUX) otherwise.
pub fn channel_map(channels: usize) -> (String, Vec<String>) {
    let named: &[(&str, &str)] = match channels {
        2 => &[("front-left", "FL"), ("front-right", "FR")],
        6 => &[("front-left", "FL"), ("front-right", "FR"), ("front-center", "FC"), ("lfe", "LFE"), ("rear-left", "RL"), ("rear-right", "RR")],
        8 => &[("front-left", "FL"), ("front-right", "FR"), ("front-center", "FC"), ("lfe", "LFE"), ("side-left", "SL"), ("side-right", "SR"), ("rear-left", "RL"), ("rear-right", "RR")],
        _ => &[],
    };
    if !named.is_empty() {
        return (named.iter().map(|n| n.0).collect::<Vec<_>>().join(","), named.iter().map(|n| format!("monitor_{}", n.1)).collect());
    }
    let n = channels.max(1);
    ((0..n).map(|c| format!("aux{c}")).collect::<Vec<_>>().join(","), (0..n).map(|c| format!("monitor_AUX{c}")).collect())
}

/// A sink of MasterChain's own for one output (applications routed to just that output by a
/// rule play into it). Removed again when dropped.
pub struct PairSink {
    pub name: String,
    pub description: String,
    module: Option<String>,
}

impl PairSink {
    pub fn create(name: &str, description: &str) -> Result<Self, String> {
        Self::create_with(name, description, 2)
    }

    /// A sink of so many channels (an application's, for a multichannel mix source).
    pub fn create_with(name: &str, description: &str, channels: usize) -> Result<Self, String> {
        let (map, _) = channel_map(channels);
        let module = pactl(&[
            "load-module",
            "module-null-sink",
            &format!("sink_name={name}"),
            &format!("channels={}", channels.max(1)),
            &format!("channel_map={map}"),
            &format!("sink_properties='device.description=\"{description}\"'"),
        ])?;
        Ok(Self { name: name.to_string(), description: description.to_string(), module: Some(module) })
    }
}

impl Drop for PairSink {
    fn drop(&mut self) {
        // What still plays into it goes back to the main input.
        let index = sink_names().into_iter().find(|(_, n)| *n == self.name).map(|(i, _)| i);
        if let Some(index) = index {
            for stream in streams().into_iter().filter(|s| s.sink == index) {
                move_stream(stream.id, SINK_NAME);
            }
        }
        if let Some(module) = self.module.take() {
            let _ = pactl(&["unload-module", &module]);
        }
    }
}

/// Moves the applications' playback streams to `sink` (not MasterChain's own).
pub fn move_streams_to(sink: &str) {
    let Ok(list) = pactl(&["list", "sink-inputs"]) else { return };
    let mut streams: Vec<(String, bool)> = Vec::new();
    for line in list.lines().map(str::trim) {
        if let Some(id) = line.strip_prefix("Sink Input #") {
            streams.push((id.to_string(), false));
        } else if let Some((key, value)) = line.split_once(" = ") {
            let ours = matches!(key, "application.name" | "node.name" | "client.name") && value.contains("MasterChain");
            if let (true, Some(stream)) = (ours, streams.last_mut()) {
                stream.1 = true;
            }
        }
    }
    for (id, _) in streams.iter().filter(|(_, ours)| !ours) {
        let _ = pactl(&["move-sink-input", id, sink]);
    }
}

/// A sink as PipeWire shows it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Sink {
    pub name: String,
    pub description: String,
    pub channels: usize,
    /// The sound card it belongs to (several sinks can be outputs of one interface).
    pub card: Option<String>,
}

/// All sinks (in PipeWire's order), without MasterChain's own.
pub fn sinks() -> Vec<Sink> {
    pactl(&["list", "sinks"]).map(|text| parse_sinks(&text)).unwrap_or_default()
}

fn parse_sinks(text: &str) -> Vec<Sink> {
    let mut sinks: Vec<Sink> = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with("Sink #") {
            sinks.push(Sink::default());
        }
        let Some(sink) = sinks.last_mut() else { continue };
        if let Some(name) = line.strip_prefix("Name: ") {
            sink.name = name.to_string();
        } else if let Some(description) = line.strip_prefix("Description: ") {
            sink.description = description.to_string();
        } else if let Some(spec) = line.strip_prefix("Sample Specification: ") {
            // e.g. "s32le 18ch 48000Hz"
            sink.channels = spec.split_whitespace().find_map(|w| w.strip_suffix("ch")?.parse().ok()).unwrap_or(2);
        } else if let Some((key, value)) = line.split_once(" = ") {
            let value = value.trim_matches('"').to_string();
            match key {
                "alsa.card" | "api.alsa.card" => sink.card = Some(format!("alsa:{value}")),
                "device.id" if sink.card.is_none() => sink.card = Some(format!("device:{value}")),
                _ => {}
            }
        }
    }
    sinks.retain(|s| s.name != SINK_NAME && !s.name.is_empty());
    sinks
}

/// A sink's description (what desktops and pipewire-jack show as its name).
/// What a sink's ports may be called in JACK: pipewire-jack names them after the sink's
/// description as PipeWire has it (which can differ from what was asked for), or its name.
pub fn sink_port_prefixes(name: &str, description: &str) -> Vec<String> {
    let mut prefixes: Vec<String> = sink_description(name).into_iter().collect();
    for p in [description, name] {
        if !prefixes.iter().any(|q| q == p) {
            prefixes.push(p.to_string());
        }
    }
    prefixes
}

/// Links a sink's monitor to two JACK ports with `pw-link`, by the sink's node name – when
/// its ports can't be found by name in JACK.
pub fn link_monitor(sink: &str, targets: &[String; 2]) -> bool {
    ["monitor_FL", "monitor_FR"].iter().zip(targets).all(|(port, target)| {
        let source = format!("{sink}:{port}");
        let linked = std::process::Command::new("pw-link").args([&source, target]).output();
        // "File exists": linked already.
        linked.is_ok_and(|o| o.status.success() || String::from_utf8_lossy(&o.stderr).contains("exists"))
    })
}

pub fn sink_description(name: &str) -> Option<String> {
    let list = pactl(&["list", "sinks"]).ok()?;
    let mut current = false;
    for line in list.lines().map(str::trim) {
        if let Some(n) = line.strip_prefix("Name: ") {
            current = n == name;
        } else if let Some(d) = line.strip_prefix("Description: ").filter(|_| current) {
            return Some(d.to_string());
        }
    }
    None
}

impl VirtualSink {
    /// Creates the sink (or reuses one left over) and, if asked, makes it the default output.
    pub fn create(make_default: bool) -> Result<Self, String> {
        let exists = pactl(&["list", "short", "sinks"])?.lines().any(|l| l.split('\t').nth(1) == Some(SINK_NAME));
        let module = if exists {
            // Left over from a crash: take it over, so it's removed again on quit.
            pactl(&["list", "short", "modules"])
                .unwrap_or_default()
                .lines()
                .find(|l| l.contains(&format!("sink_name={SINK_NAME}")))
                .and_then(|l| l.split('\t').next())
                .map(str::to_string)
        } else {
            let id = pactl(&[
                "load-module",
                "module-null-sink",
                &format!("sink_name={SINK_NAME}"),
                "channels=2",
                "channel_map=front-left,front-right",
                &format!("sink_properties='device.description=\"{SINK_DESCRIPTION}\"'"),
            ])?;
            Some(id)
        };
        let mut sink = Self { module, previous_default: None };
        if make_default {
            sink.make_default()?;
        }
        Ok(sink)
    }

    /// Makes the MasterChain sink the system's default output and moves the applications
    /// already playing to it – they play through MasterChain, not straight to the card.
    pub fn make_default(&mut self) -> Result<(), String> {
        let current = pactl(&["get-default-sink"]).unwrap_or_default();
        if current != SINK_NAME {
            self.previous_default = Some(current).filter(|c| !c.is_empty());
            pactl(&["set-default-sink", SINK_NAME])?;
        }
        move_streams_to(SINK_NAME);
        Ok(())
    }

    /// Gives the default output back (to the one before MasterChain).
    pub fn restore_default(&mut self) {
        let previous = self.previous_default.take().or_else(|| {
            // Unknown (e.g. after a crash): any other sink rather than a silent one.
            if pactl(&["get-default-sink"]).ok()? != SINK_NAME {
                return None;
            }
            pactl(&["list", "short", "sinks"])
                .ok()?
                .lines()
                .filter_map(|l| l.split('\t').nth(1))
                .find(|name| *name != SINK_NAME)
                .map(str::to_string)
        });
        if let Some(previous) = previous {
            let _ = pactl(&["set-default-sink", &previous]);
            move_streams_to(&previous);
        }
    }

    /// JACK port name prefixes the sink's monitor can have under pipewire-jack.
    pub fn port_prefixes() -> Vec<String> {
        sink_port_prefixes(SINK_NAME, SINK_DESCRIPTION)
    }
}

impl Drop for VirtualSink {
    fn drop(&mut self) {
        self.restore_default();
        if let Some(module) = self.module.take() {
            let _ = pactl(&["unload-module", &module]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_streams() {
        let text = "Sink Input #71\n\tDriver: PipeWire\n\tSink: 45\n\tProperties:\n\t\tapplication.name = \"Firefox\"\n\t\tapplication.process.binary = \"firefox\"\n\t\tmedia.name = \"YouTube\"\n";
        let streams = parse_streams(text);
        assert_eq!(streams.len(), 1);
        assert_eq!((streams[0].id, streams[0].sink), (71, 45));
        assert_eq!(streams[0].properties["application.process.binary"], "firefox");
        assert!(!streams[0].is_ours());
    }

    #[test]
    fn reads_sinks_with_their_card() {
        let text = "Sink #45\n\tState: SUSPENDED\n\tName: alsa_output.usb-Focusrite.pro-output-0\n\tDescription: Scarlett 18i20 Pro\n\tSample Specification: s32le 18ch 48000Hz\n\tProperties:\n\t\talsa.card = \"2\"\n\t\tdevice.id = \"61\"\n\nSink #46\n\tName: masterchain_input\n\tDescription: MasterChain Input\n\tSample Specification: float32le 2ch 48000Hz\n";
        let sinks = parse_sinks(text);
        assert_eq!(sinks, vec![Sink { name: "alsa_output.usb-Focusrite.pro-output-0".into(), description: "Scarlett 18i20 Pro".into(), channels: 18, card: Some("alsa:2".into()) }]);
    }
}
