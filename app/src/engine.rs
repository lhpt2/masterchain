//! The audio engine: one JACK client (via pipewire-jack) that takes the system mix on its two
//! inputs, runs each pair's effect chain and writes the routed result to one output port per
//! channel of the selected device.
//!
//! The main thread builds a complete [`Config`] and hands it over through a ring buffer; the
//! audio thread swaps it in and hands the old one back, so nothing is allocated or freed on
//! the audio thread.

use masterchain_core::eq::EqProcessor;
use masterchain_ysfx::Jsfx;
use std::collections::HashMap;
use masterchain_core::routing::ChannelSource;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use uuid::Uuid;

pub const CLIENT_NAME: &str = "MasterChain";
/// Largest block the engine handles; JACK periods are far smaller.
const MAX_FRAMES: usize = 8192;

/// An effect as the audio thread runs it.
pub enum Processor {
    /// Boxed: the filter state is large, the enum stays small.
    Eq(Box<EqProcessor>),
    /// Shared with the service, which keeps it across configurations (its state lives inside).
    Jsfx(Arc<Jsfx>),
    Lv2(Arc<masterchain_lv2::Plugin>),
    Clap(Arc<masterchain_clap::Plugin>),
    /// In a process of its own.
    Bridged(Arc<crate::bridge::BridgeAudio>),
}

/// Loaded plugins by slot, kept by the service across configurations.
#[derive(Default)]
pub struct Plugins {
    pub jsfx: HashMap<Uuid, Arc<Jsfx>>,
    pub lv2: HashMap<Uuid, Arc<masterchain_lv2::Plugin>>,
    pub clap: HashMap<Uuid, Arc<masterchain_clap::Plugin>>,
    pub bridged: HashMap<Uuid, Arc<crate::bridge::BridgeAudio>>,
}

pub struct Effect {
    pub id: Uuid,
    pub processor: Processor,
    pub input_gain: f32,
    pub output_gain: f32,
}

impl Effect {
    fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        if self.input_gain != 1.0 {
            left.iter_mut().chain(right.iter_mut()).for_each(|s| *s *= self.input_gain);
        }
        match &mut self.processor {
            Processor::Eq(eq) => eq.process(left, right),
            Processor::Jsfx(fx) => fx.process(left, right),
            Processor::Lv2(plugin) => plugin.process(left, right),
            Processor::Clap(plugin) => plugin.process(left, right),
            Processor::Bridged(bridge) => bridge.process(left, right),
        }
        if self.output_gain != 1.0 {
            left.iter_mut().chain(right.iter_mut()).for_each(|s| *s *= self.output_gain);
        }
    }

    fn continue_from(&mut self, previous: &Effect) {
        if let (Processor::Eq(new), Processor::Eq(old)) = (&mut self.processor, &previous.processor) {
            new.continue_from(old);
        }
    }
}

/// Everything the audio thread needs, built on the main thread.
pub struct Config {
    /// Source per output channel.
    pub routes: Vec<ChannelSource>,
    /// Per pair: the pair whose processed signal it plays (aux outputs), or itself.
    pub source_pair: Vec<usize>,
    /// Per pair: linear gain (volume, mute).
    pub gains: Vec<f32>,
    /// Per pair: the effects that run (bypassed ones are left out).
    pub chains: Vec<Vec<Effect>>,
    buffers: Vec<[Vec<f32>; 2]>,
}

impl Config {
    pub fn new(routes: Vec<ChannelSource>, source_pair: Vec<usize>, gains: Vec<f32>, chains: Vec<Vec<Effect>>) -> Self {
        let buffers = (0..chains.len()).map(|_| [vec![0.0; MAX_FRAMES], vec![0.0; MAX_FRAMES]]).collect();
        Self { routes, source_pair, gains, chains, buffers }
    }

    /// Keeps the filter memory of effects that stay (by slot ID), so changes don't click.
    fn continue_from(&mut self, previous: &Config) {
        for chain in &mut self.chains {
            for effect in chain {
                if let Some(old) = previous.chains.iter().flatten().find(|e| e.id == effect.id) {
                    effect.continue_from(old);
                }
            }
        }
    }
}

/// Levels per output channel (peak since the last read), for the meters.
pub struct Meters(Vec<AtomicU32>);

impl Meters {
    fn new(channels: usize) -> Self {
        Self((0..channels).map(|_| AtomicU32::new(0)).collect())
    }

    fn raise(&self, channel: usize, peak: f32) {
        if let Some(m) = self.0.get(channel) {
            if peak > f32::from_bits(m.load(Ordering::Relaxed)) {
                m.store(peak.to_bits(), Ordering::Relaxed);
            }
        }
    }

    /// Peaks since the last call, resetting them.
    pub fn take(&self) -> Vec<f32> {
        self.0.iter().map(|m| f32::from_bits(m.swap(0, Ordering::Relaxed))).collect()
    }
}

struct Process {
    input: [jack::Port<jack::AudioIn>; 2],
    /// Per pair: its own input (applications routed to just this output by a rule).
    pair_inputs: Vec<[jack::Port<jack::AudioIn>; 2]>,
    outputs: Vec<jack::Port<jack::AudioOut>>,
    config: Box<Config>,
    incoming: rtrb::Consumer<Box<Config>>,
    retired: rtrb::Producer<Box<Config>>,
    /// Gains reached at the end of the last block (ramped towards the target, no zipper noise).
    current_gains: Vec<f32>,
    meters: Arc<Meters>,
}

impl jack::ProcessHandler for Process {
    fn process(&mut self, _: &jack::Client, ps: &jack::ProcessScope) -> jack::Control {
        while let Ok(mut next) = self.incoming.pop() {
            next.continue_from(&self.config);
            let old = std::mem::replace(&mut self.config, next);
            // If the return queue is full the old config leaks rather than being freed here.
            if let Err(rtrb::PushError::Full(old)) = self.retired.push(old) {
                std::mem::forget(old);
            }
        }
        let frames = (ps.n_frames() as usize).min(MAX_FRAMES);
        let left = &self.input[0].as_slice(ps)[..frames];
        let right = &self.input[1].as_slice(ps)[..frames];
        let config = &mut *self.config;

        for (pair, chain) in config.chains.iter_mut().enumerate() {
            if config.source_pair.get(pair) != Some(&pair) {
                continue; // aux output: plays its leader's signal
            }
            let [l, r] = &mut config.buffers[pair];
            l[..frames].copy_from_slice(left);
            r[..frames].copy_from_slice(right);
            // Applications routed to just this output: through its chain as well.
            if let Some([pl, pr]) = self.pair_inputs.get(pair) {
                for (s, x) in l[..frames].iter_mut().zip(&pl.as_slice(ps)[..frames]) {
                    *s += x;
                }
                for (s, x) in r[..frames].iter_mut().zip(&pr.as_slice(ps)[..frames]) {
                    *s += x;
                }
            }
            for effect in chain.iter_mut() {
                effect.process(&mut l[..frames], &mut r[..frames]);
            }
        }

        let channels = self.outputs.len();
        for (channel, port) in self.outputs.iter_mut().enumerate() {
            let out = &mut port.as_mut_slice(ps)[..frames];
            let pair = channel / 2;
            let source = config.source_pair.get(pair).copied().unwrap_or(pair);
            let Some([l, r]) = config.buffers.get(source) else {
                out.fill(0.0);
                continue;
            };
            masterchain_core::mixer::render(
                &l[..frames],
                &r[..frames],
                std::slice::from_ref(config.routes.get(channel).unwrap_or(&ChannelSource::Off)),
                &mut [out],
            );
            // An aux output (playing its leader's chain): its own applications added after it.
            if source != pair {
                if let Some([pl, pr]) = self.pair_inputs.get(pair) {
                    let (dl, dr) = (&pl.as_slice(ps)[..frames], &pr.as_slice(ps)[..frames]);
                    match config.routes.get(channel).copied().unwrap_or(ChannelSource::Off) {
                        ChannelSource::Left => out.iter_mut().zip(dl).for_each(|(o, x)| *o += x),
                        ChannelSource::Right => out.iter_mut().zip(dr).for_each(|(o, x)| *o += x),
                        ChannelSource::Mono => out.iter_mut().zip(dl.iter().zip(dr)).for_each(|(o, (a, b))| *o += 0.5 * (a + b)),
                        ChannelSource::Off => {}
                    }
                }
            }
            // Gain ramp over the block; both channels of a pair start from the same value.
            let target = config.gains.get(pair).copied().unwrap_or(0.0);
            let start = self.current_gains.get(pair).copied().unwrap_or(target);
            let step = (target - start) / frames.max(1) as f32;
            let mut peak = 0f32;
            for (i, s) in out.iter_mut().enumerate() {
                *s *= start + step * i as f32;
                peak = peak.max(s.abs());
            }
            if channel % 2 == 1 || channel + 1 == channels {
                if let Some(g) = self.current_gains.get_mut(pair) {
                    *g = target;
                }
            }
            self.meters.raise(channel, peak);
        }
        jack::Control::Continue
    }
}

/// A playback device as JACK shows it: a client with physical playback ports.
#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub name: String,
    pub ports: Vec<String>,
}

/// The running engine.
pub struct Engine {
    client: jack::AsyncClient<(), Process>,
    /// The main input's ports and what they're connected to (the virtual output's monitor).
    pub input_names: [String; 2],
    input_sources: [String; 2],
    /// Per pair: the ports of its own input.
    pub pair_input_names: Vec<[String; 2]>,
    /// What they're connected to (a pair's own sink's monitor).
    pair_input_sources: Vec<[String; 2]>,
    /// Our output ports (two per pair) and what each is connected to.
    output_names: Vec<String>,
    connected: Vec<String>,
    pub channels: usize,
    outgoing: rtrb::Producer<Box<Config>>,
    retired: rtrb::Consumer<Box<Config>>,
    pub meters: Arc<Meters>,
    pub sample_rate: f64,
    pub block_size: usize,
}

impl Engine {
    /// Starts the client with an output port per channel (two per pair) and connects it: the
    /// inputs to the ports named in `input_sources`, the outputs to `destinations` (a port
    /// name per channel; empty: not connected).
    pub fn start(destinations: &[String], input_sources: &[String; 2], config: Config) -> Result<Self, String> {
        let (client, _) = jack::Client::new(CLIENT_NAME, jack::ClientOptions::NO_START_SERVER)
            .map_err(|e| format!("Can't connect to PipeWire/JACK: {e}"))?;
        let sample_rate = client.sample_rate() as f64;
        let block_size = (client.buffer_size() as usize).clamp(16, MAX_FRAMES);
        let input = [
            client.register_port("in_L", jack::AudioIn::default()).map_err(|e| e.to_string())?,
            client.register_port("in_R", jack::AudioIn::default()).map_err(|e| e.to_string())?,
        ];
        let input_names = [input[0].name().unwrap_or_default(), input[1].name().unwrap_or_default()];
        let mut pair_inputs = Vec::new();
        for pair in 0..destinations.len().div_ceil(2) {
            pair_inputs.push([
                client.register_port(&format!("out{}_in_L", pair + 1), jack::AudioIn::default()).map_err(|e| e.to_string())?,
                client.register_port(&format!("out{}_in_R", pair + 1), jack::AudioIn::default()).map_err(|e| e.to_string())?,
            ]);
        }
        let pair_input_names: Vec<[String; 2]> = pair_inputs.iter().map(|[l, r]| [l.name().unwrap_or_default(), r.name().unwrap_or_default()]).collect();
        let channels = destinations.len();
        let mut outputs = Vec::with_capacity(channels);
        for c in 0..channels {
            outputs.push(client.register_port(&format!("out_{}", c + 1), jack::AudioOut::default()).map_err(|e| e.to_string())?);
        }
        let output_names: Vec<String> = outputs.iter().map(|p| p.name().unwrap_or_default()).collect();
        let (outgoing, incoming) = rtrb::RingBuffer::new(16);
        let (retired_tx, retired) = rtrb::RingBuffer::new(64);
        let meters = Arc::new(Meters::new(channels));
        let pairs = config.chains.len();
        let process = Process {
            input,
            pair_inputs,
            outputs,
            current_gains: config.gains.clone(),
            config: Box::new(config),
            incoming,
            retired: retired_tx,
            meters: meters.clone(),
        };
        debug_assert!(pairs * 2 >= channels);
        let active = client.activate_async((), process).map_err(|e| e.to_string())?;
        let pair_input_sources = vec![[String::new(), String::new()]; pair_input_names.len()];
        let mut engine = Self {
            client: active,
            input_names,
            input_sources: Default::default(),
            pair_input_names,
            pair_input_sources,
            output_names,
            connected: vec![String::new(); channels],
            channels,
            outgoing,
            retired,
            meters,
            sample_rate,
            block_size,
        };
        engine.connect(destinations);
        engine.connect_input(input_sources);
        Ok(engine)
    }

    /// Connects the main input to the given ports (empty: none), changing only what differs.
    pub fn connect_input(&mut self, sources: &[String; 2]) {
        let client = self.client.as_client();
        for ((current, source), ours) in self.input_sources.iter_mut().zip(sources).zip(&self.input_names) {
            if current == source {
                continue;
            }
            if !current.is_empty() {
                let _ = client.disconnect_ports_by_name(current, ours);
            }
            if !source.is_empty() {
                let _ = client.connect_ports_by_name(source, ours);
            }
            *current = source.clone();
        }
    }

    /// Whether both sides of the main input are connected to something.
    pub fn input_connected(&self) -> bool {
        let client = self.client.as_client();
        self.input_names.iter().all(|n| client.port_by_name(n).is_some_and(|p| p.connected_count().unwrap_or(0) > 0))
    }

    /// Connects a pair's own input to the given ports (empty: none), changing only what differs.
    pub fn connect_pair_input(&mut self, pair: usize, sources: &[String; 2]) {
        let client = self.client.as_client();
        let (Some(ours), Some(current)) = (self.pair_input_names.get(pair), self.pair_input_sources.get_mut(pair)) else { return };
        for c in 0..2 {
            if current[c] == sources[c] {
                continue;
            }
            if !current[c].is_empty() {
                let _ = client.disconnect_ports_by_name(&current[c], &ours[c]);
            }
            if !sources[c].is_empty() {
                let _ = client.connect_ports_by_name(&sources[c], &ours[c]);
            }
            current[c] = sources[c].clone();
        }
    }

    /// Connects the outputs to other ports (one per channel; empty: none), changing only what
    /// differs – without interrupting the sound.
    pub fn connect(&mut self, destinations: &[String]) {
        let client = self.client.as_client();
        for (i, ours) in self.output_names.iter().enumerate() {
            let target = destinations.get(i).cloned().unwrap_or_default();
            if self.connected[i] == target {
                continue;
            }
            if !self.connected[i].is_empty() {
                let _ = client.disconnect_ports_by_name(ours, &self.connected[i]);
            }
            if !target.is_empty() {
                let _ = client.connect_ports_by_name(ours, &target);
            }
            self.connected[i] = target;
        }
    }

    /// Hands a new configuration to the audio thread and frees the ones it gave back.
    pub fn update(&mut self, config: Config) {
        while self.retired.pop().is_ok() {}
        let _ = self.outgoing.push(Box::new(config));
    }

    pub fn stop(self) {
        let _ = self.client.deactivate();
    }

    /// Playback devices: physical playback ports, grouped by client.
    pub fn devices() -> Vec<Device> {
        let Ok((client, _)) = jack::Client::new("MasterChain-scan", jack::ClientOptions::NO_START_SERVER) else {
            return Vec::new();
        };
        let ports = client.ports(None, Some("audio"), jack::PortFlags::IS_INPUT | jack::PortFlags::IS_PHYSICAL);
        let mut devices: Vec<Device> = Vec::new();
        for port in ports {
            let name = port.split(':').next().unwrap_or_default().to_string();
            match devices.iter_mut().find(|d| d.name == name) {
                Some(d) => d.ports.push(port),
                None => devices.push(Device { name, ports: vec![port] }),
            }
        }
        devices
    }

    /// Output ports whose names start with one of `prefixes` (e.g. a sink's monitor).
    pub fn find_ports(prefixes: &[impl AsRef<str>], suffixes: [&str; 2]) -> [String; 2] {
        let Ok((client, _)) = jack::Client::new("MasterChain-scan", jack::ClientOptions::NO_START_SERVER) else {
            return Default::default();
        };
        let ports = client.ports(None, Some("audio"), jack::PortFlags::IS_OUTPUT);
        suffixes.map(|suffix| {
            ports
                .iter()
                .find(|p| prefixes.iter().any(|pre| p.starts_with(&format!("{}:", pre.as_ref()))) && p.ends_with(suffix))
                .cloned()
                .unwrap_or_default()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use masterchain_core::eq::EqProfile;

    /// Needs a running JACK server, e.g. `jackd -d dummy -P 4`.
    #[test]
    #[ignore]
    fn routes_a_test_signal_through_the_chain() {
        let device = Engine::devices().into_iter().next().expect("a JACK server with playback ports");
        // A source client playing a constant signal into the engine.
        let (source, _) = jack::Client::new("source", jack::ClientOptions::NO_START_SERVER).unwrap();
        let mut out = [
            source.register_port("L", jack::AudioOut::default()).unwrap(),
            source.register_port("R", jack::AudioOut::default()).unwrap(),
        ];
        let names = [out[0].name().unwrap(), out[1].name().unwrap()];
        let source = source
            .activate_async((), jack::contrib::ClosureProcessHandler::new(move |_: &jack::Client, ps: &jack::ProcessScope| {
                out[0].as_mut_slice(ps).fill(0.5);
                out[1].as_mut_slice(ps).fill(0.25);
                jack::Control::Continue
            }))
            .unwrap();

        let pairs = device.ports.len().div_ceil(2);
        let routes: Vec<ChannelSource> = (0..device.ports.len()).map(|c| if c == 0 { ChannelSource::Left } else if c == 1 { ChannelSource::Mono } else { ChannelSource::Off }).collect();
        let eq = Effect { id: Uuid::new_v4(), processor: Processor::Eq(Box::new(EqProcessor::new(&EqProfile::flat(Uuid::new_v4()), 48_000.0))), input_gain: 1.0, output_gain: 0.5 };
        let mut chains: Vec<Vec<Effect>> = (0..pairs).map(|_| Vec::new()).collect();
        chains[0].push(eq);
        let config = Config::new(routes, (0..pairs).collect(), vec![1.0; pairs], chains);
        let engine = Engine::start(&device.ports, &names, config).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(300));
        let _ = engine.meters.take();
        std::thread::sleep(std::time::Duration::from_millis(200));
        let levels = engine.meters.take();
        assert!((levels[0] - 0.25).abs() < 1e-3, "{levels:?}"); // 0.5 × output gain 0.5
        assert!((levels[1] - 0.1875).abs() < 1e-3, "{levels:?}"); // mono (0.5+0.25)/2 × 0.5
        assert!(levels[2..].iter().all(|&l| l == 0.0), "{levels:?}");
        engine.stop();
        let _ = source.deactivate();
    }
}
